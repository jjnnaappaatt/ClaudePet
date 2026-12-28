import Foundation
import ClaudePetCore

/// The Mac's temperature, thermal state, CPU and memory — for the Today header.
///
/// **macmon first, when it is installed** (`brew install macmon`): the header then agrees with the
/// monitor the user checks it against. It runs as one long-lived `macmon pipe` child, which measured
/// 0.14 s of CPU over 19 s, launch included. Without it, or while it has nothing recent to say, each
/// figure falls back to ClaudePet's own reading below.
///
/// **Still local only:** no network, no token, no file outside the ones the app already reads. The
/// fallback temperature comes from IOKit's HID event system — the same sensors Activity-Monitor-class tools
/// read — through `IOHIDEventSystemClient`, which is **private API**. It is loaded with `dlsym`
/// rather than linked, so a macOS release that removes or renames a symbol degrades this to the
/// public `ProcessInfo.thermalState` alone instead of failing to launch.
///
/// A singleton read directly by `StatsHeaderView` and the live.json writer rather than another
/// `.environment` object: the header is rendered from half a dozen roots (widget, dashboard, both
/// snapshot paths) and every one would need the injection, while there is only ever one machine to
/// describe.
@MainActor @Observable
final class DeviceMonitor {
    static let shared = DeviceMonitor()

    private(set) var reading: DeviceReading?

    /// Slow on purpose. Temperature moves over tens of seconds, and the CPU figure is an average
    /// over the interval, so a longer one is a steadier number as well as a cheaper one.
    static let interval: TimeInterval = 15

    @ObservationIgnored private let sensors = SensorReader()
    /// The sensor read is an IPC round trip per service — measured ~34 ms for the M5's set, all of
    /// it blocked rather than computing, and on the main thread that is a dropped animation frame
    /// every 15 s. So it runs here and only the result hops back.
    @ObservationIgnored private let sensorQueue = DispatchQueue(label: "com.napat.ClaudePet.sensors",
                                                                qos: .utility)
    @ObservationIgnored private var previous: (cpu: Double, wall: Double)?
    @ObservationIgnored private var previousTicks: (busy: UInt32, idle: UInt32)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var macmon: MacmonStream?
    @ObservationIgnored private var macmonLaunchedAt: Date?
    @ObservationIgnored private var macmonLatest: (sample: MacmonSample, at: Date)?
    @ObservationIgnored private var macmonWanted = false

    private init() {
        if let raw = ProcessInfo.processInfo.environment["CLAUDEPET_DEVICE"],
           let fake = DeviceReading(fake: raw) {
            reading = fake
            return
        }
        // The first read is synchronous, once: the snapshot paths render immediately after this and
        // would otherwise always show the readout without its temperature.
        reading = DeviceReading(celsius: sensors.flatMap { ThermalSummary.socCelsius(from: $0.read()) },
                                pressure: Self.pressure(), cpuPercent: nil)
        sample()
        let t = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in DeviceMonitor.shared.sample() }
        }
        t.tolerance = 5
        timer = t
    }

    /// Start reading macmon. Called from the normal app flow only: a snapshot render exits long
    /// before the first line and would leave a child behind for nothing.
    func startMacmon() {
        guard timer != nil else { return }       // a faked reading stays as it was given
        macmonWanted = true
        launchMacmonIfNeeded()
    }

    func stopMacmon() {
        macmonWanted = false
        macmon?.stop()
        macmon = nil
    }

    /// Also the restart path: a child that died (upgraded by Homebrew, killed) comes back, at most
    /// once a minute so a macmon that can't run here isn't relaunched every sample.
    private func launchMacmonIfNeeded() {
        guard macmonWanted, macmon?.isRunning != true,
              macmonLaunchedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        macmonLaunchedAt = Date()
        macmon = MacmonStream(interval: Self.interval) { sample in
            Task { @MainActor in DeviceMonitor.shared.macmonLatest = (sample, Date()) }
        }
    }

    /// The latest line, unless it is old enough that macmon has stalled or died.
    private var freshMacmon: MacmonSample? {
        macmonLatest.flatMap { Date().timeIntervalSince($0.at) < Self.interval * 3 ? $0.sample : nil }
    }

    /// Launched, alive, and not yet due its first line. The native CPU figure is plain busy time and
    /// macmon's is weighted by clock speed (78% against 48% at one instant), so showing ours for one
    /// sample and then macmon's would read as a jump in load.
    private var awaitingFirstLine: Bool {
        macmonLatest == nil && macmon?.isRunning == true
            && macmonLaunchedAt.map { Date().timeIntervalSince($0) < Self.interval * 3 } ?? false
    }

    private func sample() {
        launchMacmonIfNeeded()
        let mac = freshMacmon
        let now = (cpu: Self.processCPUSeconds(), wall: ProcessInfo.processInfo.systemUptime)
        let cpu = previous.flatMap {
            CPUUsage.percent(prevCPU: $0.cpu, prevWall: $0.wall, cpu: now.cpu, wall: now.wall)
        }
        previous = now
        let ticks = Self.systemTicks()
        let ownSystemCPU = previousTicks.flatMap { p in
            ticks.flatMap { CPUUsage.systemPercent(prevBusy: p.busy, prevIdle: p.idle, busy: $0.busy, idle: $0.idle) }
        }
        previousTicks = ticks
        let pressure = Self.pressure()
        // Show the state and CPU at once; the temperature follows from the queue. Keeping the last
        // known temperature meanwhile avoids the readout blinking out and back every sample.
        reading = DeviceReading(celsius: mac?.cpuCelsius ?? reading?.celsius, pressure: pressure, cpuPercent: cpu,
                                systemCPUPercent: mac?.cpuPercent ?? (awaitingFirstLine ? nil : ownSystemCPU),
                                memoryUsedBytes: mac?.memoryUsedBytes ?? Self.memoryUsed(),
                                memoryTotalBytes: mac?.memoryTotalBytes
                                    ?? Int(ProcessInfo.processInfo.physicalMemory))
        guard mac?.cpuCelsius == nil, let sensors else { return }
        sensorQueue.async {
            let celsius = ThermalSummary.socCelsius(from: sensors.read())
            Task { @MainActor in DeviceMonitor.shared.reading?.celsius = celsius }
        }
    }

    /// `ProcessInfo`'s state, read fresh on each call.
    nonisolated static func pressure() -> ThermalPressure {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }

    /// User + system CPU time of this process, all threads, in seconds.
    private static func processCPUSeconds() -> Double {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// The kernel's cumulative CPU ticks over all cores.
    private static func systemTicks() -> (busy: UInt32, idle: UInt32)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard ok == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks          // user, system, idle, nice
        return (t.0 &+ t.1 &+ t.3, t.2)
    }

    /// Memory in use by macmon's own formula, so the figure doesn't jump when macmon comes or goes.
    private static func memoryUsed() -> Int? {
        var v = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &v) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard ok == KERN_SUCCESS else { return nil }
        let pages = Int(v.active_count) + Int(v.inactive_count) + Int(v.wire_count) + Int(v.speculative_count)
            + Int(v.compressor_page_count) - Int(v.purgeable_count) - Int(v.external_page_count)
        return pages * Int(getpagesize())
    }

    /// Held once: every `mach_host_self()` call takes another reference on the port.
    private static let host = mach_host_self()
}

