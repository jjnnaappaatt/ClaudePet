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

    /// The header's reading the golden file carries: a °C that rounds, and a CPU % the reader must
    /// print as "CPU 2%" itself.
    static let fair = DeviceReading(celsius: 71.4, pressure: .fair, cpuPercent: 2.345,
                                    systemCPUPercent: 47.5, memoryUsedBytes: 20_753_842_176,
                                    memoryTotalBytes: 25_769_803_776)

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
    ///
    /// `rich` gives the same turns absolute project paths and subagent flags. Neither moves a v1
    /// figure, so the golden store can carry them and still pin the v1 keys byte for byte.
    private func entries(history: Bool, rich: Bool = false) -> [UsageEntry] {
        func project(_ name: String) -> String { rich ? "\(Self.projectRoot)/\(name)" : "" }
        var e = [
            TestSupport.entry(at: Self.now.addingTimeInterval(-2 * 3600), model: "claude-sonnet-4-6",
                              input: 40_000, output: 20_000, cacheRead: 300_000, project: project("Alpha")),
            TestSupport.entry(at: Self.now.addingTimeInterval(-300), model: "claude-sonnet-4-6",
                              input: 30_000, output: 10_000, cacheRead: 200_000, sidechain: rich,
                              project: project("Beta")),
        ]
        if history {
            e.append(TestSupport.entry(at: Self.now.addingTimeInterval(-2 * 86_400), model: "claude-sonnet-4-6",
                                       input: 300_000, output: 100_000, sidechain: rich,
                                       project: project("Alpha")))
        }
        return e
    }

    /// A home-directory-shaped prefix: no part of it may reach the file.
    static let projectRoot = "/Users/claudepet-tester/Code"

    private func store(statusline: String? = nil, codex: String? = nil, history: Bool = true,
                       rich: Bool = false, extra: [UsageEntry] = [],
                       configure: (MetricsStore) -> Void = { _ in }) -> MetricsStore {
        let s = TestSupport.store(defaults: freshDefaults())
        s.calendar = TestSupport.utc
        s.account = .unknown                 // not the developer's own plan from ~/.claude.json
        if let statusline { s.statuslineCachePath = statusline }
        if let codex { s.codexUsageCachePath = codex }
        configure(s)
        s.ingestForTesting(entries(history: history, rich: rich) + extra)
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

    /// A `/stats` cache through `Self.now`'s own UTC day, so the streak is live. 2025-11-15 is the
    /// oldest day the 371-day heatmap keeps, 2025-11-14 the first it drops; 2025-06-02 is older
    /// still and only weighs on the quartiles.
    static let statsJSON = #"""
    {
      "version": 4,
      "lastComputedDate": "2026-11-20",
      "totalSessions": 42,
      "totalMessages": 1530,
      "hourCounts": {"9": 5, "14": 11},
      "firstSessionDate": "2025-06-02T09:40:38.571Z",
      "longestSession": {"sessionId":"s1","duration":7384000,"messageCount":321,"timestamp":"2026-10-03T08:00:00.000Z"},
      "dailyActivity": [
        {"date":"2025-06-02","messageCount":50,"sessionCount":1,"toolCallCount":0},
        {"date":"2025-11-14","messageCount":70,"sessionCount":1,"toolCallCount":0},
        {"date":"2025-11-15","messageCount":90,"sessionCount":2,"toolCallCount":0},
        {"date":"2026-11-01","messageCount":120,"sessionCount":3,"toolCallCount":0},
        {"date":"2026-11-18","messageCount":900,"sessionCount":20,"toolCallCount":0},
        {"date":"2026-11-19","messageCount":220,"sessionCount":9,"toolCallCount":0},
        {"date":"2026-11-20","messageCount":80,"sessionCount":6,"toolCallCount":0}
      ],
      "modelUsage": {
        "claude-opus-4-8":   {"inputTokens":220000,"outputTokens":890000,"cacheReadInputTokens":19000000,"cacheCreationInputTokens":420000,"costUSD":0},
        "claude-sonnet-4-6": {"inputTokens":87000,"outputTokens":1000000,"cacheReadInputTokens":94000000,"cacheCreationInputTokens":390000,"costUSD":0}
      }
    }
    """#

    private func writeStats(_ json: String = LiveSnapshotTests.statsJSON) -> String {
        let path = NSTemporaryDirectory() + "claudepet-live-stats-\(UUID().uuidString).json"
        try! json.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// The state the golden file is built from: Claude's 5h % live, the weekly window already reset
    /// in the cache (so the weekly gauge is a local plan estimate), and one Codex window of each kind.
    /// The blocks added under v1 get their data from things no v1 figure reads: absolute project
    /// paths and subagent flags on the same turns, a `/stats` cache, and the billing settings.
    private func goldenStore() -> (MetricsStore, cleanup: () -> Void) {
        let t = Int(Self.now.timeIntervalSince1970)
        let statusline = writeStatusline(fiveHour: 42, sevenDay: 61, sevenResetsIn: -3600)
        let codex = NSTemporaryDirectory() + "claudepet-live-codex-\(UUID().uuidString).tsv"
        try! "300\t47\t\(t + 3600)\t\(t - 600)\t52000\n10080\t12\t\(t - 60)\t\(t - 86_400)\t90000\n"
            .write(toFile: codex, atomically: true, encoding: .utf8)
        let stats = writeStats()
        let s = store(statusline: statusline, codex: codex, rich: true) {
            $0.statsCachePath = stats
            $0.monthlyPrice = 100
            $0.creditSpent = 12.5
            $0.creditLimit = 50
            $0.creditBalance = 37.5
        }
        return (s, { [statusline, codex, stats].forEach { try? FileManager.default.removeItem(atPath: $0) } })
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
        let snap = s.liveSnapshot(now: Self.now, device: Self.fair)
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

    // MARK: - The blocks added under v1

    private func object(_ snap: LiveSnapshot) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: snap.encoded()) as! [String: Any]
    }

    /// A reader takes an absent block to mean an older writer, so a new writer must write every one
    /// even with nothing in it. Checked on the JSON, where a dropped key would show.
    @Test func everyNewBlockIsWrittenOnAnEmptyStore() throws {
        let s = TestSupport.store(defaults: freshDefaults())
        s.calendar = TestSupport.utc
        s.account = .unknown
        s.ingestForTesting([])
        s.recompute(now: Self.now)
        let obj = try object(s.liveSnapshot(now: Self.now))
        for key in ["todayByModel", "pace", "periods", "days7", "hours24", "account", "subagents",
                    "cycleDaily", "projects", "stats", "device", "deviceTempC", "deviceCPUPercent",
                    "deviceSystemCPUPercent", "deviceMemoryUsedBytes", "deviceMemoryTotalBytes"] {
            #expect(obj.keys.contains(key), "\(key) missing")
        }
        #expect(obj["stats"] is NSNull)
        #expect(obj["device"] is NSNull)
        #expect(obj["deviceTempC"] is NSNull && obj["deviceCPUPercent"] is NSNull)
        #expect(obj["todayByModel"] is [Any] && obj["cycleDaily"] is [Any] && obj["days7"] is [Any])
        let projects = try #require(obj["projects"] as? [String: Any])
        #expect(projects["window"] as? String == "cycle")
        #expect((projects["rows"] as? [Any])?.isEmpty == true)
        for gauge in ["fiveHour", "weekly"] {
            let caption = try #require((obj[gauge] as? [String: Any])?["caption"] as? [String: Any],
                                       "\(gauge).caption missing")
            for key in ["unit", "weighted", "value", "budget", "remaining", "usedWork", "usedTotal",
                        "usedUSD", "blockStartedAt"] {
                #expect(caption.keys.contains(key), "\(gauge).caption.\(key) missing")
            }
            #expect(caption["blockStartedAt"] is NSNull)
        }
    }

    /// The fit is 13 days old at the pinned `now` and past its 14-day expiry by the wall clock, so
    /// the `Date()`-reading `blockRemaining` divides by a different budget than the file must.
    @Test func captionBudgetIsResolvedAtTheBuildersNowNotTheWallClock() throws {
        #expect(Date().timeIntervalSince(Self.now) > 86_400, "the wall clock must be past the fit's expiry")
        let stamp = Self.now.addingTimeInterval(-13 * 86_400)
        let s = store {
            $0.tokenBudget = 9_000_000
            $0.weeklyTokenBudget = 90_000_000
            $0.lastCalibratedAt = stamp
            $0.weeklyCalibratedAt = stamp
        }
        let snap = s.liveSnapshot(now: Self.now)
        #expect(snap.fiveHour.source == .fitted && snap.weekly.source == .fitted)
        let five = snap.fiveHour.caption, week = snap.weekly.caption
        #expect(five.budget == 9_000_000)
        #expect(week.budget == 90_000_000)
        #expect(five.remaining == max(0, 9_000_000 - five.value))
        #expect(week.remaining == max(0, 90_000_000 - week.value))
        #expect(five.value == s.blockValue(unit: .tokens) && five.value > 0)
        // What the wall-clock helpers say instead: the fit has expired there.
        #expect(five.remaining != s.blockRemaining(unit: .tokens))
        #expect(week.remaining != s.weeklyRemaining(unit: .tokens))
    }

    @Test func captionHasNoBudgetForTheGaugeClaudeReports() {
        let path = writeStatusline(fiveHour: 40, sevenDay: nil)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let snap = store(statusline: path).liveSnapshot(now: Self.now)
        #expect(snap.fiveHour.source == .server)
        #expect(snap.fiveHour.caption.budget == nil && snap.fiveHour.caption.remaining == nil)
        #expect(snap.fiveHour.caption.value > 0)
        #expect(snap.weekly.source != .server)
        let week = snap.weekly.caption
        #expect(week.budget != nil && week.remaining == max(0, week.budget! - week.value))
    }

    /// Weighting is a gauge-unit choice: it may move `value`/`budget`/`remaining`/`weighted`, never
    /// the raw figures. An Opus turn makes the weighted value differ from the flat one.
    @Test func weightingMovesOnlyTheGaugeUnitFields() {
        let opus = TestSupport.entry(at: Self.now.addingTimeInterval(-3600), model: "claude-opus-4-8",
                                     input: 50_000, output: 5_000)
        let s = store(extra: [opus]) { $0.weightTokensByModel = true }
        let on = s.liveSnapshot(now: Self.now)
        s.weightTokensByModel = false
        s.recompute(now: Self.now)
        let off = s.liveSnapshot(now: Self.now)
        for (a, b) in [(on.fiveHour.caption, off.fiveHour.caption), (on.weekly.caption, off.weekly.caption)] {
            #expect(a.weighted && !b.weighted)
            #expect(a.value != b.value)
            #expect(a.usedWork == b.usedWork && a.usedTotal == b.usedTotal)
            #expect(a.usedUSD == b.usedUSD && a.blockStartedAt == b.blockStartedAt)
        }
        // Each caption from its own window: the turn two days back is in the week, not the session.
        let block = s.activeBlock!
        #expect(on.fiveHour.caption.usedWork == block.workTokens)
        #expect(on.fiveHour.caption.usedTotal == block.totalTokens)
        #expect(on.fiveHour.caption.blockStartedAt == Int(block.actualStart.timeIntervalSince1970))
        #expect(on.weekly.caption.usedWork == s.week.workTokens)
        #expect(on.weekly.caption.usedWork > on.fiveHour.caption.usedWork)
        #expect(on.weekly.caption.blockStartedAt == nil)
    }

    /// Three absolute-path projects across several cycle days, one turn in a subdirectory of its
    /// project (grouped by its project directory, not its cwd), one run at `/`, one with no cwd,
    /// one in the test user's home folder and one in `/Users` above it, a subagent turn with cache
    /// reads, and one turn before the cycle that neither breakdown may hold.
    private func projectStore() -> MetricsStore {
        let root = Self.projectRoot
        let day: TimeInterval = 86_400
        let extra = [
            TestSupport.entry(at: Self.now.addingTimeInterval(-5 * day), model: "claude-opus-4-8",
                              input: 11_000, output: 3_000, cacheRead: 90_000, project: "\(root)/Gamma"),
            TestSupport.entry(at: Self.now.addingTimeInterval(-9 * day), input: 7_000, output: 1_000,
                              project: "\(root)/Alpha/Sources/deep", projectDir: ProjectKey.encode("\(root)/Alpha")),
            TestSupport.entry(at: Self.now.addingTimeInterval(-12 * day), model: "claude-haiku-4-5",
                              input: 2_000, output: 500, cacheRead: 40_000, project: "/"),
            TestSupport.entry(at: Self.now.addingTimeInterval(-15 * day), input: 900, output: 100),
            TestSupport.entry(at: Self.now.addingTimeInterval(-40 * day), input: 5_000, output: 5_000,
                              project: "\(root)/Gamma"),
            // A session started in the home folder: its last path component is the account name.
            TestSupport.entry(at: Self.now.addingTimeInterval(-1 * day), input: 1_000, output: 1_000,
                              project: "/Users/claudepet-tester"),
            TestSupport.entry(at: Self.now.addingTimeInterval(-3 * day), input: 500, output: 500,
                              project: "/Users"),
            // Cache reads on a subagent turn, so the subagent work and total baselines differ.
            TestSupport.entry(at: Self.now.addingTimeInterval(-4 * day), model: "claude-sonnet-4-6",
                              input: 4_000, output: 2_000, cacheRead: 60_000, sidechain: true,
                              project: "\(root)/Beta"),
        ]
        return store(rich: true, extra: extra)
    }

    @Test func cycleDailyAndProjectRowsEachSumToTheCycle() {
        let s = projectStore()
        let snap = s.liveSnapshot(now: Self.now)
        let cycle = snap.periods.cycle
        #expect(cycle == .init(work: s.cycle.workTokens, total: s.cycle.totalTokens, usd: s.cycle.costUSD))
        #expect(snap.cycleDaily.count == s.cycleDaily.count)
        #expect(snap.cycleDaily.reduce(0) { $0 + $1.work } == cycle.work)
        #expect(snap.cycleDaily.reduce(0) { $0 + $1.total } == cycle.total)
        #expect(abs(snap.cycleDaily.reduce(0) { $0 + $1.usd } - cycle.usd) < 1e-9)
        let rows = snap.projects.rows
        #expect(snap.projects.window == "cycle")
        #expect(rows.count >= 4)
        #expect(rows.reduce(0) { $0 + $1.work } == cycle.work)
        #expect(rows.reduce(0) { $0 + $1.total } == cycle.total)
        #expect(abs(rows.reduce(0) { $0 + $1.usd } - cycle.usd) < 1e-9)
        // The subdirectory turn is Alpha's, not a project of its own.
        #expect(Set(rows.map(\.name)).isSuperset(of: ["Alpha", "Beta", "Gamma", "—"]))
        #expect(!rows.contains { $0.name == "deep" })
    }

    @Test func noProjectNameOrStringInTheFileIsAPath() throws {
        let snap = projectStore().liveSnapshot(now: Self.now)
        #expect(snap.projects.rows.allSatisfy { !$0.name.contains("/") && !$0.name.isEmpty })
        // The home folder and `/Users` above it get the fixed label, not the account name or "Users".
        #expect(Set(snap.projects.rows.map(\.name)) == ["Alpha", "Beta", "Gamma", "—", "~"])
        var strings: [String] = []
        func walk(_ v: Any) {
            if let s = v as? String { strings.append(s) }
            else if let a = v as? [Any] { a.forEach(walk) }
            else if let d = v as? [String: Any] { d.forEach { strings.append($0.key); walk($0.value) } }
        }
        walk(try JSONSerialization.jsonObject(with: snap.encoded()))
        #expect(!strings.isEmpty)
        for s in strings {
            #expect(!s.hasPrefix("/") && !s.contains("claudepet-tester"), "path in the file: \(s)")
        }
    }

    /// Each pace, subagent and period figure is the store's own at the builder's `now`. The golden
    /// store can't show a swapped pair (its work equals its total, its week its calendar week, its
    /// two daily averages each other), so this store makes every pair differ first.
    @Test func paceSubagentsAndPeriodsAreTheStoresOwnFigures() throws {
        let s = projectStore()
        let snap = s.liveSnapshot(now: Self.now)
        let cal = s.calendar
        // The store's token averages follow `tokenBasis`; the file carries both bases at once.
        s.tokenBasis = .work
        let avgWork = s.dailyAverage(unit: .tokens, now: Self.now, calendar: cal)
        let avgSubWork = s.subagentDailyAverage(unit: .tokens, now: Self.now, calendar: cal)
        s.tokenBasis = .total
        let avgTotal = s.dailyAverage(unit: .tokens, now: Self.now, calendar: cal)
        let avgSubTotal = s.subagentDailyAverage(unit: .tokens, now: Self.now, calendar: cal)
        let avgUSD = s.dailyAverage(unit: .usd, now: Self.now, calendar: cal)
        let avgSubUSD = s.subagentDailyAverage(unit: .usd, now: Self.now, calendar: cal)
        func amount(_ t: Totals) -> LiveSnapshot.Amount {
            .init(work: t.workTokens, total: t.totalTokens, usd: t.costUSD)
        }

        try #require(avgWork != avgTotal && avgSubWork != avgSubTotal)
        try #require(avgUSD != avgSubUSD && avgWork != avgSubWork && avgTotal != avgSubTotal)
        try #require(amount(s.week) != amount(s.calendarWeek))
        try #require(s.week.workTokens != s.week.totalTokens)
        try #require(s.today.sidechainWorkTokens != s.today.sidechainTotalTokens)

        #expect(snap.pace.avgWork == avgWork)
        #expect(snap.pace.avgTotal == avgTotal)
        #expect(snap.pace.avgUSD == avgUSD)
        #expect(snap.pace.baselineDays == MetricsStore.dailyBaselineDays)
        #expect(snap.subagents.subWork == s.today.sidechainWorkTokens)
        #expect(snap.subagents.subTotal == s.today.sidechainTotalTokens)
        #expect(snap.subagents.avgSubWork == avgSubWork)
        #expect(snap.subagents.avgSubTotal == avgSubTotal)
        #expect(snap.subagents.avgSubUSD == avgSubUSD)
        #expect(snap.periods.week == amount(s.week))
        #expect(snap.periods.calendarWeek == amount(s.calendarWeek))
        #expect(snap.periods.cycle == amount(s.cycle))
    }

    @Test func statsIsNullWithoutACache() {
        #expect(store().liveSnapshot(now: Self.now).stats == nil)
    }

    /// `/stats` days are UTC dates from integer arithmetic. The store's own calendar here is Buddhist
    /// in UTC+7, where the same instants read as year 2569 and the late-UTC turns as the next day.
    @Test func statsDaysAreUTCGregorianWhateverTheStoresCalendar() throws {
        let path = writeStats()
        defer { try? FileManager.default.removeItem(atPath: path) }
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "Asia/Bangkok")!
        #expect(buddhist.component(.year, from: Self.now) == 2569)
        let s = store {
            $0.statsCachePath = path
            $0.calendar = buddhist
        }
        let stats = try #require(s.liveSnapshot(now: Self.now).stats)

        let today = StatsDay.index(of: Self.now)
        #expect(StatsDay.index(year: 2025, month: 11, day: 15) == today - 370)
        #expect(stats.heatmap.map(\.date) == ["2025-11-15", "2026-11-01", "2026-11-18", "2026-11-19", "2026-11-20"])
        #expect(stats.heatmap.map(\.count) == [90, 120, 900, 220, 80])
        #expect(stats.heatmap.count <= LiveSnapshot.Stats.heatmapDays)
        #expect(stats.heatmap.allSatisfy { (1...4).contains($0.level) })
        // Quartiles over the whole history, the dropped days included.
        let snapshot = try #require(s.stats)
        for h in stats.heatmap {
            let c = h.date.split(separator: "-").map { Int($0)! }
            #expect(h.level == snapshot.activityLevel(StatsDay.index(year: c[0], month: c[1], day: c[2])))
        }
        #expect(stats.mostActiveDay == "2026-11-18")
        for d in stats.heatmap.map(\.date) + [stats.mostActiveDay!] {
            #expect(d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, "\(d)")
            #expect(d.hasPrefix("2025-") || d.hasPrefix("2026-"), "not a Gregorian year: \(d)")
        }
        #expect(stats.currentStreak == 3)
        #expect(stats.sessions == 42 && stats.messages == 1530)
        #expect(stats.longestSession == .init(durationSeconds: 7384, messages: 321,
                                              startedAt: snapshot.longestSession.map { Int($0.start.timeIntervalSince1970) }!))
        #expect(stats.favouriteModel == "claude-sonnet-4-6")   // most tokens including cache
        #expect(stats.models.first?.model == "claude-opus-4-8")  // ranked by work tokens
        #expect(stats.models.first?.totalTokens == 220_000 + 890_000 + 19_000_000 + 420_000)
    }

    /// No burn rate, countdown or age anywhere: 90 seconds inside one hour move nothing but the two
    /// clock fields. Shown failing once with a burn rate added to the 5h caption.
    @Test func theRichStoreIsByteStableInsideAnHour() throws {
        let (s, done) = goldenStore(); defer { done() }
        let a = s.liveSnapshot(now: Self.now, device: Self.fair)
        let b = s.liveSnapshot(now: Self.now.addingTimeInterval(90), device: Self.fair)
        #expect(a.stats != nil && !a.projects.rows.isEmpty && a.fiveHour.caption.blockStartedAt != nil)
        #expect(try a.contentBytes() == b.contentBytes())
    }

    @Test func deviceStateIsInTheContent() throws {
        let s = store()
        func reading(_ p: ThermalPressure) -> DeviceReading { .init(celsius: 60, pressure: p, cpuPercent: 1) }
        let fair = try s.liveSnapshot(now: Self.now, device: reading(.fair)).contentBytes()
        #expect(try s.liveSnapshot(now: Self.now, device: reading(.serious)).contentBytes() != fair)
        #expect(try s.liveSnapshot(now: Self.now, device: reading(.fair)).contentBytes() == fair)
        #expect(s.liveSnapshot(now: Self.now, device: reading(.critical)).device == "critical")
        #expect(s.liveSnapshot(now: Self.now, device: reading(.nominal)).device == "nominal")
    }

    /// °C as the header prints it (`Format.celsius` rounds), CPU raw so the reader can apply
    /// `Format.cpu`'s "<1%" edge itself; each null on its own when the header has no figure.
    /// Shown failing once with `deviceTempC` left unset by the builder.
    @Test func deviceTempAndCPUAreTheHeadersReading() throws {
        let s = store()
        let full = s.liveSnapshot(now: Self.now, device: Self.fair)
        #expect(full.device == "fair" && full.deviceTempC == 71 && full.deviceCPUPercent == 2.345)
        #expect(full.deviceSystemCPUPercent == 47.5 && full.deviceMemoryUsedBytes == 20_753_842_176
                && full.deviceMemoryTotalBytes == 25_769_803_776)
        #expect(Format.celsius(71.4) == "\(full.deviceTempC ?? -1)°C")
        let noSensor = s.liveSnapshot(now: Self.now,
                                      device: .init(celsius: nil, pressure: .serious, cpuPercent: 0.3))
        #expect(noSensor.device == "serious" && noSensor.deviceTempC == nil && noSensor.deviceCPUPercent == 0.3)
        let obj = try object(noSensor)
        #expect(obj.keys.contains("deviceTempC") && obj["deviceTempC"] is NSNull)
        let none = s.liveSnapshot(now: Self.now, device: nil)
        #expect(none.device == nil && none.deviceTempC == nil && none.deviceCPUPercent == nil)
    }

    /// `CLAUDEPET_DEVICE`'s string is parsed into the same `DeviceReading` the header and the
    /// writer read, so the verify hook's figures land in the file unchanged.
    @Test func theVerifyDeviceOverrideLandsInTheFile() throws {
        let fake = try #require(DeviceReading(fake: "71,fair,23"))
        let snap = store().liveSnapshot(now: Self.now, device: fake)
        #expect(snap.device == "fair" && snap.deviceTempC == 71 && snap.deviceCPUPercent == 23)
        let noSensor = try #require(DeviceReading(fake: "none,serious,3"))
        #expect(store().liveSnapshot(now: Self.now, device: noSensor).deviceTempC == nil)
    }

    /// A new CPU figure alone is new content, so the writer rewrites for it (ADR 0003).
    @Test func aCPUChangeAloneIsNewContent() throws {
        let s = store()
        func bytes(_ cpu: Double) throws -> Data {
            try s.liveSnapshot(now: Self.now, device: .init(celsius: 60, pressure: .fair, cpuPercent: cpu))
                .contentBytes()
        }
        #expect(try bytes(1.2) != bytes(1.3))
    }

    // MARK: - Animation

    /// What the widget shows: the engine's pet frame drawn over `GroundView`'s matrix.
    private func widgetFrame(_ pet: [[UInt8]], _ ground: GroundCondition) -> [[UInt8]] {
        let soil = GroundArt.matrix(for: ground)
        return zip(pet, soil).map { p, g in zip(p, g).map { $0 != 0 ? $0 : $1 } }
    }

    /// Every mood: frame 0 is the resting `grid`, each published state replays `MascotMachine`'s own
    /// frames and timing, `next` is its table, and no frame is listed twice.
    @Test func animationStatesAreTheMachinesFramesAndTiming() throws {
        let machine = MascotMachine()
        for emotion in MascotEmotion.allCases {
            let a = LiveSnapshot.animation(emotion: emotion, ground: .dry, weather: nil)
            #expect(a.frames[0] == LiveSnapshot.grid(emotion: emotion, ground: .dry))
            #expect(Set(a.frames.map { $0.flatMap { $0 } }).count == a.frames.count, "\(emotion) repeats a frame")
            let table = MascotMachine.nextStateTable(for: emotion)
            #expect(a.next.map(\.state) == table.map(\.state.rawValue))
            #expect(a.next.map(\.below) == table.map(\.below))
            #expect(a.next.last?.below == 1)
            #expect(Set(a.states.keys) == Set(MascotState.allCases.map(\.rawValue)))
            for (name, state) in a.states {
                let s = try #require(MascotState(rawValue: name))
                #expect(state.seconds == machine.frameDuration(for: s))
                #expect(state.frames.map { a.frames[$0] }
                        == machine.frames(for: s, emotion: emotion).map { widgetFrame($0, .dry) })
            }
            #expect(a.fps == AnimationRate.standard && a.lowPowerFps == AnimationRate.lowPower)
            #expect(a.maxStepSeconds == AnimationRate.maxStep)
        }
    }

    /// The published odds are the ones the engine rolls against: 2,000 picks per mood, read off
    /// `next` with the engine's RNG, name the state `nextState` picks every time. Shown failing once
    /// with `nextState` given a threshold of its own for one mood.
    @Test func nextIsTheTableTheEngineRollsAgainst() {
        for emotion in MascotEmotion.allCases {
            let next = LiveSnapshot.animation(emotion: emotion, ground: .lush, weather: nil).next
            var machine = MascotMachine(seed: 42)
            var rng = SeededRNG(seed: 42)
            for i in 0..<2_000 {
                let roll = Double(rng.next() % 1000) / 1000
                let read = next.first { roll < $0.below }?.state
                let picked = machine.nextState(for: emotion).rawValue
                #expect(read == picked, "\(emotion) pick \(i)")
                if read != picked { break }
            }
        }
    }

    /// A reader that plays the published data with the engine's RNG (xorshift64, seed 0xC1A0DE,
    /// `roll = next % 1000 / 1000`) shows the widget's exact frame at every step, through mood
    /// changes and stalls. Shown failing once with one state's published timing off the machine's.
    @Test func aReaderPlayingTheAnimationMatchesTheEngineFrameForFrame() throws {
        let engine = MascotEngine()
        var rng = SeededRNG(seed: 0xC1A0_DE)
        var state = "sit", index = 0, acc = 0.0
        var t = Date(timeIntervalSince1970: 1_000)
        engine.advance(to: t)
        let moods: [MascotEmotion] = [.neutral, .happy, .worried, .content, .sleeping, .celebrating]
        for (n, emotion) in moods.enumerated() {
            let a = LiveSnapshot.animation(emotion: emotion, ground: .lush, weather: nil)
            engine.setEmotion(emotion)
            // A mood change keeps the state and clamps the frame into its new sequence.
            index = min(index, try #require(a.states[state]).frames.count - 1)
            for step in 0..<400 {
                // A stall now and then exercises the clamp. The step is read back off the clock, as
                // the engine reads it, so both sides add the very same doubles.
                let next = t + (step % 50 == 49 ? 0.9 : 1.0 / 15)
                let dt = next.timeIntervalSince(t)
                t = next
                engine.advance(to: t)
                acc += min(dt, a.maxStepSeconds)
                while acc >= a.states[state]!.seconds {
                    acc -= a.states[state]!.seconds
                    index += 1
                    if index >= a.states[state]!.frames.count {
                        let roll = Double(rng.next() % 1000) / 1000
                        state = try #require(a.next.first { roll < $0.below }).state
                        index = 0
                    }
                }
                let shown = a.frames[a.states[state]!.frames[index]]
                let widget = widgetFrame(engine.currentFrame, .lush)
                #expect(shown == widget, "mood \(n) step \(step)")
                if shown != widget { return }
            }
        }
    }

    /// The writer skips the rewrite when the bytes match, so one scene must always encode to the same
    /// bytes. Pinned rather than encoded twice: two encodes in one process share a dictionary seed and
    /// agree even when key order isn't fixed. Shown failing once with `.sortedKeys` dropped (a new hash
    /// every run). Re-pin only for a deliberate change to the block.
    @Test func animationIsByteStablePerSceneAndMovesOnlyWithIt() throws {
        func bytes(_ e: MascotEmotion, _ g: GroundCondition, _ w: WeatherCondition?) throws -> Data {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]   // as `LiveSnapshot.encoded()`
            return try enc.encode(LiveSnapshot.animation(emotion: e, ground: g, weather: w))
        }
        var fnv = FNV1a()
        fnv.add(try bytes(.happy, .lush, .sunny))
        #expect(fnv.h == 0x1374_c3b5_75d9_d430, "0x\(String(fnv.h, radix: 16))")
        #expect(try bytes(.happy, .lush, .sunny) != bytes(.neutral, .lush, .sunny))
        #expect(try bytes(.happy, .lush, .sunny) != bytes(.happy, .dry, .sunny))
        #expect(try bytes(.happy, .lush, .sunny) != bytes(.happy, .lush, nil))
    }

    @Test func animationSkyIsTheEnginesMotionOrNullWhenWeatherIsOff() throws {
        let on = store().liveSnapshot(now: Self.now)
        let weather = try #require(WeatherCondition(rawValue: on.mascot.weather))
        #expect(on.mascot.animation.sky == .init(motion: WeatherEngine.motion(for: weather),
                                                 sprites: WeatherEngine.sprites))
        let off = store { $0.weatherEffectsEnabled = false }.liveSnapshot(now: Self.now)
        #expect(off.mascot.animation.sky == nil)
        let anim = try #require((object(off)["mascot"] as? [String: Any])?["animation"] as? [String: Any])
        #expect(anim.keys.contains("sky") && anim["sky"] is NSNull)
    }

    /// For every sky without rain or lightning (those are random, so only their parameters can be
    /// shared), a reader drawing the published motion and sprites reproduces the engine's frame
    /// exactly as clouds drift and wrap and the sun twinkles. Shown failing once with the engine's
    /// wrap edge moved off `sprites.wrapMargin`.
    @Test func aReaderDrawingTheSkyMatchesTheEngineWithoutRain() {
        let sp = WeatherEngine.sprites
        let rows = WeatherEngine.rows, cols = WeatherEngine.cols
        for condition in WeatherCondition.allCases {
            let m = WeatherEngine.motion(for: condition)
            guard m.rain == nil, m.lightning == nil else { continue }
            let engine = WeatherEngine(seed: 9)
            engine.setCondition(condition)
            var t = Date(timeIntervalSince1970: 1_000)
            engine.advance(to: t)
            var xs = m.clouds.map(\.x), phase = 0.0
            for step in 0..<1_500 {                       // 100 s: every cloud wraps at least once
                let next = t + 1.0 / 15
                let dt = next.timeIntervalSince(t)        // the engine's own step, to the last bit
                t = next
                engine.advance(to: t)
                phase += dt
                for i in xs.indices {
                    xs[i] += m.clouds[i].vx * dt
                    if xs[i] > Double(cols) + sp.wrapMargin { xs[i] = -sp.wrapMargin }
                    if xs[i] < -sp.wrapMargin { xs[i] = Double(cols) + sp.wrapMargin }
                }
                var g = [[UInt8]](repeating: [UInt8](repeating: 0, count: cols), count: rows)
                func plot(_ r: Int, _ c: Int, _ v: UInt8) {
                    if (0..<rows).contains(r), (0..<cols).contains(c) { g[r][c] = v }
                }
                if m.sun {
                    sp.sun.forEach { plot($0[0], $0[1], sp.inkSun) }
                    if let rate = m.raysPerSecond, Int(phase * rate) % 2 == 0 {
                        sp.rays.forEach { plot($0[0], $0[1], sp.inkSun) }
                    }
                }
                for (i, c) in m.clouds.enumerated() {
                    let r = Int(c.y.rounded(.down)), col = Int(xs[i].rounded(.down))
                    let ink = c.dark ? sp.inkCloudDark : sp.inkCloudLight
                    (sp.cloud + (c.big ? sp.cloudBig : [])).forEach { plot(r + $0[0], col + $0[1], ink) }
                }
                #expect(g == engine.currentFrame, "\(condition) step \(step)")
                if g != engine.currentFrame { break }
            }
        }
    }

    /// Rain and lightning can't be matched drop for drop, but the engine runs on exactly the
    /// published drop count and flashes only where the motion has lightning.
    @Test func rainAndLightningFollowThePublishedMotion() {
        for condition in WeatherCondition.allCases {
            let m = WeatherEngine.motion(for: condition)
            let engine = WeatherEngine(seed: 5)
            engine.setCondition(condition)
            #expect(engine.debugRainCount == (m.rain?.drops ?? 0), "\(condition)")
            var t = Date(timeIntervalSince1970: 1_000)
            engine.advance(to: t)
            for _ in 0..<(15 * 12) { t += 1.0 / 15; engine.advance(to: t) }
            #expect((engine.debugFlashCount > 0) == (m.lightning != nil), "\(condition)")
        }
    }
}
