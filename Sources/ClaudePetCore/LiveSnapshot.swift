import Foundation

/// Where a gauge's fraction comes from, in the order the gauge resolves it. Only `server` is
/// Claude's real %; every other source is a local estimate over a denominator ClaudePet chose.
public enum GaugeSource: String, Codable, Sendable, CaseIterable {
    case server, fitted, anchor, plan, custom
}

/// The **live snapshot**: what the widget and dashboard show, published to `~/.claude/claudepet/live.json` for
/// the Claude Desktop pane. docs/live-json.md is the contract; `Fixtures/live.json` pins it.
///
/// Absolute epochs only — no countdowns, no "synced 2m ago" — so the bytes stay identical between
/// real changes and the writer can skip a write that would change nothing. Optionals encode as an
/// explicit `null` rather than a missing key, so a reader can tell "none" from "an older version".
public struct LiveSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// Epoch seconds. A reader treats the file as dead once this is 10 minutes old.
    public var generatedAt: Int
    /// Epoch seconds: the store's next forced recompute.
    public var validUntil: Int
    public var fiveHour: Gauge
    public var weekly: Gauge
    public var today: Today
    public var cost: Cost
    public var codex: [CodexWindow]
    public var mascot: Mascot

    // The blocks below were added under version 1 (spec #25): a new writer always writes every one,
    // `null` or `[]` when empty, so a reader can take an absent block to mean an older writer.
    public var todayByModel: [ModelRow]
    public var pace: Pace
    public var periods: Periods
    public var days7: [Day]
    public var hours24: [Hour]
    public var account: Account
    public var subagents: Subagents
    public var cycleDaily: [Day]
    public var projects: Projects
    public var stats: Stats?
    /// The Mac's coarse thermal state, lowercased `ThermalPressure.label`. Injected by the app
    /// target: Core has no access to it.
    public var device: String?
    /// The header's °C (whole degrees) and ClaudePet's own CPU % (raw), ADR 0003. They move on most
    /// device samples, so the file rewrites about every tick while the app runs; the owner accepted
    /// that trade.
    public var deviceTempC: Int? = nil
    public var deviceCPUPercent: Double? = nil
    /// The whole Mac's CPU (0…100, raw) and memory. New keys rather than a new meaning for
    /// `deviceCPUPercent`, so an older reader still labels what it reads correctly.
    public var deviceSystemCPUPercent: Double? = nil
    public var deviceMemoryUsedBytes: Int? = nil
    public var deviceMemoryTotalBytes: Int? = nil

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encode(validUntil, forKey: .validUntil)
        try c.encode(fiveHour, forKey: .fiveHour)
        try c.encode(weekly, forKey: .weekly)
        try c.encode(today, forKey: .today)
        try c.encode(cost, forKey: .cost)
        try c.encode(codex, forKey: .codex)
        try c.encode(mascot, forKey: .mascot)
        try c.encode(todayByModel, forKey: .todayByModel)
        try c.encode(pace, forKey: .pace)
        try c.encode(periods, forKey: .periods)
        try c.encode(days7, forKey: .days7)
        try c.encode(hours24, forKey: .hours24)
        try c.encode(account, forKey: .account)
        try c.encode(subagents, forKey: .subagents)
        try c.encode(cycleDaily, forKey: .cycleDaily)
        try c.encode(projects, forKey: .projects)
        try c.encode(stats, forKey: .stats)
        try c.encode(device, forKey: .device)
        try c.encode(deviceTempC, forKey: .deviceTempC)
        try c.encode(deviceCPUPercent, forKey: .deviceCPUPercent)
        try c.encode(deviceSystemCPUPercent, forKey: .deviceSystemCPUPercent)
        try c.encode(deviceMemoryUsedBytes, forKey: .deviceMemoryUsedBytes)
        try c.encode(deviceMemoryTotalBytes, forKey: .deviceMemoryTotalBytes)
    }

    public struct Gauge: Codable, Equatable, Sendable {
        public var fraction: Double
        public var resetsAt: Int?
        public var source: GaugeSource
        /// When Claude reported this % (the statusline cache's mtime); null unless `source` is server.
        public var asOf: Int?
        public var caption: Caption
        /// False when the account's plan enforces no such window (the 5h gauge on Ultra): the widget
        /// draws no gauge then. Always true for `weekly`. Added under v1, so a reader that finds it
        /// missing has an older writer and draws the gauge as before.
        public var limited: Bool

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(limited, forKey: .limited)
            try c.encode(fraction, forKey: .fraction)
            try c.encode(resetsAt, forKey: .resetsAt)
            try c.encode(source, forKey: .source)
            try c.encode(asOf, forKey: .asOf)
            try c.encode(caption, forKey: .caption)
        }
    }

    /// What the gauge's caption prints. `value`/`budget`/`remaining` are in gauge units (weighted
    /// tokens when `weighted`), the `used*` figures raw; the widget prints both. No burn rate: it
    /// moves every tick, so the reader derives it from `blockStartedAt`.
    public struct Caption: Codable, Equatable, Sendable {
        public var unit: BudgetUnit
        public var weighted: Bool
        public var value: Double
        /// Null when the gauge is Claude's own % (`source == server`): there is no local denominator.
        public var budget: Double?
        public var remaining: Double?
        public var usedWork: Int
        public var usedTotal: Int
        public var usedUSD: Double
        /// The 5h session's first turn, which the widget's burn rate divides from. Always null on
        /// the weekly gauge, which shows no burn.
        public var blockStartedAt: Int?

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(unit, forKey: .unit)
            try c.encode(weighted, forKey: .weighted)
            try c.encode(value, forKey: .value)
            try c.encode(budget, forKey: .budget)
            try c.encode(remaining, forKey: .remaining)
            try c.encode(usedWork, forKey: .usedWork)
            try c.encode(usedTotal, forKey: .usedTotal)
            try c.encode(usedUSD, forKey: .usedUSD)
            try c.encode(blockStartedAt, forKey: .blockStartedAt)
        }
    }

    public struct ModelRow: Codable, Equatable, Sendable {
        public var family: String
        public var workTokens: Int
        public var totalTokens: Int
        public var costUSD: Double
        public var unpriced: Bool
    }

    /// The "/day avg" baselines over the last `baselineDays` prior active days; 0 with no history.
    public struct Pace: Codable, Equatable, Sendable {
        public var avgWork: Double
        public var avgTotal: Double
        public var avgUSD: Double
        public var baselineDays: Int
    }

    public struct Amount: Codable, Equatable, Sendable {
        public var work: Int
        public var total: Int
        public var usd: Double
    }

    /// `week` is the rate-limit window, `calendarWeek` Sunday to Sunday, `cycle` the billing cycle.
    public struct Periods: Codable, Equatable, Sendable {
        public var week: Amount
        public var calendarWeek: Amount
        public var cycle: Amount
    }

    /// One local calendar day. `date` is the epoch of its local midnight.
    public struct Day: Codable, Equatable, Sendable {
        public var date: Int
        public var work: Int
        public var total: Int
        public var usd: Double
        public var subWork: Int
        public var subTotal: Int
    }

    public struct Hour: Codable, Equatable, Sendable {
        public var hour: Int
        public var work: Int
        public var total: Int
        public var usd: Double
    }

    public struct Account: Codable, Equatable, Sendable {
        public var plan: String
        public var monthlyPriceUSD: Double
        public var creditSpentUSD: Double
        public var creditLimitUSD: Double
        public var creditBalanceUSD: Double
    }

    /// Today's subagent slice and its own baselines (which pick their own active days).
    public struct Subagents: Codable, Equatable, Sendable {
        public var subWork: Int
        public var subTotal: Int
        public var avgSubWork: Double
        public var avgSubTotal: Double
        public var avgSubUSD: Double
    }

    /// Every project row of `window`, so the rows sum to that window's total. `name` is the
    /// folder's own name, never a path: the file is readable by any local process.
    public struct Projects: Codable, Equatable, Sendable {
        public var window: String
        public var rows: [ProjectRow]
    }

    public struct ProjectRow: Codable, Equatable, Sendable {
        public var name: String
        public var work: Int
        public var total: Int
        public var usd: Double
    }

    /// `/stats` as Claude Code would print it now. Every day is a UTC `YYYY-MM-DD`, built from
    /// `StatsDay` arithmetic and never a `Calendar` (docs/architecture/stats.md).
    public struct Stats: Codable, Equatable, Sendable {
        public var isLive: Bool
        public var models: [StatsModel]
        public var sessions: Int
        public var messages: Int
        public var activeDays: Int
        public var totalDays: Int
        public var currentStreak: Int
        public var longestStreak: Int
        public var longestSession: StatsSessionRow?
        public var firstSessionAt: Int?
        public var mostActiveDay: String?
        public var peakHour: Int?
        /// Raw model id, as in `models`.
        public var favouriteModel: String?
        /// Active days of the last `heatmapDays` UTC days, oldest first.
        public var heatmap: [HeatDay]

        /// 53 weeks: `/stats`' grid.
        public static let heatmapDays = 371

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(isLive, forKey: .isLive)
            try c.encode(models, forKey: .models)
            try c.encode(sessions, forKey: .sessions)
            try c.encode(messages, forKey: .messages)
            try c.encode(activeDays, forKey: .activeDays)
            try c.encode(totalDays, forKey: .totalDays)
            try c.encode(currentStreak, forKey: .currentStreak)
            try c.encode(longestStreak, forKey: .longestStreak)
            try c.encode(longestSession, forKey: .longestSession)
            try c.encode(firstSessionAt, forKey: .firstSessionAt)
            try c.encode(mostActiveDay, forKey: .mostActiveDay)
            try c.encode(peakHour, forKey: .peakHour)
            try c.encode(favouriteModel, forKey: .favouriteModel)
            try c.encode(heatmap, forKey: .heatmap)
        }
    }

    public struct StatsModel: Codable, Equatable, Sendable {
        public var model: String
        public var workTokens: Int
        /// Cache included: the terminal `/stats` "Total tokens".
        public var totalTokens: Int
    }

    public struct StatsSessionRow: Codable, Equatable, Sendable {
        public var durationSeconds: Int
        public var messages: Int
        public var startedAt: Int
    }

    /// `["YYYY-MM-DD", count, level]`: a 3-element array, not an object, to keep a year of them small.
    /// `level` is `/stats`' 1…4 shading, whose quartiles span the whole history, not this window.
    public struct HeatDay: Codable, Equatable, Sendable {
        public var date: String
        public var count: Int
        public var level: Int

        public init(date: String, count: Int, level: Int) {
            self.date = date
            self.count = count
            self.level = level
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            date = try c.decode(String.self)
            count = try c.decode(Int.self)
            level = try c.decode(Int.self)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(date)
            try c.encode(count)
            try c.encode(level)
        }
    }

    /// `YYYY-MM-DD` of a `StatsDay` index — integer arithmetic only, so no calendar (Buddhist year
    /// 2569) or time zone can reach it.
    public static func utcDay(_ index: Int) -> String {
        let c = StatsDay.components(index)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The fixed name of a row whose project is a home folder (`/Users/<name>`, `/home/<name>`) or
    /// the folder that holds the homes.
    public static let homeProjectName = "~"

    /// A folder name safe to publish: the last path component, "~" for a home folder, and "—" for
    /// anything that is empty or still holds a separator (`/` itself).
    ///
    /// A session started in the home folder resolves to `/Users/<name>`, whose last component is the
    /// account name — so the last component alone would write the username into a file any local
    /// process can read. The home is recognised by its path shape rather than read from the machine,
    /// so Core stays free of the environment and the label cannot depend on who runs it.
    static func projectName(_ p: ProjectTotal) -> String {
        let parts = p.path.split(separator: "/", omittingEmptySubsequences: true)
        if p.path.hasPrefix("/"), (1...2).contains(parts.count),
           ["users", "home"].contains(parts[0].lowercased()) {
            return homeProjectName
        }
        let name = p.displayName
        return name.isEmpty || name.contains("/") ? "—" : name
    }

    public struct Today: Codable, Equatable, Sendable {
        public var workTokens: Int
        public var totalTokens: Int
        public var tokenBasis: TokenBasis
        public var countRepeatedLogLines: Bool
        public var includeSubagents: Bool
    }

    /// Notional API-equivalent USD, always cache-inclusive — never routed through `TokenBasis`.
    public struct Cost: Codable, Equatable, Sendable {
        public var todayUSD: Double
        public var weekUSD: Double
        public var cycleUSD: Double
        public var cycleStart: Int?
        public var cycleResetsAt: Int?

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(todayUSD, forKey: .todayUSD)
            try c.encode(weekUSD, forKey: .weekUSD)
            try c.encode(cycleUSD, forKey: .cycleUSD)
            try c.encode(cycleStart, forKey: .cycleStart)
            try c.encode(cycleResetsAt, forKey: .cycleResetsAt)
        }
    }

    public struct CodexWindow: Codable, Equatable, Sendable {
        public var windowMinutes: Int
        public var utilization: Double
        public var resetsAt: Int
        public var recordedAt: Int
        public var workTokens: Int?
        public var hasReset: Bool

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(windowMinutes, forKey: .windowMinutes)
            try c.encode(utilization, forKey: .utilization)
            try c.encode(resetsAt, forKey: .resetsAt)
            try c.encode(recordedAt, forKey: .recordedAt)
            try c.encode(workTokens, forKey: .workTokens)
            try c.encode(hasReset, forKey: .hasReset)
        }
    }

    public struct Mascot: Codable, Equatable, Sendable {
        public var emotion: String
        public var ground: String
        public var weather: String
        /// 16×16 palette indices: the static resting face over the ground, 0 = transparent.
        public var grid: [[UInt8]]
        /// 16×22 static weather frame, or null when weather effects are off.
        public var sky: [[UInt8]]?
        /// Palette index (as a string — JSON keys are strings) → `#RRGGBB`.
        public var palette: [String: String]
        /// How the widget animates this scene, added under v1 (ADR 0003).
        public var animation: Animation

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(emotion, forKey: .emotion)
            try c.encode(ground, forKey: .ground)
            try c.encode(weather, forKey: .weather)
            try c.encode(grid, forKey: .grid)
            try c.encode(sky, forKey: .sky)
            try c.encode(palette, forKey: .palette)
            try c.encode(animation, forKey: .animation)
        }
    }

    /// The widget's animation for one mood, ground and sky, as static data: a function of those three
    /// and the weather toggle only, so it holds still byte for byte until the scene itself changes.
    /// Built from the code the widget draws with (`MascotMachine`, `WeatherEngine.motion`), never a
    /// copy of it.
    public struct Animation: Codable, Equatable, Sendable {
        /// `AnimationRate.standard` and `.lowPower`: the draw rates, not the frame timing.
        public var fps: Double
        public var lowPowerFps: Double
        /// The longest step one draw advances, so a resumed scene doesn't fast-forward.
        public var maxStepSeconds: Double
        /// Distinct 16×16 pet-over-ground frames; `states` index into this. Frame 0 is `grid`.
        public var frames: [[[UInt8]]]
        /// Every `MascotState` by name, even one `next` can't pick in this mood: a mood change keeps
        /// the state the pet is in and swaps only its face, so a pane mid-hop when the pet turns
        /// worried finishes the hop with worried frames, as the widget does.
        public var states: [String: State]
        /// The pick made each time a state's frames run out, as cumulative bounds over a roll in
        /// [0, 1): the first row whose `below` exceeds the roll wins.
        public var next: [Pick]
        /// The sky's simulation, or null when weather effects are off.
        public var sky: Sky?

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(fps, forKey: .fps)
            try c.encode(lowPowerFps, forKey: .lowPowerFps)
            try c.encode(maxStepSeconds, forKey: .maxStepSeconds)
            try c.encode(frames, forKey: .frames)
            try c.encode(states, forKey: .states)
            try c.encode(next, forKey: .next)
            try c.encode(sky, forKey: .sky)
        }
    }

    public struct State: Codable, Equatable, Sendable {
        /// Indices into `Animation.frames`, played in order.
        public var frames: [Int]
        /// How long each frame shows.
        public var seconds: Double
    }

    public struct Pick: Codable, Equatable, Sendable {
        public var state: String
        public var below: Double
    }

    public struct Sky: Codable, Equatable, Sendable {
        public var motion: SkyMotion
        public var sprites: SkySprites
    }

    /// Sorted keys, so two encodings of one state are byte-identical.
    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// The bytes with the two clock fields blanked — what the writer compares to skip a no-op write.
    public func contentBytes() throws -> Data {
        var s = self
        s.generatedAt = 0
        s.validUntil = 0
        return try s.encoded()
    }

    /// The widget's pet over its ground on one lattice. The pet wins a shared cell, though by
    /// construction there is none (docs/architecture/mascot.md).
    public static func grid(emotion: MascotEmotion, ground: GroundCondition) -> [[UInt8]] {
        composite(MascotArt.face(emotion), over: GroundArt.matrix(for: ground))
    }

    private static func composite(_ pet: [[UInt8]], over soil: [[UInt8]]) -> [[UInt8]] {
        zip(pet, soil).map { p, g in zip(p, g).map { $0 != 0 ? $0 : $1 } }
    }

    /// The widget's animation of `emotion` over `ground`, with `weather`'s sky unless it is nil
    /// (weather effects off). Frames are deduplicated in first-use order over `MascotState.allCases`,
    /// `sit` first, so frame 0 is the resting face `grid` shows and one scene always lists them the
    /// same way.
    public static func animation(emotion: MascotEmotion, ground: GroundCondition,
                                 weather: WeatherCondition?) -> Animation {
        let machine = MascotMachine()
        let soil = GroundArt.matrix(for: ground)
        var frames: [[[UInt8]]] = []
        func index(_ pet: [[UInt8]]) -> Int {
            let f = composite(pet, over: soil)
            if let i = frames.firstIndex(of: f) { return i }
            frames.append(f)
            return frames.count - 1
        }
        var states: [String: State] = [:]
        for s in MascotState.allCases {
            states[s.rawValue] = State(frames: machine.frames(for: s, emotion: emotion).map(index),
                                       seconds: machine.frameDuration(for: s))
        }
        return Animation(fps: AnimationRate.standard, lowPowerFps: AnimationRate.lowPower,
                         maxStepSeconds: AnimationRate.maxStep, frames: frames, states: states,
                         next: MascotMachine.nextStateTable(for: emotion)
                             .map { Pick(state: $0.state.rawValue, below: $0.below) },
                         sky: weather.map { Sky(motion: WeatherEngine.motion(for: $0),
                                                sprites: WeatherEngine.sprites) })
    }
}