/// A running `macmon pipe`, one JSON line per interval on stdout.
///
/// `pipe` only prints: it opens no socket (that is `macmon serve`) and writes no file. If ClaudePet is
/// killed without `stop()`, macmon's next write hits a closed pipe and it exits by itself.
/// `@unchecked Sendable`: `buffer` is touched only by the pipe's serial readability callback.
private final class MacmonStream: @unchecked Sendable {
    /// Homebrew's two prefixes. A menu-bar app gets no shell `PATH` to search.
    private static let paths = ["/opt/homebrew/bin/macmon", "/usr/local/bin/macmon"]

    private let process = Process()
    private var buffer = Data()

    var isRunning: Bool { process.isRunning }

    init?(interval: TimeInterval, onSample: @escaping @Sendable (MacmonSample) -> Void) {
        guard let path = Self.paths.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["pipe", "-i", String(Int(interval * 1000))]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self, !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            self.buffer.append(chunk)
            while let newline = self.buffer.firstIndex(of: 0x0A) {
                let line = Data(self.buffer[..<newline])
                self.buffer.removeSubrange(...newline)
                if let sample = MacmonSample(line: line) { onSample(sample) }
            }
        }
        do { try process.run() } catch {
            out.fileHandleForReading.readabilityHandler = nil
            return nil
        }
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }
}

/// Thin `dlsym` wrapper over the private `IOHIDEventSystemClient` temperature API. `init?` fails
/// (and the header shows the thermal state alone) if any symbol is missing.
/// `@unchecked Sendable`: after `init` it is immutable, and `read()` is only ever called from
/// `DeviceMonitor.sensorQueue`, which is serial.
private final class SensorReader: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double

    // From IOHIDFamily's headers: the vendor temperature page/usage, the temperature event type,
    // and its level field (`type << 16`).
    private static let usagePage = 0xff00, usage = 5
    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    /// Held for the reader's lifetime: the service handles belong to it.
    private let client: AnyObject
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    /// Only the services that could be the SoC, named once at init — there are ~46 on an M5
    /// (battery, NAND, calibration…) and reading each costs an IPC round trip every sample.
    private let services: [(name: String, service: AnyObject)]

    init?() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let pCreate = dlsym(h, "IOHIDEventSystemClientCreate"),
              let pMatch = dlsym(h, "IOHIDEventSystemClientSetMatching"),
              let pServices = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let pProperty = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let pEvent = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let pFloat = dlsym(h, "IOHIDEventGetFloatValue") else { return nil }
        let create = unsafeBitCast(pCreate, to: CreateFn.self)
        let setMatching = unsafeBitCast(pMatch, to: SetMatchingFn.self)
        let copyServices = unsafeBitCast(pServices, to: CopyServicesFn.self)
        let copyProperty = unsafeBitCast(pProperty, to: CopyPropertyFn.self)
        copyEvent = unsafeBitCast(pEvent, to: CopyEventFn.self)
        getFloat = unsafeBitCast(pFloat, to: GetFloatFn.self)

        guard let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        self.client = client
        _ = setMatching(client, ["PrimaryUsagePage": Self.usagePage, "PrimaryUsage": Self.usage] as CFDictionary)
        guard let all = copyServices(client)?.takeRetainedValue() as? [AnyObject] else { return nil }
        let candidates = ["tdie", "tdev", "cpu", "soc", "gpu", "mtr", "acc"]
        services = all.compactMap { s in
            guard let name = copyProperty(s, "Product" as CFString)?.takeRetainedValue() as? String,
                  candidates.contains(where: { name.lowercased().contains($0) }) else { return nil }
            return (name, s)
        }
        guard !services.isEmpty else { return nil }
    }

    func read() -> [(name: String, celsius: Double)] {
        services.compactMap { s in
            guard let event = copyEvent(s.service, Self.temperatureEvent, 0, 0)?.takeRetainedValue()
            else { return nil }
            return (s.name, getFloat(event, Self.temperatureField))
        }
    }
}
