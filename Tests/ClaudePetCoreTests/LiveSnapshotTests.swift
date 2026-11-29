import Testing
import Foundation
@testable import ClaudePetCore

/// The live snapshot is a contract with a reader in another repo (the jjstack `claudepet` mod), so
/// these pin what that reader sees: the source behind each gauge, epochs rather than countdowns,
/// the mascot it draws, and the golden file both repos test against.
@MainActor
@Suite struct LiveSnapshotTests {

    /// 2026-11-20 12:07 UTC, a Friday. Everything below is cut on `TestSupport.utc`, so the
    /// fixture's reset epochs are the same on every machine whatever its time zone.
    static let now = Date(timeIntervalSince1970: 1_795_176_420)

    private func freshDefaults() -> UserDefaults {
        let name = "claudepet-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// A statusline cache whose mtime is `age` before `now` — freshness is read from the mtime.
    /// `nil` utilization leaves that window out.
    private func writeStatusline(fiveHour: Double?, fiveResetsIn: TimeInterval = 2 * 3600,
                                 sevenDay: Double?, sevenResetsIn: TimeInterval = 3 * 86_400,
                                 age: TimeInterval = 60) -> String {
        var parts: [String] = []
        if let fiveHour {
            parts.append(#""five_hour":{"utilization":\#(fiveHour),"resets_at":"\#(iso(Self.now.addingTimeInterval(fiveResetsIn)))"}"#)
        }
        if let sevenDay {
            parts.append(#""seven_day":{"utilization":\#(sevenDay),"resets_at":"\#(iso(Self.now.addingTimeInterval(sevenResetsIn)))"}"#)
        }
        let path = NSTemporaryDirectory() + "claudepet-live-\(UUID().uuidString).json"
        try! "{\(parts.joined(separator: ","))}".write(toFile: path, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: Self.now.addingTimeInterval(-age)],
                                               ofItemAtPath: path)
        return path
    }

    /// Two hours of work ending five minutes ago — enough for an active 5h block — plus, when
    /// `history` is set, one completed block two days back, which is what the 5h anchor is fitted
    /// over. No completed *week*, so the weekly anchor stays empty.
    private func entries(history: Bool) -> [UsageEntry] {
        var e = [
            TestSupport.entry(at: Self.now.addingTimeInterval(-2 * 3600), model: "claude-sonnet-4-6",
                              input: 40_000, output: 20_000, cacheRead: 300_000),
            TestSupport.entry(at: Self.now.addingTimeInterval(-300), model: "claude-sonnet-4-6",
                              input: 30_000, output: 10_000, cacheRead: 200_000),
        ]
        if history {
            e.append(TestSupport.entry(at: Self.now.addingTimeInterval(-2 * 86_400), model: "claude-sonnet-4-6",
                                       input: 300_000, output: 100_000))
        }
        return e
    }

    private func store(statusline: String? = nil, codex: String? = nil, history: Bool = true,
                       extra: [UsageEntry] = [],
                       configure: (MetricsStore) -> Void = { _ in }) -> MetricsStore {
        let s = TestSupport.store(defaults: freshDefaults())
        s.calendar = TestSupport.utc
        s.account = .unknown                 // not the developer's own plan from ~/.claude.json
        if let statusline { s.statuslineCachePath = statusline }
        if let codex { s.codexUsageCachePath = codex }
        configure(s)
        s.ingestForTesting(entries(history: history) + extra)
        s.recompute(now: Self.now)
        return s
    }

    private func sources(_ s: MetricsStore) -> (GaugeSource, GaugeSource) {
        let snap = s.liveSnapshot(now: Self.now)
        return (snap.fiveHour.source, snap.weekly.source)
    }

    // MARK: - Gauge source, one resolution path at a time, each gauge on its own

    @Test func serverOnlyForTheWindowClaudeReported() {
        let five = writeStatusline(fiveHour: 40, sevenDay: nil)
        let seven = writeStatusline(fiveHour: nil, sevenDay: 30)
        defer { [five, seven].forEach { try? FileManager.default.removeItem(atPath: $0) } }

        let a = store(statusline: five).liveSnapshot(now: Self.now)
        #expect(a.fiveHour.source == .server)
        #expect(a.fiveHour.fraction == 0.4)
        #expect(a.fiveHour.asOf == Int(Self.now.timeIntervalSince1970) - 60)
        #expect(a.weekly.source != .server)
        #expect(a.weekly.asOf == nil)

        let b = store(statusline: seven).liveSnapshot(now: Self.now)
        #expect(b.weekly.source == .server)
        #expect(b.weekly.fraction == 0.3)
        #expect(b.fiveHour.source != .server)
        #expect(b.fiveHour.asOf == nil)
    }

    @Test func fittedForTheGaugeThatWasFittedOnly() {
        let block = store { $0.lastCalibratedAt = Self.now.addingTimeInterval(-86_400) }
        #expect(sources(block) == (.fitted, .plan))
        let weekly = store { $0.weeklyCalibratedAt = Self.now.addingTimeInterval(-86_400) }
        #expect(sources(weekly) == (.anchor, .fitted))
    }

    @Test func anExpiredFitFallsBackToTheAnchor() {
        let s = store { $0.lastCalibratedAt = Self.now.addingTimeInterval(-15 * 86_400) }
        #expect(sources(s).0 == .anchor)
    }

    /// The cache still claims a usable window, but it hasn't been rewritten in 31 minutes, so it is
    /// not Claude's live % any more — the unexpired fit is what the gauge divides by.
    @Test func aStaleStatuslineWithAnUnexpiredFitIsFittedNotServer() {
        let path = writeStatusline(fiveHour: 40, sevenDay: 30, age: 31 * 60)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let s = store(statusline: path) {
            $0.lastCalibratedAt = Self.now.addingTimeInterval(-3600)
            $0.weeklyCalibratedAt = Self.now.addingTimeInterval(-3600)
        }
        #expect(sources(s) == (.fitted, .fitted))
        let snap = s.liveSnapshot(now: Self.now)
        #expect(snap.fiveHour.asOf == nil)
        #expect(snap.weekly.asOf == nil)
    }

    @Test func anchorAndPlanFollowCompletedHistoryPerGauge() {
        // A completed 5h block exists, a completed week doesn't: the gauges land on different
        // denominators, and each gauge's basis sentence names its own. The weekly one used to say
        // "your own history" here, because it looked at either gauge's history.
        let s = store()
        #expect(sources(s) == (.anchor, .plan))
        #expect(s.budgetBasisDescription(for: .block).contains("history"))
        #expect(s.budgetBasisDescription(for: .weekly) == "a tier-scaled plan estimate")
        #expect(sources(store(history: false)) == (.plan, .plan))
        // One turn ten days back completes a weekly window, so the weekly gauge reaches its anchor;
        // a fresh 5h fit keeps the session gauge off it, so the weekly one gets there on its own.
        let lastWeek = TestSupport.entry(at: Self.now.addingTimeInterval(-10 * 86_400),
                                         model: "claude-sonnet-4-6", input: 900_000, output: 100_000)
        let weekly = store(history: false, extra: [lastWeek]) {
            $0.lastCalibratedAt = Self.now.addingTimeInterval(-3600)
        }
        #expect(sources(weekly) == (.fitted, .anchor))
    }

    @Test func planAndCustomWhenAutoIsOff() {
        let plan = store { $0.autoPeakBudget = false; $0.autoBudgetFromPlan = true }
        #expect(sources(plan) == (.plan, .plan))
        let custom = store { $0.autoPeakBudget = false; $0.autoBudgetFromPlan = false }
        #expect(sources(custom) == (.custom, .custom))
    }

    // MARK: - Epochs, not countdowns

    @Test func carriesAbsoluteEpochsSoTheContentHoldsStillAsTheClockMoves() throws {
        let path = writeStatusline(fiveHour: 40, sevenDay: 30)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let s = store(statusline: path)
        let a = s.liveSnapshot(now: Self.now)
        let b = s.liveSnapshot(now: Self.now.addingTimeInterval(90))
        #expect(a.fiveHour.resetsAt == Int(Self.now.timeIntervalSince1970) + 2 * 3600)
        #expect(a.weekly.resetsAt == Int(Self.now.timeIntervalSince1970) + 3 * 86_400)
        #expect(b.generatedAt == a.generatedAt + 90)
        // A countdown or "2m ago" anywhere in the file would make these differ.
        #expect(try a.contentBytes() == b.contentBytes())
    }

    // MARK: - Today, cost, Codex

    @Test func todayAndCostCarryBothBasesAndTheFlags() {
        let s = store { $0.tokenBasis = .work; $0.countRepeatedLogLines = true; $0.includeSubagents = false }
        let snap = s.liveSnapshot(now: Self.now)
        #expect(snap.today.workTokens == 100_000)
        #expect(snap.today.totalTokens == 600_000)
        #expect(snap.today.tokenBasis == .work)
        #expect(snap.today.countRepeatedLogLines)
        #expect(!snap.today.includeSubagents)
        // Cost is cache-inclusive whatever the basis: the same figure the store's totals hold.
        #expect(snap.cost.todayUSD == s.today.costUSD)
        #expect(snap.cost.todayUSD > 0)
        #expect(snap.cost.cycleStart == s.cycleStart.map { Int($0.timeIntervalSince1970) })
        #expect(snap.cost.cycleResetsAt == s.cycleReset.map { Int($0.timeIntervalSince1970) })
    }

    @Test func codexWindowsAreMappedAsTheWidgetMapsThem() {
        let t = Int(Self.now.timeIntervalSince1970)
        let path = NSTemporaryDirectory() + "claudepet-live-codex-\(UUID().uuidString).tsv"
        try! "300\t47\t\(t + 3600)\t\(t - 600)\t52000\n10080\t12\t\(t - 60)\t\(t - 86_400)\t90000\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let codex = store(codex: path).liveSnapshot(now: Self.now).codex
        #expect(codex.count == 2)
        #expect(codex[0] == .init(windowMinutes: 300, utilization: 47, resetsAt: t + 3600,
                                  recordedAt: t - 600, workTokens: 52_000, hasReset: false))
        // Already over: shown as reset, at 0% and with no count — as `CodexLimit.asReset` does.
        #expect(codex[1] == .init(windowMinutes: 10080, utilization: 0, resetsAt: t - 60,
                                  recordedAt: t - 86_400, workTokens: nil, hasReset: true))
    }

    // MARK: - Mascot

    @Test func gridIsTheRestingFaceOverTheGround() {
        let s = store()
        let snap = s.liveSnapshot(now: Self.now)
        let emotion = s.mascotEmotion(now: Self.now)
        let pet = MascotArt.face(emotion)
        let ground = GroundArt.matrix(for: s.groundCondition(now: Self.now))
        #expect(snap.mascot.emotion == emotion.rawValue)
        #expect(snap.mascot.grid.count == 16 && snap.mascot.grid.allSatisfy { $0.count == 16 })
        for r in 0..<16 {
            for c in 0..<16 {
                #expect(pet[r][c] == 0 || ground[r][c] == 0, "pet and ground share (\(r),\(c))")
                #expect(snap.mascot.grid[r][c] == (pet[r][c] != 0 ? pet[r][c] : ground[r][c]))
            }
        }
    }

    @Test func skyIsTheStaticFrameOrNullWhenWeatherIsOff() {
        let on = store().liveSnapshot(now: Self.now)
        let weather = try! #require(WeatherCondition(rawValue: on.mascot.weather))
        #expect(on.mascot.sky == WeatherEngine.staticFrame(for: weather))
        #expect(on.mascot.sky?.count == 22 && on.mascot.sky?.allSatisfy { $0.count == 16 } == true)
        let off = store { $0.weatherEffectsEnabled = false }.liveSnapshot(now: Self.now)
        #expect(off.mascot.sky == nil)
        #expect(off.mascot.weather == on.mascot.weather)
    }

    @Test func paletteCoversEveryIndexAnyArtUses() {
        let faces = MascotEmotion.allCases.map { MascotArt.face($0) }
            + [MascotArt.sit, MascotArt.blink, MascotArt.walkA, MascotArt.walkB, MascotArt.hop,
               MascotArt.glanceL, MascotArt.glanceR]
        let grounds = GroundCondition.allCases.map { GroundArt.matrix(for: $0) }
        let skies = WeatherCondition.allCases.map { WeatherEngine.staticFrame(for: $0) }
        var used = Set((faces + grounds + skies).flatMap { $0.flatMap { $0 } })
        // Confetti is never in a static frame but is drawn from the same palette.
        used.formUnion(WeatherEngine.confettiPalette)
        used.remove(0)
        let palette = store().liveSnapshot(now: Self.now).mascot.palette
        for i in used.sorted() {
            #expect(palette[String(i)]?.count == 7, "index \(i) has no hex")
        }
        #expect(Set(palette.keys) == Set(MascotPalette.hex.keys.map(String.init)))
    }

    // MARK: - Encoding and the golden fixture

    /// The state the golden file is built from: Claude's 5h % live, the weekly window already reset
    /// in the cache (so the weekly gauge is a local plan estimate), and one Codex window of each kind.
    private func goldenStore() -> (MetricsStore, cleanup: () -> Void) {
        let t = Int(Self.now.timeIntervalSince1970)
        let statusline = writeStatusline(fiveHour: 42, sevenDay: 61, sevenResetsIn: -3600)
        let codex = NSTemporaryDirectory() + "claudepet-live-codex-\(UUID().uuidString).tsv"
        try! "300\t47\t\(t + 3600)\t\(t - 600)\t52000\n10080\t12\t\(t - 60)\t\(t - 86_400)\t90000\n"
            .write(toFile: codex, atomically: true, encoding: .utf8)
        let s = store(statusline: statusline, codex: codex)
        return (s, { [statusline, codex].forEach { try? FileManager.default.removeItem(atPath: $0) } })
    }

    @Test func encodingIsByteIdenticalAcrossTwoBuildsOfOneState() throws {
        let (a, doneA) = goldenStore(); defer { doneA() }
        let (b, doneB) = goldenStore(); defer { doneB() }
        #expect(try a.liveSnapshot(now: Self.now).encoded() == b.liveSnapshot(now: Self.now).encoded())
    }

    @Test func optionalsEncodeAsNullNotAMissingKey() throws {
        let snap = store { $0.weatherEffectsEnabled = false }.liveSnapshot(now: Self.now)
        let obj = try JSONSerialization.jsonObject(with: snap.encoded()) as! [String: Any]
        let mascot = obj["mascot"] as! [String: Any]
        #expect(mascot.keys.contains("sky") && mascot["sky"] is NSNull)
        let five = obj["fiveHour"] as! [String: Any]
        #expect(five.keys.contains("asOf") && five["asOf"] is NSNull)
    }

    static let goldenURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/live.json")

    /// The jjstack mod's tests read a copy of this file. Regenerate it deliberately with
    /// `CLAUDEPET_UPDATE_GOLDEN=1 swift test --filter LiveSnapshotTests`, bump `version` if a field
    /// changed meaning, and update docs/live-json.md in the same change.
    @Test func matchesTheGoldenFixture() throws {
        let (s, done) = goldenStore(); defer { done() }
        let snap = s.liveSnapshot(now: Self.now)
        #expect(snap.fiveHour.source == .server)
        #expect(snap.weekly.source == .plan)
        let bytes = try snap.encoded()
        if ProcessInfo.processInfo.environment["CLAUDEPET_UPDATE_GOLDEN"] != nil {
            try bytes.write(to: Self.goldenURL)
        }
        let golden = try Data(contentsOf: Self.goldenURL)
        #expect(bytes == golden, "live.json drifted from Fixtures/live.json")
        #expect(try JSONDecoder().decode(LiveSnapshot.self, from: golden) == snap)
    }
}