private func epoch(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded(.down)) }

extension MetricsStore {
    /// The snapshot of this store at `now`. Every figure goes through a `now`-taking resolution —
    /// never a helper that reads `Date()` itself (`blockRemaining`, `weeklyRemaining`) — so a
    /// pinned clock pins the whole file. `device` comes from the app target; Core can't read it.
    public func liveSnapshot(now: Date, device: DeviceReading? = nil) -> LiveSnapshot {
        func gauge(_ w: GaugeWindow) -> LiveSnapshot.Gauge {
            let source = gaugeSource(w, unit: budgetUnit, now: now)
            return .init(fraction: gaugeFraction(w, unit: budgetUnit, now: now),
                         resetsAt: resetDate(w, now: now).map(epoch),
                         source: source,
                         asOf: source == .server ? serverUsage.map { epoch($0.asOf) } : nil,
                         caption: caption(w, source: source, now: now),
                         limited: w == .weekly || hasSessionLimit(now: now))
        }
        func mean(_ pick: (DayTotal) -> Double) -> Double { priorDayMean(pick, now: now, calendar: calendar) }
        func amount(_ t: Totals) -> LiveSnapshot.Amount {
            .init(work: t.workTokens, total: t.totalTokens, usd: t.costUSD)
        }
        func day(_ d: DayTotal) -> LiveSnapshot.Day {
            .init(date: epoch(d.date), work: d.workTokens, total: d.totalTokens, usd: d.costUSD,
                  subWork: d.sidechainWorkTokens, subTotal: d.sidechainTotalTokens)
        }
        let emotion = mascotEmotion(now: now)
        let ground = groundCondition(now: now)
        let weather = WeatherCondition.from(emotion)
        return LiveSnapshot(
            version: LiveSnapshot.currentVersion,
            generatedAt: epoch(now),
            validUntil: epoch(max(nextRecomputeAt, now)),
            fiveHour: gauge(.block),
            weekly: gauge(.weekly),
            today: .init(workTokens: today.workTokens, totalTokens: today.totalTokens,
                         tokenBasis: tokenBasis, countRepeatedLogLines: countRepeatedLogLines,
                         includeSubagents: includeSubagents),
            cost: .init(todayUSD: today.costUSD, weekUSD: week.costUSD, cycleUSD: cycle.costUSD,
                        cycleStart: cycleStart.map(epoch), cycleResetsAt: cycleReset.map(epoch)),
            // Already mapped through `asReset()` by `recompute()`, exactly as the widget reads it.
            codex: codexUsage.map {
                .init(windowMinutes: $0.windowMinutes, utilization: $0.utilization,
                      resetsAt: epoch($0.resetsAt), recordedAt: epoch($0.recordedAt),
                      workTokens: $0.tokensUsed, hasReset: $0.hasReset)
            },
            mascot: .init(emotion: emotion.rawValue, ground: ground.rawValue, weather: weather.rawValue,
                          grid: LiveSnapshot.grid(emotion: emotion, ground: ground),
                          sky: weatherEffectsEnabled ? WeatherEngine.staticFrame(for: weather) : nil,
                          palette: Dictionary(uniqueKeysWithValues:
                              MascotPalette.hex.map { (String($0.key), $0.value) }),
                          animation: LiveSnapshot.animation(emotion: emotion, ground: ground,
                                                            weather: weatherEffectsEnabled ? weather : nil)),
            todayByModel: todayByModel.map {
                .init(family: $0.family.rawValue, workTokens: $0.workTokens,
                      totalTokens: $0.totalTokens, costUSD: $0.costUSD, unpriced: $0.unpriced)
            },
            // Per field rather than per `tokenBasis`, from the same sample `dailyAverage` takes.
            pace: .init(avgWork: mean { Double($0.workTokens) }, avgTotal: mean { Double($0.totalTokens) },
                        avgUSD: dailyAverage(unit: .usd, now: now, calendar: calendar),
                        baselineDays: MetricsStore.dailyBaselineDays),
            periods: .init(week: amount(week), calendarWeek: amount(calendarWeek), cycle: amount(cycle)),
            days7: calendarWeekDaily.map(day),
            hours24: todayHourly.map {
                .init(hour: $0.hour, work: $0.workTokens, total: $0.totalTokens, usd: $0.costUSD)
            },
            account: .init(plan: plan.displayName, monthlyPriceUSD: monthlyPrice,
                           creditSpentUSD: creditSpent, creditLimitUSD: creditLimit,
                           creditBalanceUSD: creditBalance),
            subagents: .init(subWork: today.sidechainWorkTokens, subTotal: today.sidechainTotalTokens,
                             avgSubWork: mean { Double($0.sidechainWorkTokens) },
                             avgSubTotal: mean { Double($0.sidechainTotalTokens) },
                             avgSubUSD: subagentDailyAverage(unit: .usd, now: now, calendar: calendar)),
            cycleDaily: cycleDaily.map(day),
            // Every row, not the top 8: the rows must sum to `periods.cycle`.
            projects: .init(window: "cycle", rows: cycleByProject.map {
                .init(name: LiveSnapshot.projectName($0), work: $0.workTokens,
                      total: $0.totalTokens, usd: $0.costUSD)
            }),
            stats: stats.map { liveStats($0, now: now) },
            device: device.map { $0.pressure.label.lowercased() },
            // °C rounded exactly as the header prints it. CPU is left raw: any rounding moves a value
            // across one of `Format.cpu`'s edges ("CPU <1%" against 0 or 1), so the reader rounds it.
            deviceTempC: device?.celsius.map { Int($0.rounded()) },
            deviceCPUPercent: device?.cpuPercent,
            deviceSystemCPUPercent: device?.systemCPUPercent,
            deviceMemoryUsedBytes: device?.memoryUsedBytes,
            deviceMemoryTotalBytes: device?.memoryTotalBytes)
    }

