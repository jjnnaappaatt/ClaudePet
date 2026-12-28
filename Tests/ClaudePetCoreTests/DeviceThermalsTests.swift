import Testing
import Foundation
@testable import ClaudePetCore

@Suite struct DeviceThermalsTests {

    /// A trimmed copy of what an M5 MacBook actually reported, including the traps: a −22 °C
    /// reference channel, a calibration sensor, battery and NAND sensors hotter or colder than the die.
    private let m5: [(name: String, celsius: Double)] = [
        ("NAND CH0 temp", 53.0), ("PMU tcal", 51.8), ("PMU tdev1", -21.7), ("PMU tdev2", 58.3),
        ("PMU tdie1", 73.0), ("PMU tdie2", 65.5), ("PMU tdie8", 73.1), ("PMU2 tdie1", 56.4),
        ("gas gauge battery", 30.3),
    ]

    @Test func picksTheHottestDieSensor() {
        #expect(ThermalSummary.socCelsius(from: m5) == 73.1)
    }

    @Test func fallsBackThroughTiersAndIgnoresImplausibleReadings() {
        let noDie = m5.filter { !$0.name.contains("tdie") }
        #expect(ThermalSummary.socCelsius(from: noDie) == 58.3)          // tdev, and not −21.7
        let older = [("pACC MTR Temp Sensor0", 48.0), ("GPU MTR Temp Sensor1", 51.5),
                     ("gas gauge battery", 31.0)]
        #expect(ThermalSummary.socCelsius(from: older.map { (name: $0.0, celsius: $0.1) }) == 51.5)
        let nothing = [("gas gauge battery", 31.0), ("NAND CH0 temp", 40.0), ("PMU tdie1", 400.0)]
        #expect(ThermalSummary.socCelsius(from: nothing.map { (name: $0.0, celsius: $0.1) }) == nil)
    }

    @Test func cpuPercentIsShareOfOneCore() {
        // 0.3 s of CPU over 15 s of wall clock is 2% of a core.
        #expect(abs(CPUUsage.percent(prevCPU: 10, prevWall: 100, cpu: 10.3, wall: 115)! - 2) < 1e-9)
        #expect(CPUUsage.percent(prevCPU: 0, prevWall: 5, cpu: 1, wall: 5) == nil)
        #expect(CPUUsage.percent(prevCPU: 5, prevWall: 0, cpu: 4, wall: 1) == 0)   // never negative
    }

    @Test func systemCPUIsTheBusyShareAndSurvivesTickWrap() {
        #expect(CPUUsage.systemPercent(prevBusy: 100, prevIdle: 100, busy: 160, idle: 140) == 60)
        #expect(CPUUsage.systemPercent(prevBusy: .max - 9, prevIdle: 0, busy: 20, idle: 70) == 30)
        #expect(CPUUsage.systemPercent(prevBusy: 5, prevIdle: 5, busy: 5, idle: 5) == nil)
    }

    /// A trimmed line of `macmon 0.9.0 pipe` from an M5.
    @Test func macmonLineParses() {
        let line = #"{"cpu_active_ratio":0.777,"cpu_usage_pct":0.475,"ecpu_usage":[2439,0.5],"memory":{"ram_total":25769803776,"ram_usage":20753842176,"swap_total":1,"swap_usage":1},"temp":{"cpu_temp_avg":68.6,"gpu_temp_avg":69.9},"timestamp":"2026-12-28T09:00:08+00:00"}"#
        let s = MacmonSample(line: Data(line.utf8))
        #expect(s?.cpuCelsius == 68.6 && s?.cpuPercent == 47.5)
        #expect(s?.memoryUsedBytes == 20_753_842_176 && s?.memoryTotalBytes == 25_769_803_776)
        // A figure another release lacks costs only itself, and 0° is "no sensor".
        let older = MacmonSample(line: Data(#"{"temp":{"cpu_temp_avg":0.0},"memory":{"ram_usage":5}}"#.utf8))
        #expect(older != nil && older?.cpuCelsius == nil && older?.cpuPercent == nil && older?.memoryUsedBytes == 5)
        #expect(MacmonSample(line: Data("Error: no sensors".utf8)) == nil)
    }

    @Test func formatting() {
        #expect(Format.memory(used: 20_753_842_176, total: 25_769_803_776) == "RAM 19.3/24 GB")
        #expect(Format.celsius(72.6) == "73°C")
        #expect(Format.cpu(0.3) == "CPU <1%")
        #expect(Format.cpu(0) == "CPU 0%")
        #expect(Format.cpu(6.6) == "CPU 7%")
        #expect(Format.tokensPrecise(123_141_592) == "123.14M")
        #expect(Format.tokensPrecise(12_400) == "12.4k")
        // Grouping separator follows the user's locale, so check the digits rather than the comma.
        #expect(Format.currencyWhole(21_138.4).filter(\.isNumber) == "21138")
        #expect(Format.currencyWhole(42.5) == "$42.50")
    }

    @Test func fakeReadingParses() {
        #expect(DeviceReading(fake: "54,serious,3")
                == DeviceReading(celsius: 54, pressure: .serious, cpuPercent: 3, systemCPUPercent: 3))
        let ram = DeviceReading(fake: "54,serious,3,12.5/24")
        #expect(ram?.memoryUsedBytes == 13_421_772_800 && ram?.memoryTotalBytes == 25_769_803_776)
        #expect(DeviceReading(fake: "54,serious,3,lots") == nil)
        #expect(DeviceReading(fake: "none,fair,0.4")?.celsius == nil)
        #expect(DeviceReading(fake: "54,hot,3") == nil)
    }
}
