import Foundation

/// How hot and how busy the Mac is — reduced from raw readings to the figures the header prints. Pure, so the selection rules are unit-tested; the sensor and
/// `getrusage` reads live in the app target (`DeviceMonitor`).
public enum ThermalSummary {
    /// The SoC temperature to show, from `(sensor name, °C)` pairs, or nil if none is plausible.
    ///
    /// The **hottest die sensor**, because that is what throttles: on an M5 the 14 `PMU tdie*`
    /// sensors spanned 65–73 °C at one instant, and the mean hides the hot spot the OS reacts to.
    /// Tiers, first non-empty wins: `tdie` (die), then `tdev` (package/device), then anything named
    /// like a CPU/SoC/GPU sensor. Battery, NAND and calibration sensors (`tcal`) are never the
    /// chip. Readings outside 10–130 °C are dropped: the M5 reports `tdev1` at −22 °C, which is a
    /// reference channel, not a temperature anything is at.
    public static func socCelsius(from sensors: [(name: String, celsius: Double)]) -> Double? {
        let plausible = sensors.filter { (10...130).contains($0.celsius) }
        let tiers: [(String) -> Bool] = [
            { $0.asciiContains("tdie") },
            { $0.asciiContains("tdev") },
            { n in ["cpu", "soc", "gpu", "mtr", "acc"].contains { n.asciiContains($0) } },
        ]
        for matches in tiers {
            let hits = plausible.filter { matches($0.name) }.map(\.celsius)
            if let hottest = hits.max() { return hottest }
        }
        return nil
    }
}

/// `ProcessInfo.ThermalState`, mirrored so Core stays free of anything platform-flavoured and the
/// UI can colour by it. Public API, always available — the fallback when sensors can't be read.
public enum ThermalPressure: Int, Sendable, Comparable {
    case nominal, fair, serious, critical

    public var label: String {
        switch self {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        }
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum CPUUsage {
    /// This process's share of one core over an interval, from two samples of its CPU time
    /// (user + system) and wall clock, in seconds. 100 = one full core; can exceed 100 on several
    /// cores. Nil until there is a positive interval to divide by.
    public static func percent(prevCPU: Double, prevWall: Double, cpu: Double, wall: Double) -> Double? {
        let dWall = wall - prevWall
        guard dWall > 0 else { return nil }
        return max(0, (cpu - prevCPU) / dWall * 100)
    }

    /// The whole Mac's busy share, 0…100, from two readings of the kernel's cumulative CPU ticks.
    /// The ticks are 32-bit and wrap, so the differences are taken modulo 2³².
    public static func systemPercent(prevBusy: UInt32, prevIdle: UInt32,
                                     busy: UInt32, idle: UInt32) -> Double? {
        let dBusy = Double(busy &- prevBusy), dIdle = Double(idle &- prevIdle)
        guard dBusy + dIdle > 0 else { return nil }
        return dBusy / (dBusy + dIdle) * 100
    }
}

/// One line of `macmon pipe`, reduced to what the header shows. Every field is optional on its own:
/// macmon's JSON has changed between releases, and a missing figure falls back to ClaudePet's own
/// reading rather than losing the others.
public struct MacmonSample: Sendable, Equatable {
    public var cpuCelsius: Double?
    /// macmon's headline CPU figure (`cpu_usage_pct`), as 0…100 of the whole Mac. It is weighted by
    /// clock speed, so it reads below Activity Monitor's plain busy time when cores run slow.
    public var cpuPercent: Double?
    public var memoryUsedBytes: Int?
    public var memoryTotalBytes: Int?

    public init?(line: Data) {
        struct Raw: Decodable {
            struct Temp: Decodable { let cpu_temp_avg: Double? }
            struct Memory: Decodable { let ram_usage: Int?; let ram_total: Int? }
            let cpu_usage_pct: Double?
            let temp: Temp?
            let memory: Memory?
        }
        guard let raw = try? JSONDecoder().decode(Raw.self, from: line) else { return nil }
        // macmon prints 0 when it finds no sensor, which is not a temperature.
        cpuCelsius = raw.temp?.cpu_temp_avg.flatMap { (10...130).contains($0) ? $0 : nil }
        cpuPercent = raw.cpu_usage_pct.map { min(1, max(0, $0)) * 100 }
        memoryUsedBytes = raw.memory?.ram_usage
        memoryTotalBytes = raw.memory?.ram_total
    }
}

/// One reading for the header. `celsius` is nil when sensors are unavailable (the private API is
/// missing or returned nothing) — the state then stands alone.
public struct DeviceReading: Sendable, Equatable {
    public var celsius: Double?
    public var pressure: ThermalPressure
    /// ClaudePet's own share of one core; the tooltip's figure.
    public var cpuPercent: Double?
    /// The whole Mac's CPU, 0…100; the header's figure.
    public var systemCPUPercent: Double?
    public var memoryUsedBytes: Int?
    public var memoryTotalBytes: Int?

    public init(celsius: Double?, pressure: ThermalPressure, cpuPercent: Double?,
                systemCPUPercent: Double? = nil, memoryUsedBytes: Int? = nil, memoryTotalBytes: Int? = nil) {
        self.celsius = celsius
        self.pressure = pressure
        self.cpuPercent = cpuPercent
        self.systemCPUPercent = systemCPUPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
    }

    /// `CLAUDEPET_DEVICE="<celsius|none>,<nominal|fair|serious|critical>,<cpu>[,<used GB>/<total GB>]"`
    /// for snapshot renders — the same idea as `CLAUDEPET_UTIL`. The CPU figure stands for the Mac's
    /// and ClaudePet's own alike. Nil when the string doesn't parse.
    public init?(fake: String) {
        let parts = fake.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        let states: [String: ThermalPressure] = ["nominal": .nominal, "fair": .fair,
                                                 "serious": .serious, "critical": .critical]
        guard let p = states[parts[1]] else { return nil }
        self.init(celsius: parts[0] == "none" ? nil : Double(parts[0]), pressure: p,
                  cpuPercent: Double(parts[2]), systemCPUPercent: Double(parts[2]))
        if parts.count == 4 {
            let gb = parts[3].split(separator: "/").compactMap { Double($0) }
            guard gb.count == 2 else { return nil }
            memoryUsedBytes = Int(gb[0] * 1_073_741_824)
            memoryTotalBytes = Int(gb[1] * 1_073_741_824)
        }
    }
}

public extension Format {
    /// "73°C"
    static func celsius(_ c: Double) -> String { "\(Int(c.rounded()))°C" }

    /// "CPU 3%", or "CPU <1%" — an idle widget truly reads 0.3%, and "CPU 0%" looks like a broken
    /// reading rather than a quiet process.
    static func cpu(_ percent: Double) -> String {
        percent > 0 && percent < 1 ? "CPU <1%" : "CPU \(Int(percent.rounded()))%"
    }

    /// "RAM 19.8/24 GB". Binary gigabytes, which is what macOS calls GB for memory.
    static func memory(used: Int, total: Int) -> String {
        let gb = 1_073_741_824.0
        return String(format: "RAM %.1f/%.0f GB", Double(used) / gb, Double(total) / gb)
    }
}