    /// Each gauge's caption from its own window alone. The budget is resolved at `now`, so a fit
    /// that has aged out by then is not the denominator, whatever the wall clock says.
    private func caption(_ w: GaugeWindow, source: GaugeSource, now: Date) -> LiveSnapshot.Caption {
        let unit = budgetUnit
        let block = w == .block
        let value = block ? blockValue(unit: unit) : weeklyValue(unit: unit)
        let budget: Double? = source == .server ? nil
            : (block ? blockBudget(unit: unit, now: now) : weeklyBudget(unit: unit, now: now))
        let b = block ? activeBlock : nil
        return .init(unit: unit, weighted: unit == .tokens && weightTokensByModel, value: value,
                     budget: budget, remaining: budget.map { max(0, $0 - value) },
                     usedWork: block ? (b?.workTokens ?? 0) : week.workTokens,
                     usedTotal: block ? (b?.totalTokens ?? 0) : week.totalTokens,
                     usedUSD: block ? (b?.costUSD ?? 0) : week.costUSD,
                     blockStartedAt: b.map { epoch($0.actualStart) })
    }

    private func liveStats(_ s: StatsSnapshot, now: Date) -> LiveSnapshot.Stats {
        let today = StatsDay.index(of: now)
        let window = (today - LiveSnapshot.Stats.heatmapDays + 1)...today
        let heatmap = s.dailyMessages
            .filter { window.contains($0.key) && $0.value > 0 }
            .sorted { $0.key < $1.key }
            .map { LiveSnapshot.HeatDay(date: LiveSnapshot.utcDay($0.key), count: $0.value,
                                        level: s.activityLevel($0.key)) }
        return .init(
            isLive: s.isLive,
            models: s.models.map { .init(model: $0.model, workTokens: $0.workTokens, totalTokens: $0.allTokens) },
            sessions: s.totalSessions, messages: s.totalMessages,
            activeDays: s.activeDays, totalDays: s.totalDays,
            currentStreak: s.currentStreak, longestStreak: s.longestStreak,
            longestSession: s.longestSession.map {
                .init(durationSeconds: Int($0.duration.rounded(.down)), messages: $0.messageCount,
                      startedAt: epoch($0.start))
            },
            firstSessionAt: s.firstSessionDate.map(epoch),
            mostActiveDay: s.mostActiveDay.flatMap { StatsDay.index(of: $0) }.map(LiveSnapshot.utcDay),
            peakHour: s.peakHour,
            favouriteModel: s.favouriteModel?.model,
            heatmap: heatmap)
    }
}

/// Publishes snapshots to one file. Atomic (a temp file in the same directory, then `rename`), so a
/// reader never sees half a file; skips a write that would change nothing but the clock fields,
/// except that it rewrites at least every `livenessInterval` so a reader can tell a quiet ClaudePet
/// from a dead one.
///
/// It has no default path on purpose: only the normal app flow passes the real one, so `swift test`
/// and every `CLAUDEPET_*` render path can't reach the user's live file.
public final class LiveSnapshotWriter {
    public static let livenessInterval: TimeInterval = 5 * 60
    /// `~/.claude/claudepet/live.json` — outside `~/.claude/projects`, the FSEvents root, so a write
    /// can never trigger a scan.
    public static var standardURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/claudepet/live.json")
    }

    public let url: URL
    private var lastContent: Data?
    private var lastWriteAt: Date?
    public private(set) var writeCount = 0

    public init(url: URL) { self.url = url }

    /// Returns whether it wrote.
    @discardableResult
    public func publish(_ snapshot: LiveSnapshot, now: Date) -> Bool {
        guard let content = try? snapshot.contentBytes() else { return false }
        if content == lastContent, let last = lastWriteAt,
           now.timeIntervalSince(last) < Self.livenessInterval { return false }
        guard let data = try? snapshot.encoded(), write(data) else { return false }
        lastContent = content
        lastWriteAt = now
        writeCount += 1
        return true
    }

    private func write(_ data: Data) -> Bool {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: tmp)
        } catch { return false }
        // POSIX rename replaces the target in one step; FileManager's move refuses an existing one.
        guard rename(tmp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return true
    }
}
