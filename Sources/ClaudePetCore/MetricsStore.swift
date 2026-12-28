import Foundation
import Observation

/// Widget shape: the wide two-column card (default) or the original tall single column.
public enum WidgetLayout: String, CaseIterable, Sendable { case landscape, vertical }

/// The view model the UI and mascot read from. Scans `~/.claude` off the main
/// actor, recomputes aggregates, and publishes them on the main actor.
@MainActor
@Observable
public final class MetricsStore {
    // Aggregates
    public var today = Totals()
    public var week = Totals()
    public var allTime = Totals()
    public var cycle = Totals()                  // current billing cycle
    public var todayByModel: [ModelTotal] = []
    public var weekDaily: [DayTotal] = []
    public var calendarWeek = Totals()
    public var calendarWeekDaily: [DayTotal] = []
    public var todayHourly: [HourTotal] = []      // today's usage in 24 local-hour buckets
    public var cycleDaily: [DayTotal] = []        // one bucket per calendar date the billing cycle
    public var cycleByProject: [ProjectTotal] = []  // touches, and that same window split by project
    public var allTimeByProject: [ProjectTotal] = []
                                                 // — each sums exactly to `cycle` (dashboard only)
    public var allTimeDaily: [DayTotal] = []      // lifetime per-day history, oldest first, active
                                                 // days only — the pace baselines' source
    public var unknownModels: Set<String> = []
    public var activeBlock: UsageBlock?
    public var weekReset: Date?                   // end of the current fixed weekly window
    public private(set) var cycleStart: Date?      // start of the current billing cycle
    public private(set) var cycleReset: Date?      // end of the current billing cycle (next anniversary)
    public private(set) var serverUsage: StatuslineUsage?   // real 5h/7d from the statusline cache (local file read; no token/network)
    /// Codex's own quota windows — from Codex's rollouts, else the statusline's Codex cache — with
    /// any window that has already ended shown as reset (`CodexLimit.asReset`). Empty on a machine with no Codex — the UI hides
    /// the row rather than drawing it at 0%, which would be a claim about a tool that isn't installed.
    public private(set) var codexUsage: [CodexLimit] = []

    // Config (user-editable; persisted to UserDefaults)
    public var pricing = PricingTable.default
    public var budgetUnit: BudgetUnit = .tokens
    public var tokenBudget: Int = 2_000_000     // work tokens per 5h block
    public var costBudget: Double = 200          // notional API-equivalent $ per 5h block
    public var weeklyTokenBudget: Int = 20_000_000
    public var weeklyCostBudget: Double = 2000
    public var includeSubagents = true
    /// Count every logged assistant line instead of one per `message.id` — reproduces Claude
    /// Code's `/stats` figure. Off by default: about half of logged lines repeat an id already
    /// seen, and 99.7% of repeated ids carry identical usage on every copy, so they are re-logs of
    /// one API response rather than extra consumption. Counting them roughly doubles every number.
    public var countRepeatedLogLines = false
    public var weightTokensByModel = true        // gauge counts Opus tokens heavier than Haiku (cost-weighted)
    public var tokenBasis: TokenBasis = .total   // per-day token figures: cache-inclusive total (default) vs work (in+out)
    public var widgetScale: Double = 1.0         // uniform zoom (all resize handles + slider)
    public var widgetLayout: WidgetLayout = .landscape   // wide two-column (default) vs tall single column
    public var weatherEffectsEnabled = true      // ambient weather + celebrations behind the pet
    public var account: AccountInfo = .unknown   // plan + subscription start
    public var plan: AccountPlan { account.plan }
    public var autoBudgetFromPlan = true         // budget follows the plan unless overridden
    public var autoPeakBudget = true             // size the budget from your own usage (overrides plan)
    public var peakHeadroom = 0.15               // budget = anchor × (1 + this); 100% sits just above a heavy window

    // The auto-budget denominator, recomputed each pass. Despite the names these are NOT maxima:
    // `PeakEstimator` takes a fixed quantile of the completed windows so the 5h and weekly gauges
    // stay calibrated alike as their (very differently sized) window pools grow.
    public private(set) var peakBlockWork = 0
    public private(set) var peakBlockWeighted = 0.0
    public private(set) var peakBlockCost = 0.0
    public private(set) var peakWeekWork = 0
    public private(set) var peakWeekWeighted = 0.0
    public private(set) var peakWeekCost = 0.0

    /// Where the gauge budget comes from. A UI convenience over the two flags below.
    public enum BudgetSource: String, CaseIterable, Sendable { case auto, plan, custom }
    public var budgetSource: BudgetSource {
        get { autoPeakBudget ? .auto : (autoBudgetFromPlan ? .plan : .custom) }
        set {
            switch newValue {
            case .auto:   autoPeakBudget = true
            case .plan:   autoPeakBudget = false; autoBudgetFromPlan = true
            case .custom: autoPeakBudget = false; autoBudgetFromPlan = false
            }
        }
    }
    public var keepOnTop = false                 // always-on-top vs normal (clickable, coverable)
    public var monthlyPrice: Double = 0          // actual subscription $ paid per cycle (editable)
    public var creditSpent: Double = 0           // usage-credit $ spent this cycle (server-side; editable)
    public var creditLimit: Double = 0           // monthly spend limit for usage credits
    public var creditBalance: Double = 0         // current usage-credit balance
    public var showOnAllSpaces = false           // join all Spaces (can cover fullscreen) vs this Space only
    public var sessionResetOffset: Double = 0    // seconds added to the 5h session window (reset calibration)
    /// Ask `codex app-server` for Codex's live quota (see `CodexAppServerReader`). Off by default: it
    /// is the one feature where a process ClaudePet starts reaches the network, with Codex's own login.
    public var codexLiveEnabled = false
    public var weeklyResetWeekday = 2            // weekly reset day (Calendar: 1=Sun … 2=Mon … 7=Sat); default Monday
    public var weeklyResetHour = 15              // hour of the weekly reset, local 24h (default 3 PM)
    public var weeklyResetMinute = 0             // minute of the weekly reset, local
    public var billingCycleDayOverride: Int?     // manual day-of-month (1–31) override for the billing
                                                  // cycle anchor, for accounts (e.g. org/team plans) whose
                                                  // real Stripe billing day doesn't match subscriptionCreatedAt.
                                                  // nil = use the subscription-derived anchor.
    public var lastCalibratedAt: Date?           // when the 5h budget was last fitted to Claude's %
    public var weeklyCalibratedAt: Date?         // …and the weekly one, which expires on a different
                                                  // clock. One shared stamp meant every 5h reset —
                                                  // several a day — also dropped a perfectly good
                                                  // weekly fit back to the local estimate (observed:
                                                  // 22M → 57M). Strictly independent: a session-only
                                                  // fit must not make the weekly budget look synced.
                                                  // `loadConfig` migrates old single-stamp prefs.
    public var blockFitPercent: Double?          // the server % each stored budget was back-solved
    public var weeklyFitPercent: Double?         // from. Error scales as 1/percent — ±0.5% rounding
                                                  // is ±0.5% of the budget at 96% but ±7% at 7% —
                                                  // so a fit records its own precision and defends
                                                  // itself against noisier later samples.
    public private(set) var blockFitUnits: Set<BudgetUnit> = Set(BudgetUnit.allCases)   // the units whose
    public private(set) var weeklyFitUnits: Set<BudgetUnit> = Set(BudgetUnit.allCases)  // fields each
                                                  // gauge's stamp vouches for. The Calibrate sheet
                                                  // fits only the unit on screen and a statusline fit
                                                  // skips a unit with nothing to divide, so a stamp
                                                  // alone let a $ budget typed by hand read
                                                  // "calibrated" after a Tokens calibrate. Meaningful
                                                  // only while that gauge's stamp is set; every fit
                                                  // writer and `loadConfig` set it, and the default
                                                  // is what a bare stamp meant before it existed.
    public private(set) var calibrationWasAutomatic = false   // …and whether that fit came from the
                                                  // statusline cache rather than the Calibrate sheet,
                                                  // so the UI can say which without lying. One flag
                                                  // for both gauges: it can mislabel one side after a
                                                  // hand calibration followed by an auto re-fit of the
                                                  // other, which is rare and cosmetic.
    public var useStatuslineData = true          // drive gauges from the statusline's local usage cache when present
    public var statuslineCachePath = StatuslineUsageReader.defaultPath   // injectable for tests
    /// The statusline's Codex quota cache. Injectable for the same reason as the two paths around
    /// it: it defaults to the REAL file, so a test that asserts on it without overriding the path
    /// passes or fails by how recently the developer ran Codex.
    ///
    /// Deliberately NOT gated on `useStatuslineData`. That toggle reads "Use Claude's live usage",
    /// and silently switching off a Codex row with it would be a surprise; the row already hides
    /// itself whenever the file is missing, which is the case the toggle would be standing in for.
    public var codexUsageCachePath = CodexUsageReader.defaultPath
    /// Codex's own session folder, read directly so the Codex row survives a restart (which empties
    /// `/tmp`, and with it the cache above, until a terminal statusline happens to run). Preferred
    /// over the cache whenever it yields a reading; nil switches it off. Defaults to the REAL
    /// `~/.codex/sessions` — same test hazard as the paths around it, see `TestSupport.store`.
    public var codexSessionsRoot: String? = CodexRolloutReader.defaultRoot {
        didSet { codexRollouts = codexSessionsRoot.map { CodexRolloutReader(root: $0) } }
    }
    /// Holds the per-rollout token cache between recomputes; rebuilt only when the root changes.
    @ObservationIgnored private lazy var codexRollouts: CodexRolloutReader? =
        codexSessionsRoot.map { CodexRolloutReader(root: $0) }
    /// Claude Code's own `/stats` cache. Injectable, and — exactly like `statuslineCachePath` — it
    /// defaults to the REAL file, so any test touching these figures must go through
    /// `TestSupport.store(defaults:)` or it reads the developer's own usage and passes by machine.
    public var statsCachePath = StatsCacheReader.defaultPath
    public private(set) var statsCache: StatsCache?
    /// Where `/stats` reads transcripts from, for `StatsReplica`. Defaults to the REAL
    /// `~/.claude/projects` — nil switches the live fold-in off, and `TestSupport.store` does, or a
    /// test that writes a cache would scan the developer's own history.
    public var statsTranscriptRoot: String? = StatsReplica.defaultRoot {
        didSet {
            statsScanner = statsTranscriptRoot.map { StatsReplicaScanner(root: $0) }
            statsDelta = nil
        }
    }
    /// `/stats`' figures as Claude Code would print them now: the cache plus everything since.
    public private(set) var stats: StatsSnapshot?
    /// Owns the per-file cache, so a refresh reads only what was appended.
    @ObservationIgnored private lazy var statsScanner: StatsReplicaScanner? =
        statsTranscriptRoot.map { StatsReplicaScanner(root: $0) }
    @ObservationIgnored private var statsDelta: StatsDelta?
    @ObservationIgnored private var statsDeltaInFlight = false
    @ObservationIgnored private var statsDeltaFollowUp = false
    @ObservationIgnored private var statsDeltaTrailing = false
    @ObservationIgnored private var statsDeltaStartedAt = Date.distantPast
    /// A live session's transcript is often past `StatsReplica.tailLimit`, and those are re-read in
    /// full (their last 100 MiB) on every change — so this is the CPU dial, not a freshness one.
    public static let statsRefreshInterval: TimeInterval = 60
    public var extraUsageEnabled: Bool { account.extraUsageEnabled }

    /// Anchor for the fixed weekly-limit grid: the configured reset weekday + time of day,
    /// so the window resets on e.g. Monday 3:00 PM local (the default).
    public var weeklyAnchor: Date {
        WeeklyWindowEngine.anchor(weekday: weeklyResetWeekday, hour: weeklyResetHour,
                                  minute: weeklyResetMinute, calendar: calendar)
    }

    /// The calendar every day, week and cycle boundary in `recompute()` is cut on. Injectable only so
    /// a test can pin it: the live snapshot's golden fixture holds reset epochs, and with
    /// `Calendar.current` those move with the time zone of whichever machine runs the suite.
    @ObservationIgnored var calendar = Calendar.autoupdatingCurrent

    public var lastUpdated: Date?
    public var isLoading = false

    /// Fired after every recompute, in order. A list because two observers need it at once — the
    /// live.json writer and the verification heartbeat — and a single slot let whichever was
    /// installed second silently replace the first.
    @ObservationIgnored public var onRecompute: [() -> Void] = []
    /// Fired on every 30s timer tick, whether or not it recomputed. The live.json writer's liveness
    /// rewrite hangs off this: an idle store skips its recomputes, so `onRecompute` alone would
    /// leave the file looking dead after ten quiet minutes.
    @ObservationIgnored public var onTick: [() -> Void] = []

    /// Fired after config is saved (e.g. so the panel can resize to a new widget scale).
    public var onConfigChange: (() -> Void)?

    /// Injectable **only** so `refresh()` itself can be tested. Every `MetricsStore` test used
    /// `ingestForTesting`, which assigns `lastEntries` directly and never touches the scanner — so
    /// inverting the `deduplicated:` argument in `refresh()` would have tripled every figure in the
    /// app with the whole suite still green. See `ScannerWiringTests`.
    private let scanner: UsageScanner
    private var watcher: FileWatcher?
    /// The last live Codex answer and when it landed. A stale one is ignored (`codexLiveMaxAge`), so
    /// a Codex that stops answering falls back to the rollouts rather than freezing on its last figure.
    @ObservationIgnored private var codexLiveReading: (limits: [CodexLimit], at: Date)?
    @ObservationIgnored private var codexLiveTask: Task<Void, Never>?
    @ObservationIgnored private var codexLiveLastAttempt = Date.distantPast
    @ObservationIgnored public var codexLiveFetch: @Sendable () -> [CodexLimit] = {
        CodexAppServerReader.fetch()
    }
    static let codexLiveInterval: TimeInterval = 60
    static let codexLiveMaxAge: TimeInterval = 600
    private var tick: Timer?                       // time-based recompute (rolls windows while idle)
    /// `@ObservationIgnored` so a scan delta can be merged in **in place**: an observed property is
    /// mutated through accessors that leave the buffer non-uniquely referenced, and the append would
    /// silently take a full copy of ~130k entries per scan. No view reads it — every figure it feeds
    /// is published by `recompute()`.
    @ObservationIgnored private var lastEntries: [UsageEntry] = []
    /// False when `lastEntries` came from `ingestForTesting` rather than the scanner, so a delta
    /// (which is relative to the scanner's last result) is never applied on top of foreign data.
    @ObservationIgnored private var entriesFromScanner = false
    /// Bumped whenever `lastEntries` changes; `tick()` compares it to skip idle recomputes.
    public private(set) var entriesGeneration = 0
    @ObservationIgnored private var generationAtLastRecompute = -1
    // Refresh scheduling — see `requestRefresh`.
    @ObservationIgnored private var refreshChain: Task<Void, Never>?
    @ObservationIgnored private var pendingChanges: FileChanges?
    @ObservationIgnored private var drainScheduled = false
    @ObservationIgnored private var lastScanStartedAt = Date.distantPast
    @ObservationIgnored private var lastFullWalkAt = Date.distantPast
    /// Scans that actually ran (for tests: proves a burst of events coalesced).
    @ObservationIgnored public private(set) var scansPerformed = 0
    // Idle-tick skipping — see `tick()`.
    @ObservationIgnored private var nextRecomputeDeadline = Date.distantPast
    @ObservationIgnored private var sideFileStamp: [Date?] = []
    /// The saved price table, while the merge at load changed it and the US$ fits made at its rates
    /// have not been repriced yet — see `repriceFitsIfNeeded`.
    @ObservationIgnored private var tableBeforeMerge: PricingTable?
    /// Which counting mode `lastEntries` was produced with, so a change can trigger a re-merge.
    private var lastScanCountedRepeats = false
    /// Only true once entries came from disk. Guards the auto re-merge below so a store fed by
    /// `ingestForTesting` never kicks off a real scan of `~/.claude` behind a unit test.
    private var hasScannedFromDisk = false
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard,
                scannerRoot: URL = UsageScanner.defaultRoot) {
        self.defaults = defaults
        self.scanner = UsageScanner(root: scannerRoot)
        account = AccountInfo.detect()
        monthlyPrice = account.plan.monthlyPrice    // default; overridden by saved value below
        loadConfig()
        if autoBudgetFromPlan {
            tokenBudget = plan.tokenBudget   // mirror plan so manual fields start sensibly
            costBudget = plan.costBudget
            weeklyTokenBudget = plan.weeklyTokenBudget
            weeklyCostBudget = plan.weeklyCostBudget
        }
    }

    /// Verification hook: drop the calibration anchor in memory only, so the local-history
    /// budget estimate becomes visible behind it. Never persisted.
    public func clearCalibrationForTesting() {
        lastCalibratedAt = nil
        weeklyCalibratedAt = nil        // both, or the weekly gauge keeps showing its fit and the
        blockFitPercent = nil           // "no live data" view is only half true
        weeklyFitPercent = nil
        calibrationWasAutomatic = false
    }

    /// Test hook: aggregate a fixed set of entries with the current config.
    public func ingestForTesting(_ entries: [UsageEntry]) {
        lastEntries = entries
        entriesFromScanner = false
        entriesGeneration += 1
        recompute()
    }

    // MARK: - Loading

    /// Initial refresh + live file watching for incremental updates.
    public func start() {
        requestRefresh(.everything)

        let w = FileWatcher(paths: Self.watchedRoots.map(\.path)) { [weak self] changes in
            Task { @MainActor in self?.requestRefresh(changes) }
        }
        w.start()
        watcher = w

        // The 5h session (and the day/week/cycle windows) reset on the clock, not on a file
        // write. Without this, an elapsed window keeps showing its old usage until the next
        // token is logged. `tick()` decides whether anything is actually due.
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        t.tolerance = 5
        tick = t
    }

    /// The trees whose FSEvents start a scan. Any file written beneath one is a scan trigger, so
    /// ClaudePet's own output (`LiveSnapshotWriter.standardURL`) must stay outside them or each write
    /// would schedule the next — `LiveSnapshotWriterTests` holds it there.
    public static var watchedRoots: [URL] { [UsageScanner.defaultRoot] }

    public func stop() {
        watcher?.stop()
        watcher = nil
        tick?.invalidate()
        tick = nil
    }

    /// Spacing between scans while Claude Code is writing. FSEvents fires on every transcript
    /// write — several a second across parallel sessions and subagents — and each used to start
    /// its own overlapping scan + full recompute, which is how an idle-looking widget held a core
    /// at 100% for days. Two seconds late is invisible on a usage meter.
    public static let minRefreshSpacing: TimeInterval = 2
    /// How often to walk the whole tree regardless of events: the watchdog for a stalled or
    /// dropped FSEvents stream, which would otherwise freeze every figure with no error anywhere.
    public static let fullWalkInterval: TimeInterval = 300

    /// Coalesce file events into at most one queued scan behind the one in flight.
    public func requestRefresh(_ changes: FileChanges) {
        pendingChanges = pendingChanges?.merged(with: changes) ?? changes
        guard !drainScheduled else { return }
        drainScheduled = true
        Task { @MainActor in
            let wait = lastScanStartedAt.addingTimeInterval(Self.minRefreshSpacing).timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            await refreshChain?.value          // events arriving meanwhile fold into this one
            drainScheduled = false
            guard let c = pendingChanges else { return }
            pendingChanges = nil
            await refresh(changes: c)
        }
    }

    /// A full scan, awaited. Serialized with every other scan.
    public func refresh() async {
        await refresh(changes: .everything)
    }

    /// Scans run strictly one at a time, in order. They used to overlap, and because each assigned
    /// its result when it finished, a slower older scan could overwrite a newer one; with deltas,
    /// order is also a correctness requirement — each delta is relative to the result before it.
    func refresh(changes: FileChanges) async {
        let previous = refreshChain
        let task = Task { @MainActor in
            await previous?.value
            await self.performRefresh(changes)
        }
        refreshChain = task
        await task.value
    }

    private func performRefresh(_ changes: FileChanges) async {
        isLoading = true
        defer { isLoading = false }
        let started = Date()
        lastScanStartedAt = started
        if changes == .everything { lastFullWalkAt = started }
        scansPerformed += 1
        let countRepeats = countRepeatedLogLines
        let delta = await scanner.scanChanges(deduplicated: !countRepeats, changes: changes)
        lastScanCountedRepeats = countRepeats
        hasScannedFromDisk = true
        var released = false
        switch delta {
        case .unchanged where entriesFromScanner:
            return                             // nothing new: no recompute, no allocation
        case .appended(let batch) where entriesFromScanner:
            UsageScanner.mergeAppended(batch, into: &lastEntries)
        case .full(let all):
            lastEntries = all
            released = true
        case .unchanged, .appended:
            // `lastEntries` isn't the scanner's last result (a test ingested its own), so a delta
            // has nothing valid to apply to. Re-merge from the parse cache; nothing is re-read.
            lastEntries = await scanner.scan(deduplicated: !countRepeats)
            released = true
        }
        entriesFromScanner = true
        entriesGeneration += 1
        recompute()
        if released { Self.returnFreedMemoryToTheOS() }
    }

    /// The 30s timer. Re-aggregating the whole history is the expensive part of the app, and on
    /// an idle tick it almost always reproduced the figures already on screen — so it runs only
    /// when something it reads could have changed: new entries, a clock boundary passing
    /// (`nextRecomputeDeadline`), or one of the small side files being rewritten.
    public func tick(now: Date = Date()) {
        if hasScannedFromDisk, now.timeIntervalSince(lastFullWalkAt) >= Self.fullWalkInterval {
            requestRefresh(.everything)        // recomputes itself when it lands
        }
        refreshCodexLive(now: now)
        if recomputeIsDue(now: now) { recompute(now: now) }
        onTick.forEach { $0() }
    }

    func recomputeIsDue(now: Date) -> Bool {
        entriesGeneration != generationAtLastRecompute
            || now >= nextRecomputeDeadline
            || sideFileStamps() != sideFileStamp
    }

    /// Modification dates of the files `recompute()` re-reads every pass. The newest Codex rollout
    /// is one of them now that Codex is read directly: without it a Codex-only session (no Claude
    /// transcript moving) would leave the row up to an hour behind.
    private func sideFileStamps() -> [Date?] {
        sideFilePaths.map {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        } + [codexRollouts?.latestModification()]
    }

    private var sideFilePaths: [String] { [statuslineCachePath, codexUsageCachePath, statsCachePath] }

    /// Every path a write to which makes the next tick recompute: the side files above, plus the
    /// Codex tree whose newest rollout is stamped. Same rule as `watchedRoots` — ClaudePet's own
    /// output must not be among them.
    var sideFileTriggerPaths: [String] {
        sideFilePaths + [codexSessionsRoot].compactMap { $0 }
    }

    /// The earliest instant at which a figure could change with no new data: a day/hour rolling
    /// over, the 5h session ending or expiring, a week or cycle resetting, a server window
    /// resetting, or the statusline reading going stale. Capped at the next hour, so anything not
    /// listed here is at most an hour late rather than wrong forever.
    private func computeNextDeadline(now: Date) -> Date {
        var candidates: [Date?] = [
            calendar.dateInterval(of: .hour, for: now)?.end,
            activeBlock?.endsAt,
            lastEntries.last.map { $0.timestamp.addingTimeInterval(FiveHourBlockEngine.blockDuration) },
            weekReset, cycleReset,
            serverUsage?.fiveHour?.resetsAt, serverUsage?.sevenDay?.resetsAt,
            serverUsage.map { $0.asOf.addingTimeInterval(Self.serverDataMaxAge) },
        ]
        candidates += codexUsage.map { Optional($0.resetsAt) }
        // `/stats`' day — and with it the current streak — turns over at UTC midnight.
        candidates.append(Date(timeIntervalSince1970: Double(StatsDay.index(of: now) + 1) * 86_400))
        return candidates.compactMap { $0 }.filter { $0 > now }.min()
            ?? now.addingTimeInterval(3600)
    }

    /// Hand the allocator's freed pages back to the OS after a scan.
    ///
    /// **A scan's peak is not its steady state, and malloc keeps the difference.** Parsing 1.9 GB of
    /// transcripts into ~125k entries drove `Physical footprint (peak)` to 1.2 GB; afterwards
    /// `vmmap` showed **998 MB of MALLOC_SMALL regions marked "(empty)"** — arenas grown for the
    /// scan, freed, and retained against a next allocation that, for a pet widget idling between
    /// 30-second recomputes, does not come for hours.
    ///
    /// Most of those pages are clean, so the honest figure is `Physical footprint` rather than `ps`
    /// RSS (368 MB vs 1.31 GB at the same instant) — but the dirty remainder is real and the pages
    /// still count against the process. `malloc_zone_pressure_relief(nil, 0)` asks every zone to
    /// madvise them back. It is the same call the OS makes under memory pressure; doing it eagerly
    /// after the one operation that spikes is what keeps a background app's footprint near its live
    /// set instead of near its high-water mark.
    ///
    /// Called only after a *scan*, never after `recompute()` — that runs on a 30s timer and touches
    /// no disk, so there is nothing to release and the walk would be pure overhead.
    private static func returnFreedMemoryToTheOS() {
        malloc_zone_pressure_relief(nil, 0)
    }

    /// Synchronous one-shot load (used by snapshot rendering).
    public func loadFromDisk() {
        lastScanCountedRepeats = countRepeatedLogLines
        hasScannedFromDisk = true
        lastEntries = UsageScanner.scanOnce(deduplicated: !countRepeatedLogLines)
        entriesFromScanner = false              // not the actor's result; never delta onto it
        entriesGeneration += 1
        statsDeltaInFlight = true               // folded in synchronously below, not on the actor
        recompute()
        if let root = statsTranscriptRoot, let cache = statsCache {
            statsDelta = StatsReplica(root: root).delta(fromDay: cache.nextDay)
            rebuildStats(now: Date())
        }
        statsDeltaInFlight = false
        statsDeltaStartedAt = Date()
    }

    /// Re-aggregate the last-scanned entries with the current config (pricing,
    /// include-subagents). Cheap — no disk re-scan. Call after a settings change.
    public func recompute(now: Date = Date()) {
        let entries = includeSubagents ? lastEntries : lastEntries.filter { !$0.isSidechain }
        let cycleBounds: (start: Date, end: Date)
        if let day = billingCycleDayOverride {
            cycleBounds = AccountInfo.dayOverrideCycleBounds(day: day, now: now, calendar: calendar)
        } else {
            cycleBounds = (account.billingCycleStart(now: now, calendar: calendar),
                           account.billingCycleEnd(now: now, calendar: calendar))
        }
        let weekWin = WeeklyWindowEngine.window(anchor: weeklyAnchor, now: now)
        let agg = Aggregator.compute(entries: entries, pricing: pricing, now: now, calendar: calendar,
                                     cycleWindow: cycleBounds, weekWindow: weekWin)
        today = agg.today
        week = agg.week                              // now the fixed weekly-reset window total
        weekReset = weekWin.end
        allTime = agg.allTime
        cycle = agg.cycle
        cycleStart = cycleBounds.start
        cycleReset = cycleBounds.end
        todayByModel = agg.todayByModel
        weekDaily = agg.weekDaily
        calendarWeek = agg.calendarWeek
        calendarWeekDaily = agg.calendarWeekDaily
        todayHourly = agg.todayHourly
        cycleDaily = agg.cycleDaily
        cycleByProject = agg.cycleByProject
        allTimeByProject = agg.allTimeByProject
        allTimeDaily = agg.allTimeDaily
        unknownModels = agg.unknownModels
        activeBlock = FiveHourBlockEngine.activeSession(from: entries, pricing: pricing, now: now,
                                                        resetOffset: sessionResetOffset)
        let pb = FiveHourBlockEngine.peakCompleted(from: entries, pricing: pricing, now: now,
                                                   resetOffset: sessionResetOffset)
        peakBlockWork = pb.work; peakBlockWeighted = pb.weighted; peakBlockCost = pb.cost
        let pw = WeeklyWindowEngine.peakCompleted(from: entries, pricing: pricing,
                                                  anchor: weeklyAnchor, now: now)
        peakWeekWork = pw.work; peakWeekWeighted = pw.weighted; peakWeekCost = pw.cost
        // Real server-side 5h/7d numbers, read from the statusline's local cache (no token,
        // no network — ClaudePet only reads the file the user's statusline already wrote).
        serverUsage = useStatuslineData ? StatuslineUsageReader.read(path: statuslineCachePath) : nil
        // Rollouts first: they're the source the cache is computed from, they're current to the
        // write rather than to the statusline's 60s cache, and they survive a restart. The cache
        // stays as the fallback (and is what `CLAUDEPET_CODEX` fakes). Incremental — an unchanged
        // rollout isn't re-read, a growing one only from where it left off.
        //
        // A window that has already reset is shown as reset, at 0%: its percentage describes a
        // window that is over — a 5h row read 4% for one that had ended 68 hours earlier. Not
        // dropped either: that hid the session row entirely, which read as a missing feature.
        // Marked here rather than tested at render time so the array itself changes at the reset —
        // a view comparing `Date()` would not re-render until something else moved. Each `resetsAt`
        // is in `computeNextDeadline`, so the flip lands on time.
        var codex = codexRollouts?.read() ?? []
        if codexLiveEnabled, let live = codexLiveReading,
           now.timeIntervalSince(live.at) < Self.codexLiveMaxAge {
            codex = CodexAppServerReader.merge(live: live.limits, rollouts: codex)
        }
        codexUsage = (codex.isEmpty ? CodexUsageReader.read(path: codexUsageCachePath) : codex)
            .map { $0.isUsable(now: now) ? $0 : $0.asReset() }
        // Cheap (22 KB) and it only changes when Claude Code recomputes, so a plain re-read per
        // recompute is fine — no need for the mtime/size cache `UsageScanner` needs for 100 MB files.
        statsCache = StatsCacheReader.read(path: statsCachePath)
        rebuildStats(now: now)
        requestStatsDelta(now: now)
        // Must run before the mood/weather edges below, which read the gauge fractions this moves.
        repriceFitsIfNeeded(entries: entries)   // first: a fresh reading then replaces the result
        applyServerCalibration(now: now, entries: entries)
        lastUpdated = now
        generationAtLastRecompute = entriesGeneration
        nextRecomputeDeadline = computeNextDeadline(now: now)
        sideFileStamp = sideFileStamps()
        detectWeatherEdges()
        onRecompute.forEach { $0() }
    }

    /// The next instant `recompute()` must run at even with no new data — the live snapshot's
    /// `validUntil`.
    public var nextRecomputeAt: Date { nextRecomputeDeadline }

    // MARK: - Config persistence

    private enum Key {
        static let budgetUnit = "budgetUnit"
        static let tokenBudget = "tokenBudget"
        static let costBudget = "costBudget"
        static let includeSubagents = "includeSubagents"
        static let countRepeatedLogLines = "countRepeatedLogLines"
        static let weightTokensByModel = "weightTokensByModel"
        static let pricing = "pricingTable"
        static let widgetScale = "widgetScale"
        static let widgetLayout = "widgetLayout"
        static let autoBudgetFromPlan = "autoBudgetFromPlan"
        static let autoPeakBudget = "autoPeakBudget"
        static let peakHeadroom = "peakHeadroom"
        static let keepOnTop = "keepOnTop"
        static let weeklyTokenBudget = "weeklyTokenBudget"
        static let weeklyCostBudget = "weeklyCostBudget"
        static let monthlyPrice = "monthlyPrice"
        static let creditSpent = "extraUsagePaid"   // legacy key reused
        static let creditLimit = "creditLimit"
        static let creditBalance = "creditBalance"
        static let showOnAllSpaces = "showOnAllSpaces"
        static let sessionResetOffset = "sessionResetOffset"
        static let weeklyResetWeekday = "weeklyResetWeekday"
        static let codexLiveEnabled = "codexLiveEnabled"
        static let weeklyResetHour = "weeklyResetHour"
        static let weeklyResetMinute = "weeklyResetMinute"
        static let billingCycleDayOverride = "billingCycleDayOverride"
        static let lastCalibratedAt = "lastCalibratedAt"
        static let weeklyCalibratedAt = "weeklyCalibratedAt"
        static let blockFitPercent = "blockFitPercent"
        static let weeklyFitPercent = "weeklyFitPercent"
        static let blockFitUnits = "blockFitUnits"
        static let weeklyFitUnits = "weeklyFitUnits"
        static let calibrationWasAutomatic = "calibrationWasAutomatic"
        static let useStatuslineData = "useStatuslineData"
        static let weatherEffectsEnabled = "weatherEffectsEnabled"
        static let tokenBasis = "tokenBasis"
    }

    public func loadConfig() {
        if let raw = defaults.string(forKey: Key.budgetUnit), let u = BudgetUnit(rawValue: raw) {
            budgetUnit = u
        }
        if defaults.object(forKey: Key.tokenBudget) != nil {
            tokenBudget = defaults.integer(forKey: Key.tokenBudget)
        }
        if defaults.object(forKey: Key.costBudget) != nil {
            costBudget = defaults.double(forKey: Key.costBudget)
        }
        if defaults.object(forKey: Key.includeSubagents) != nil {
            includeSubagents = defaults.bool(forKey: Key.includeSubagents)
        }
        if defaults.object(forKey: Key.countRepeatedLogLines) != nil {
            countRepeatedLogLines = defaults.bool(forKey: Key.countRepeatedLogLines)
        }
        if defaults.object(forKey: Key.weightTokensByModel) != nil {
            weightTokensByModel = defaults.bool(forKey: Key.weightTokensByModel)
        }
        if let data = defaults.data(forKey: Key.pricing),
           let table = try? JSONDecoder().decode(PricingTable.self, from: data) {
            // Fill in families added since this table was saved (e.g. Fable) so new models
            // are priced/weighted instead of silently counting as free/unweighted.
            pricing = table.mergingMissingDefaults()
            tableBeforeMerge = table == pricing ? nil : table
        }
        if defaults.object(forKey: Key.widgetScale) != nil {
            widgetScale = defaults.double(forKey: Key.widgetScale)
        }
        if let raw = defaults.string(forKey: Key.widgetLayout), let l = WidgetLayout(rawValue: raw) {
            widgetLayout = l
        }
        if defaults.object(forKey: Key.autoBudgetFromPlan) != nil {
            autoBudgetFromPlan = defaults.bool(forKey: Key.autoBudgetFromPlan)
        }
        if defaults.object(forKey: Key.autoPeakBudget) != nil {
            autoPeakBudget = defaults.bool(forKey: Key.autoPeakBudget)
        }
        if defaults.object(forKey: Key.peakHeadroom) != nil {
            peakHeadroom = defaults.double(forKey: Key.peakHeadroom)
        }
        if defaults.object(forKey: Key.keepOnTop) != nil {
            keepOnTop = defaults.bool(forKey: Key.keepOnTop)
        }
        if defaults.object(forKey: Key.weeklyTokenBudget) != nil {
            weeklyTokenBudget = defaults.integer(forKey: Key.weeklyTokenBudget)
        }
        if defaults.object(forKey: Key.weeklyCostBudget) != nil {
            weeklyCostBudget = defaults.double(forKey: Key.weeklyCostBudget)
        }
        if defaults.object(forKey: Key.monthlyPrice) != nil {
            monthlyPrice = defaults.double(forKey: Key.monthlyPrice)
        }
        if defaults.object(forKey: Key.creditSpent) != nil { creditSpent = defaults.double(forKey: Key.creditSpent) }
        if defaults.object(forKey: Key.creditLimit) != nil { creditLimit = defaults.double(forKey: Key.creditLimit) }
        if defaults.object(forKey: Key.creditBalance) != nil { creditBalance = defaults.double(forKey: Key.creditBalance) }
        if defaults.object(forKey: Key.showOnAllSpaces) != nil { showOnAllSpaces = defaults.bool(forKey: Key.showOnAllSpaces) }
        if defaults.object(forKey: Key.sessionResetOffset) != nil { sessionResetOffset = defaults.double(forKey: Key.sessionResetOffset) }
        if defaults.object(forKey: Key.codexLiveEnabled) != nil { codexLiveEnabled = defaults.bool(forKey: Key.codexLiveEnabled) }
        if defaults.object(forKey: Key.weeklyResetWeekday) != nil { weeklyResetWeekday = defaults.integer(forKey: Key.weeklyResetWeekday) }
        if defaults.object(forKey: Key.weeklyResetHour) != nil { weeklyResetHour = defaults.integer(forKey: Key.weeklyResetHour) }
        if defaults.object(forKey: Key.weeklyResetMinute) != nil { weeklyResetMinute = defaults.integer(forKey: Key.weeklyResetMinute) }
        if defaults.object(forKey: Key.billingCycleDayOverride) != nil {
            billingCycleDayOverride = defaults.integer(forKey: Key.billingCycleDayOverride)
        }
        if defaults.object(forKey: Key.lastCalibratedAt) != nil {
            // Earlier builds wrote `0` for a missing 5h stamp. Read it as absent, not as a 1970 fit:
            // that fit was expired either way, so no figure moves, but Settings said "20786d ago".
            let t = defaults.double(forKey: Key.lastCalibratedAt)
            if t > 0 { lastCalibratedAt = Date(timeIntervalSince1970: t) }
        }
        if defaults.object(forKey: Key.weeklyCalibratedAt) != nil {
            weeklyCalibratedAt = Date(timeIntervalSince1970: defaults.double(forKey: Key.weeklyCalibratedAt))
        } else if defaults.object(forKey: Key.calibrationWasAutomatic) == nil {
            // Migration: prefs written before the stamps were split carry one date covering both
            // gauges. Copy it across rather than treating the weekly side as never calibrated.
            // Only for those prefs — the split build always writes `calibrationWasAutomatic` (both
            // arrived in v0.5.0). Since then a missing weekly stamp is deliberate (a hand-typed weekly
            // budget, or a session-only fit), and copying the 5h stamp over it would relabel a typed
            // budget as fitted on the next launch.
            weeklyCalibratedAt = lastCalibratedAt
        }
        // Absent for budgets fitted before fit percentages were recorded — left nil, which reads as
        // "unknown precision", so the next usable sample may replace it.
        if defaults.object(forKey: Key.blockFitPercent) != nil {
            blockFitPercent = defaults.double(forKey: Key.blockFitPercent)
        }
        if defaults.object(forKey: Key.weeklyFitPercent) != nil {
            weeklyFitPercent = defaults.double(forKey: Key.weeklyFitPercent)
        }
        if defaults.object(forKey: Key.calibrationWasAutomatic) != nil {
            calibrationWasAutomatic = defaults.bool(forKey: Key.calibrationWasAutomatic)
        }
        if let u = loadFitUnits(Key.blockFitUnits, stamped: lastCalibratedAt != nil) { blockFitUnits = u }
        if let u = loadFitUnits(Key.weeklyFitUnits, stamped: weeklyCalibratedAt != nil) { weeklyFitUnits = u }
        if defaults.object(forKey: Key.useStatuslineData) != nil {
            useStatuslineData = defaults.bool(forKey: Key.useStatuslineData)
        }
        if defaults.object(forKey: Key.weatherEffectsEnabled) != nil {
            weatherEffectsEnabled = defaults.bool(forKey: Key.weatherEffectsEnabled)
        }
        if let raw = defaults.string(forKey: Key.tokenBasis), let b = TokenBasis(rawValue: raw) {
            tokenBasis = b
        }
    }

    /// Persist config and re-aggregate so changes show immediately.
    public func saveConfigAndRecompute() {
        defaults.set(budgetUnit.rawValue, forKey: Key.budgetUnit)
        defaults.set(tokenBudget, forKey: Key.tokenBudget)
        defaults.set(costBudget, forKey: Key.costBudget)
        defaults.set(includeSubagents, forKey: Key.includeSubagents)
        defaults.set(countRepeatedLogLines, forKey: Key.countRepeatedLogLines)
        defaults.set(weightTokensByModel, forKey: Key.weightTokensByModel)
        // Until the fits are repriced the old table stays on disk, or quitting before the first scan
        // would leave new prices beside old budgets for good. A table edited since is the user's.
        let unmerged = tableBeforeMerge.flatMap { $0.mergingMissingDefaults() == pricing ? $0 : nil }
        if let data = try? JSONEncoder().encode(unmerged ?? pricing) {
            defaults.set(data, forKey: Key.pricing)
        }
        defaults.set(widgetScale, forKey: Key.widgetScale)
        defaults.set(widgetLayout.rawValue, forKey: Key.widgetLayout)
        defaults.set(autoBudgetFromPlan, forKey: Key.autoBudgetFromPlan)
        defaults.set(autoPeakBudget, forKey: Key.autoPeakBudget)
        defaults.set(peakHeadroom, forKey: Key.peakHeadroom)
        defaults.set(keepOnTop, forKey: Key.keepOnTop)
        defaults.set(weeklyTokenBudget, forKey: Key.weeklyTokenBudget)
        defaults.set(weeklyCostBudget, forKey: Key.weeklyCostBudget)
        defaults.set(monthlyPrice, forKey: Key.monthlyPrice)
        defaults.set(creditSpent, forKey: Key.creditSpent)
        defaults.set(creditLimit, forKey: Key.creditLimit)
        defaults.set(creditBalance, forKey: Key.creditBalance)
        defaults.set(showOnAllSpaces, forKey: Key.showOnAllSpaces)
        defaults.set(sessionResetOffset, forKey: Key.sessionResetOffset)
        defaults.set(codexLiveEnabled, forKey: Key.codexLiveEnabled)
        defaults.set(weeklyResetWeekday, forKey: Key.weeklyResetWeekday)
        defaults.set(weeklyResetHour, forKey: Key.weeklyResetHour)
        defaults.set(weeklyResetMinute, forKey: Key.weeklyResetMinute)
        if let d = billingCycleDayOverride {
            defaults.set(d, forKey: Key.billingCycleDayOverride)
        } else {
            defaults.removeObject(forKey: Key.billingCycleDayOverride)
        }
        persistFits()
        defaults.set(useStatuslineData, forKey: Key.useStatuslineData)
        defaults.set(weatherEffectsEnabled, forKey: Key.weatherEffectsEnabled)
        defaults.set(tokenBasis.rawValue, forKey: Key.tokenBasis)
        recompute()
        // Dedup happens during the scan, not in `recompute`, so this one setting needs a re-scan to
        // take effect — and a full re-read, since the dedup-mode cache keeps no in-file repeats.
        if hasScannedFromDisk, lastScanCountedRepeats != countRepeatedLogLines {
            requestRefresh(.everything)
        }
        onConfigChange?()
    }

    // MARK: - 5h gauge helpers (unit-aware)

    public func blockValue(unit: BudgetUnit) -> Double {
        guard let b = activeBlock else { return 0 }
        // $ tracks notional cost; tokens track WORK tokens — cost-weighted by model
        // (Sonnet-equivalent) when enabled, else the flat human-scale sum.
        if unit == .usd { return b.costUSD }
        return weightTokensByModel ? b.weightedTokens : Double(b.workTokens)
    }

    /// Real tokens (or $) actually used this block — raw, NEVER cost-weighted (that's
    /// `blockValue`), on the user's work/total basis so this subtitle can't contradict the
    /// header, charts and footer sitting beside it.
    public func blockTokensUsed(unit: BudgetUnit) -> Double {
        guard let b = activeBlock else { return 0 }
        return unit == .usd ? b.costUSD : Double(blockTokens(b))
    }

    /// `now` only decides whether a fitted budget has aged out — injectable so tests don't depend
    /// on the wall clock (see `CalibrationTests`).
    public func blockBudget(unit: BudgetUnit, now: Date = Date()) -> Double {
        budget(.block, from: estimateSource(.block, unit: unit, now: now), unit: unit)
    }

    /// Which denominator a gauge divides by when Claude's own % isn't usable. The budget functions
    /// and `budgetBasisDescription` switch on this, so the source the live snapshot reports and the
    /// sentence Settings shows both name the denominator the gauge actually used.
    public func estimateSource(_ window: GaugeWindow, unit: BudgetUnit, now: Date = Date()) -> GaugeSource {
        // A fitted cap is the most accurate anchor, and it does NOT expire when the window
        // resets — what resets is the percentage, not Claude's limit, which is a property of
        // the plan. Tying it to the window meant the 5h budget was discarded 4–5× a day and
        // replaced by the local estimate, which measured ~3× high (6.2M against a real ~1.9M).
        let fitted = holdsUntouchedFit(window, unit: unit, now: now)
        if autoPeakBudget {
            if fitted { return .fitted }
            // An unexpired stamp whose fit didn't write this unit still divides by the stored field,
            // as it did before the units were recorded, so the gauge reads the same figure. Only
            // the name falls to `custom`: nothing vouches that the field is a fit.
            let stamped = window == .block ? !blockFitIsExpired(now: now) : !weeklyFitIsExpired(now: now)
            if stamped { return .custom }
            let peak = window == .block ? peakBlockBudget(unit: unit) : peakWeeklyBudget(unit: unit)
            // No completed history yet — fall back to the plan estimate.
            return peak > 0 ? .anchor : .plan
        }
        // Plan divides by the plan's figures whatever the stored fields hold, so a fit lying in
        // them is not what this gauge reads. Custom divides by those fields — the same denominator
        // either way, so only the name differs: the fit, while it is still the user's untouched one.
        if autoBudgetFromPlan { return .plan }
        return fitted ? .fitted : .custom
    }

    /// The one test for "this gauge's stored budget in `unit` is a fit nobody has typed over".
    /// `estimateSource` reads it, and through that the basis sentence, the stale-calibration copy
    /// and live.json's `source`; nothing else decides `fitted`. Fails closed: it needs an unexpired
    /// stamp for this gauge (`setBudgetByHand` drops it on a typed edit) *and* that stamp's fit to
    /// have written this unit's field. Anything it can't prove is not a fit.
    public func holdsUntouchedFit(_ window: GaugeWindow, unit: BudgetUnit, now: Date = Date()) -> Bool {
        let stamp = window == .block ? lastCalibratedAt : weeklyCalibratedAt
        let units = window == .block ? blockFitUnits : weeklyFitUnits
        return !expired(stamp, now: now) && units.contains(unit)
    }

    /// Where a gauge's fraction comes from: Claude's real % first, else `estimateSource`.
    public func gaugeSource(_ window: GaugeWindow, unit: BudgetUnit, now: Date = Date()) -> GaugeSource {
        serverLimit(window, now: now) != nil ? .server : estimateSource(window, unit: unit, now: now)
    }

    private func budget(_ window: GaugeWindow, from source: GaugeSource, unit: BudgetUnit) -> Double {
        let block = window == .block
        switch source {
        case .anchor:
            return block ? peakBlockBudget(unit: unit) : peakWeeklyBudget(unit: unit)
        case .plan:
            if block { return unit == .tokens ? Double(plan.tokenBudget) : plan.costBudget }
            return unit == .tokens ? Double(plan.weeklyTokenBudget) : plan.weeklyCostBudget
        // A fit and a custom budget live in the same stored fields — calibration writes there.
        // `.server` never reaches here: `estimateSource` doesn't return it.
        case .fitted, .custom, .server:
            if block { return unit == .tokens ? Double(tokenBudget) : costBudget }
            return unit == .tokens ? Double(weeklyTokenBudget) : weeklyCostBudget
        }
    }

    /// Clamped [0,1] fill for a gauge: Claude's real utilization when usable, else used ÷ budget.
    public func gaugeFraction(_ window: GaugeWindow, unit: BudgetUnit, now: Date = Date()) -> Double {
        if let s = serverLimit(window, now: now) { return s.fraction }
        let budget = budget(window, from: estimateSource(window, unit: unit, now: now), unit: unit)
        guard budget > 0 else { return 0 }
        let value = window == .block ? blockValue(unit: unit) : weeklyValue(unit: unit)
        return min(1, max(0, value / budget))
    }

    /// Auto budget = your heaviest completed 5h block + headroom, in the gauge's unit.
    private func peakBlockBudget(unit: BudgetUnit) -> Double {
        let base = unit == .usd ? peakBlockCost
            : (weightTokensByModel ? peakBlockWeighted : Double(peakBlockWork))
        return base * (1 + peakHeadroom)
    }

    /// Clamped [0,1] fill for the bar. Prefers Claude's real utilization (from the
    /// statusline cache) when available; otherwise the local budget estimate.
    public func blockFraction(unit: BudgetUnit) -> Double { gaugeFraction(.block, unit: unit) }

    public func blockBurnPerHour(unit: BudgetUnit, now: Date = Date()) -> Double {
        guard let b = activeBlock else { return 0 }
        let hours = max(now.timeIntervalSince(b.actualStart) / 3600, 1.0 / 60)
        return blockTokensUsed(unit: unit) / hours   // real tokens, sharing "used"'s basis
    }

    // MARK: - Weekly (7-day) gauge helpers

    public func weeklyValue(unit: BudgetUnit) -> Double {
        if unit == .usd { return week.costUSD }
        return weightTokensByModel ? week.weightedTokens : Double(week.workTokens)
    }

    /// Real tokens (or $) actually used this week — raw, NEVER cost-weighted, on the user's
    /// work/total basis (so it agrees with the "Week" figure in the footer directly below).
    public func weeklyTokensUsed(unit: BudgetUnit) -> Double {
        unit == .usd ? week.costUSD : Double(totalsTokens(week))
    }

    public func weeklyBudget(unit: BudgetUnit, now: Date = Date()) -> Double {
        budget(.weekly, from: estimateSource(.weekly, unit: unit, now: now), unit: unit)
    }

    /// Auto budget = your heaviest completed weekly window + headroom, in the gauge's unit.
    private func peakWeeklyBudget(unit: BudgetUnit) -> Double {
        let base = unit == .usd ? peakWeekCost
            : (weightTokensByModel ? peakWeekWeighted : Double(peakWeekWork))
        return base * (1 + peakHeadroom)
    }

    public func weeklyFraction(unit: BudgetUnit) -> Double { gaugeFraction(.weekly, unit: unit) }

    /// How much budget remains (clamped ≥ 0).
    public func blockRemaining(unit: BudgetUnit) -> Double {
        max(0, blockBudget(unit: unit) - blockValue(unit: unit))
    }
    public func weeklyRemaining(unit: BudgetUnit) -> Double {
        max(0, weeklyBudget(unit: unit) - weeklyValue(unit: unit))
    }

    // MARK: - Daily pace
    // Today's tokens vs your recent daily average. Claude has no daily limit, so this bar is
    // informational, not a budget: a usual day fills it (see `dailyPaceFraction`).
    //
    // **The two halves read different series, and each choice is load-bearing.** This used to say
    // "all values come from `weekDaily` so today and the average stay on one consistent basis" —
    // which sounded like an invariant and was really just where the data happened to be:
    //
    //   - today's own value  → `calendarWeekDaily`, because `weekDaily`'s reset-day bucket folds two
    //     calendar dates into one slot and reported last week's tail as today's usage.
    //   - the average        → `allTimeDaily`, because `weekDaily` is wiped by every weekly reset,
    //     leaving no prior days and blanking the bar to "building daily average…" several times a
    //     month.
    //
    // Neither series can substitute for the other here. What keeps them consistent is that both are
    // whole calendar days on the same clock — not that they come from one array.

    /// How many prior ACTIVE days the "/day avg" baselines average over.
    ///
    /// Active, not calendar: a day you didn't use Claude at all is not evidence about what a usual
    /// day looks like, so it doesn't consume a slot. A rolling window rather than all history so the
    /// baseline follows current habits — on real data all-time read 3.11M against this window's
    /// 3.53M, and the gap only widens as history accumulates.
    public static let dailyBaselineDays = 30

    private func dayValue(_ d: DayTotal, unit: BudgetUnit) -> Double {
        unit == .usd ? d.costUSD : Double(dayTokens(d))
    }

    /// The baseline sample: the most recent `dailyBaselineDays` prior days that were active *in the
    /// caller's own terms*, oldest first.
    ///
    /// **Today is excluded by DATE, never by `isCurrentDayBucket`.** That helper matches on
    /// *weekday*, which is correct for a 7-slot week array — 7 slots are 7 distinct weekdays — and
    /// silently wrong over a long series, where it drops every same-weekday day instead of one.
    /// Measured on a real 61-day corpus it discarded 4 extra days and moved the average +4.8%, and
    /// because the count of same-weekday days changes with the calendar the error wandered −6.6% to
    /// +3.5% depending only on which day you happened to look. It never errors and never looks wrong.
    ///
    /// **`> 0` filters before `.suffix`, not after**, so this is "the last N days that had usage",
    /// not "the last N days, some of which were empty". It also means the work and subagent
    /// baselines legitimately span different dates: on real data 07-01…08-01 against 06-28…07-31,
    /// because a day with no delegated turns must not use up a subagent slot.
    private func priorDayValues(_ pick: (DayTotal) -> Double,
                                now: Date, calendar: Calendar) -> [Double] {
        allTimeDaily
            .filter { !calendar.isDate($0.date, inSameDayAs: now) }
            .map(pick)
            .filter { $0 > 0 }
            .suffix(Self.dailyBaselineDays)
    }

    /// The mean of `priorDayValues`, 0 with no history. The daily and subagent averages are this
    /// over one unit; live.json takes it per field so both token bases ride in one file.
    func priorDayMean(_ pick: (DayTotal) -> Double, now: Date, calendar: Calendar) -> Double {
        let priors = priorDayValues(pick, now: now, calendar: calendar)
        guard !priors.isEmpty else { return 0 }
        return priors.reduce(0, +) / Double(priors.count)
    }

    /// Is this the `weekDaily` bucket holding `now` — i.e. the "today" bar?
    ///
    /// Matches on WEEKDAY, not on the date: the buckets are the seven weekday slots of the weekly
    /// window, so reset day's slot is dated to the window's opening date even once `now` has
    /// reached the window's closing date a week later. Seven slots are seven distinct weekdays, so
    /// this stays unambiguous. Order-independent too — callers build the array both oldest-first
    /// and newest-first, so it must not assume the current day is the last element.
    public func isCurrentDayBucket(_ d: DayTotal, now: Date = Date(),
                                   calendar: Calendar = .current) -> Bool {
        calendar.component(.weekday, from: d.date) == calendar.component(.weekday, from: now)
    }

    /// Today's tokens (or $) — falls back to the canonical `today` totals only if the series has no
    /// bucket covering `now`.
    ///
    /// **`calendarWeekDaily`, not `weekDaily`** — reading `weekDaily` here duplicated last week's
    /// tail into today's own figure. `weekDaily`'s reset-day bucket folds two different calendar
    /// dates together (the rate-limit window's closing fragment and its opening one); on the reset
    /// weekday itself, before the reset instant, that bucket is "today" per `isCurrentDayBucket`, so
    /// this returned last week's post-reset evening PLUS today's own usage as one inflated number —
    /// measured on a real Monday, 1.6M + 432k read as "2M today" against an actual 415k. A calendar
    /// day can only ever belong to one `calendarWeekDaily` bucket, so there's nothing left to fold.
    /// `dailyAverage` below is NOT changed the same way — it's a different question (the historical
    /// baseline, not today's own reading) and was deliberately left on the rate-limit window.
    public func dailyTodayValue(unit: BudgetUnit, now: Date = Date(), calendar: Calendar = .current) -> Double {
        if let t = calendarWeekDaily.first(where: { isCurrentDayBucket($0, now: now, calendar: calendar) }) {
            return dayValue(t, unit: unit)
        }
        return unit == .usd ? today.costUSD : Double(totalsTokens(today))
    }

    /// A usual day: the mean over the last `dailyBaselineDays` prior active days. 0 = no history.
    ///
    /// Reads `allTimeDaily`, not `weekDaily`. The rate-limit window is emptied by its own reset, so
    /// on the reset weekday this had no priors at all and the bar fell back to "building daily
    /// average…" while the figure above it was perfectly correct — reported live, several times a
    /// month. A lifetime series has no such cliff.
    public func dailyAverage(unit: BudgetUnit, now: Date = Date(), calendar: Calendar = .current) -> Double {
        priorDayMean({ dayValue($0, unit: unit) }, now: now, calendar: calendar)
    }

    /// Bar fill: a usual day fills the bar, so the fill IS "today as a share of a usual day" and
    /// matches the percentage printed beside it. 0 when no history.
    ///
    /// This used to put the average at the MIDPOINT (full ≈ 2× a usual day) to leave room to show
    /// a heavy day. Nobody read it that way: a day at 66% of normal drew a third of a bar, and
    /// once the caption stated "today 66%" the bar and the number visibly disagreed. Days past a
    /// usual one now clamp at full and are called out by colour plus the exact % in the caption,
    /// which keeps the information without making the bar lie.
    public func dailyPaceFraction(unit: BudgetUnit, now: Date = Date(), calendar: Calendar = .current) -> Double {
        let avg = dailyAverage(unit: unit, now: now, calendar: calendar)
        guard avg > 0 else { return 0 }
        return min(1, max(0, dailyTodayValue(unit: unit, now: now, calendar: calendar) / avg))
    }

    /// True once today has passed a usual day — the bar is pinned full, so the caption's % and a
    /// colour change are what carry the overshoot.
    public func dailyPaceExceedsAverage(unit: BudgetUnit, now: Date = Date(),
                                        calendar: Calendar = .current) -> Bool {
        let avg = dailyAverage(unit: unit, now: now, calendar: calendar)
        return avg > 0 && dailyTodayValue(unit: unit, now: now, calendar: calendar) > avg
    }

    public func hasDailyHistory(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        dailyAverage(unit: budgetUnit, now: now, calendar: calendar) > 0
    }

    // MARK: - Subagent pace
    //
    // The same three questions as the daily pace above, asked of the subagent slice alone, and
    // deliberately written to mirror it line for line — the two bars sit one above the other and
    // must not drift apart in how they define "a usual day".
    //
    // Why a PACE and not a share: a share of today has no ceiling, so the gauge ramp (which means
    // "close to a limit" on every other bar) would be lying. "Today against your usual subagent day"
    // is the same kind of question the Today bar asks, so the ramp keeps its meaning.

    private func daySidechainValue(_ d: DayTotal, unit: BudgetUnit) -> Double {
        // No per-day cost split exists for the sidechain slice, so in $ mode this scales the day's
        // cost by the subagent share of its tokens. Approximate, and only used for the bar's shape.
        guard unit == .usd else { return Double(daySidechainTokens(d)) }
        let all = Double(dayTokens(d))
        return all > 0 ? d.costUSD * Double(daySidechainTokens(d)) / all : 0
    }

    /// Same source and same window as `dailyAverage`, over the subagent slice — but it selects its
    /// OWN active days, so a day that ran turns and delegated none of them doesn't use up a slot.
    public func subagentDailyAverage(unit: BudgetUnit, now: Date = Date(),
                                     calendar: Calendar = .current) -> Double {
        priorDayMean({ daySidechainValue($0, unit: unit) }, now: now, calendar: calendar)
    }

    /// Same fix as `dailyTodayValue`, same reason: `calendarWeekDaily`, not `weekDaily`.
    public func subagentTodayValue(unit: BudgetUnit, now: Date = Date(),
                                   calendar: Calendar = .current) -> Double {
        if let t = calendarWeekDaily.first(where: { isCurrentDayBucket($0, now: now, calendar: calendar) }) {
            return daySidechainValue(t, unit: unit)
        }
        return unit == .usd ? today.costUSD * sidechainShare(today) : Double(sidechainTokens(today))
    }

    public func subagentPaceFraction(unit: BudgetUnit, now: Date = Date(),
                                     calendar: Calendar = .current) -> Double {
        let avg = subagentDailyAverage(unit: unit, now: now, calendar: calendar)
        guard avg > 0 else { return 0 }
        return min(1, max(0, subagentTodayValue(unit: unit, now: now, calendar: calendar) / avg))
    }

    public func subagentPaceExceedsAverage(unit: BudgetUnit, now: Date = Date(),
                                           calendar: Calendar = .current) -> Bool {
        let avg = subagentDailyAverage(unit: unit, now: now, calendar: calendar)
        return avg > 0 && subagentTodayValue(unit: unit, now: now, calendar: calendar) > avg
    }

    // MARK: - Token display basis
    // Every token figure on screen shows "work" (input+output) or cache-inclusive "total", per the
    // user's `tokenBasis`, and funnels through these so the choice stays consistent. The gauge
    // subtitles included: they used to be hard-wired to work, which put a ~300× gap between
    // "4.2M used this week" and the "Week" figure directly below it under the .total default.
    // Cost ($) is always cache-inclusive and is never routed through here.

    public func tokens(work: Int, total: Int) -> Int { tokenBasis == .total ? total : work }
    public func dayTokens(_ d: DayTotal) -> Int     { tokens(work: d.workTokens, total: d.totalTokens) }
    public func hourTokens(_ h: HourTotal) -> Int   { tokens(work: h.workTokens, total: h.totalTokens) }
    public func modelTokens(_ m: ModelTotal) -> Int { tokens(work: m.workTokens, total: m.totalTokens) }
    public func totalsTokens(_ t: Totals) -> Int    { tokens(work: t.workTokens, total: t.totalTokens) }
    public func blockTokens(_ b: UsageBlock) -> Int { tokens(work: b.workTokens, total: b.totalTokens) }

    /// The word for the current basis, so a figure can name its own unit ("4.2M work used…").
    public var tokenBasisLabel: String { tokenBasis == .total ? "total" : "work" }

    // MARK: - Subagent share
    // Subagent turns are a large slice of real usage (often ~40% of turns) but a tiny slice of
    // WORK tokens — their cost is almost entirely cache reads, so on the work basis they look
    // like they aren't being counted at all. These expose the split so a tooltip can say so.

    public func sidechainTokens(_ t: Totals) -> Int {
        tokens(work: t.sidechainWorkTokens, total: t.sidechainTotalTokens)
    }
    public func daySidechainTokens(_ d: DayTotal) -> Int {
        tokens(work: d.sidechainWorkTokens, total: d.sidechainTotalTokens)
    }
    public func sidechainTokens(_ b: UsageBlock) -> Int {
        tokens(work: b.sidechainWorkTokens, total: b.sidechainTotalTokens)
    }

    /// Subagent share, 0…1, on the current basis. Zero when nothing was counted.
    public func sidechainShare(_ t: Totals) -> Double {
        share(part: sidechainTokens(t), of: totalsTokens(t))
    }
    public func sidechainShare(_ b: UsageBlock) -> Double {
        share(part: sidechainTokens(b), of: blockTokens(b))
    }

    /// One day's subagent share, 0…1 — what `SubagentShareChart` draws.
    ///
    /// **Clamped, unlike the other two.** They feed a tooltip clause that says "N% of this figure",
    /// where an impossible 105% would merely read as odd. This one is a bar HEIGHT against a
    /// full-height track, and a fraction above 1 draws outside its own slot. The slice is a subset of
    /// the day by construction, so the clamp should never bind — it's there because the failure mode
    /// if it ever does is a rendering artifact rather than a wrong number.
    public func daySidechainShare(_ d: DayTotal) -> Double {
        min(1, max(0, share(part: daySidechainTokens(d), of: dayTokens(d))))
    }

    /// A tooltip clause naming the subagent share, or "" when there's nothing to say.
    public func sidechainNote(_ t: Totals) -> String { sidechainNote(share: sidechainShare(t)) }
    public func sidechainNote(_ b: UsageBlock) -> String { sidechainNote(share: sidechainShare(b)) }

    private func share(part: Int, of whole: Int) -> Double {
        whole > 0 ? Double(part) / Double(whole) : 0
    }

    private func sidechainNote(share: Double) -> String {
        guard includeSubagents else { return "" }
        let pct = Int((share * 100).rounded())
        guard pct > 0 else { return "" }
        return " Sub-agents (the Task tool) account for \(pct)% of this \(tokenBasisLabel) figure."
    }

    // MARK: - Hourly (today)

    /// The local hour (0...23) with the most usage today, or nil if today has no usage.
    public func peakHour(unit: BudgetUnit) -> Int? {
        let vals = todayHourly.map { unit == .usd ? $0.costUSD : Double(hourTokens($0)) }
        guard let m = vals.max(), m > 0 else { return nil }
        return vals.firstIndex(of: m)
    }

    // MARK: - Budgets typed by hand

    /// A budget the user typed into Settings. It lands in the same fields a fit writes, so this is
    /// the one place that can tell the two apart: it drops that gauge's fit stamp and percentage,
    /// and the gauge reads `custom` rather than `fitted` / "calibrated" from here on.
    ///
    /// An explicit call from the Settings binding, not a `didSet` on the fields: both fit writers
    /// assign the fields and only then stamp them, and `loadConfig` and `init`'s plan mirror assign
    /// them too — none of those is an edit, and a `didSet` can't tell them from one. Each gauge
    /// drops only its own stamp, since the two fit and expire independently. An unchanged value is
    /// not an edit: a text field can commit the number it already shows.
    public func setBudgetByHand(_ window: GaugeWindow, tokens: Int) {
        guard tokens != (window == .block ? tokenBudget : weeklyTokenBudget) else { return }
        if window == .block { tokenBudget = tokens } else { weeklyTokenBudget = tokens }
        dropFit(window)
    }

    /// The US$ counterpart of `setBudgetByHand(_:tokens:)`.
    public func setBudgetByHand(_ window: GaugeWindow, cost: Double) {
        guard cost != (window == .block ? costBudget : weeklyCostBudget) else { return }
        if window == .block { costBudget = cost } else { weeklyCostBudget = cost }
        dropFit(window)
    }

    private func dropFit(_ window: GaugeWindow) {
        if window == .block {
            lastCalibratedAt = nil
            blockFitPercent = nil
        } else {
            weeklyCalibratedAt = nil
            weeklyFitPercent = nil
        }
    }

    // MARK: - Calibration to Claude's /usage

    /// Fit the 5h and/or weekly budgets so the gauges read the percentages Claude's
    /// `/usage` shows right now. A non-positive pct (or a gauge with no measured usage
    /// to back-solve from) leaves that gauge untouched. Returns true if anything was set.
    ///
    /// Subscription usage isn't exposed by any API, so this manual sync is the only bridge
    /// to Anthropic's real numbers. We back-solve `budget = currentValue / (pct/100)` against
    /// the live gauge value (which already accounts for cost-weighting), persist, and stamp
    /// the moment so staleness can be surfaced.
    @discardableResult
    public func calibrateLimits(sessionPct: Double, weeklyPct: Double,
                                unit: BudgetUnit, now: Date = Date()) -> Bool {
        var wroteBlock = false, wroteWeekly = false
        if sessionPct > 0 {
            let v = blockValue(unit: unit)
            if v > 0 {
                let budget = v / (sessionPct / 100)
                if unit == .tokens { tokenBudget = Int(budget) } else { costBudget = budget }
                wroteBlock = true
            }
        }
        if weeklyPct > 0 {
            let v = weeklyValue(unit: unit)
            if v > 0 {
                let budget = v / (weeklyPct / 100)
                if unit == .tokens { weeklyTokenBudget = Int(budget) } else { weeklyCostBudget = budget }
                wroteWeekly = true
            }
        }
        let did = wroteBlock || wroteWeekly
        if did {
            autoBudgetFromPlan = false        // calibrated budgets override the plan estimate
            lastCalibratedAt = now            // the sheet fits both gauges in one go, so both
            weeklyCalibratedAt = now          // stamps move together here
            // …but each vouches only for what this fit wrote: the unit on screen, and nothing for a
            // gauge left blank or with no usage. The other unit's field is whatever it held — a
            // typed budget, or an older fit this new stamp would misdate.
            blockFitUnits = wroteBlock ? [unit] : []
            weeklyFitUnits = wroteWeekly ? [unit] : []
            // An explicit user action always wins, but record what it was fitted at so the
            // automatic path can judge later samples against it like any other fit.
            if sessionPct > 0 { blockFitPercent = sessionPct }
            if weeklyPct > 0 { weeklyFitPercent = weeklyPct }
            calibrationWasAutomatic = false   // typed in by hand, not synced from the statusline
            saveConfigAndRecompute()
        }
        return did
    }

    /// Below this server-reported percentage the back-solve is noise, not calibration: the cache
    /// stores whole percents, so the ±0.5 rounding is ±5% of the derived budget at 10% utilization
    /// but ±17% at 3%.
    public static let autoCalibrationMinPercent = 10.0

    /// How far our window boundaries may sit from Claude's before we re-align. Wide enough that
    /// an aligned pair stops rewriting `UserDefaults` on every 30s tick.
    public static let windowAlignTolerance: TimeInterval = 60

    /// Keep the Auto budgets — and our own window boundaries — matched to Claude's real numbers
    /// whenever the statusline cache offers a usable pair. The budgets are written into the same
    /// fields the manual sheet uses, so the existing "a fresh calibration wins" branch of
    /// `blockBudget`/`weeklyBudget` picks them up; the gauge value chain is untouched.
    ///
    /// Why it matters: the fallback anchor is built from the user's own completed windows, which
    /// says nothing about where Anthropic's cap actually is. Measured on real data it ran 5.9×
    /// high on the 5h gauge and 2.7× high on the weekly one; the server percentages fix both.
    ///
    /// Deliberately NOT a call to `calibrateLimits`: that ends in `saveConfigAndRecompute()`,
    /// and this runs inside `recompute()`.
    private func applyServerCalibration(now: Date, entries: [UsageEntry]) {
        guard serverFresh(now: now) else { return }
        // Each window is handled on its own: they reset on different clocks, and a 5h rollover
        // must not drag a still-valid weekly fit down with it.
        let five = serverUsage?.fiveHour.flatMap { $0.isUsable(now: now) ? $0 : nil }
        let seven = serverUsage?.sevenDay.flatMap { $0.isUsable(now: now) ? $0 : nil }

        // Alignment doesn't divide by the percentage, so it isn't subject to the noise floor —
        // it only needs the reset instants, which are exact.
        var changed = alignWindowsToServer(fiveEnd: five?.resetsAt, sevenEnd: seven?.resetsAt, now: now)
        changed = fitBudgetsToServer(five: five, seven: seven, now: now, entries: entries) || changed
        if changed { persistCalibration() }
    }

    /// Phase-align our 5h grid and weekly anchor to Claude's real reset instants. Returns whether
    /// anything moved.
    ///
    /// Our 5h grid is anchored to the user's first message after a ≥5h gap, so it drifts off
    /// Anthropic's: measured 4h out in practice (ours 09:15–14:15 against Claude's 13:00–18:00).
    /// That misattributes usage on both sides of the real reset and makes "resets in" wrong, and
    /// `resets_at` is the exact answer — there's nothing to guess at.
    private func alignWindowsToServer(fiveEnd: Date?, sevenEnd: Date?, now: Date) -> Bool {
        var moved = false
        if let fiveEnd, let block = activeBlock {
            // Both grids have the same 5h period, so only the phase matters. Fold the correction
            // into ±2.5h rather than accumulating whole periods into the offset, and judge the
            // tolerance on that — a 30s error is 30s, not "4h59m the other way round".
            let period = FiveHourBlockEngine.blockDuration
            let raw = fiveEnd.timeIntervalSince(block.endsAt)
            var delta = raw - (raw / period).rounded() * period
            if abs(delta) > Self.windowAlignTolerance {
                // Then take the non-positive representative, so the anchor only ever moves
                // *earlier*. `activeSession` clamps `steps` at 0, so an anchor pushed past `now`
                // would pin the block's start into the future instead of re-phasing the grid.
                if delta > 0 { delta -= period }
                sessionResetOffset += delta
                moved = true
            }
        }
        if let sevenEnd {
            // Judge this the same way as the 5h side — on how far our window boundary actually
            // sits from Claude's — rather than on whether the (weekday, hour, minute) triple
            // differs. The server's instant wobbles either side of the minute (07:59:59.74Z one
            // tick, 08:00:00.46Z the next), so comparing truncated components flipped the anchor
            // 15:00 ⇄ 14:59 forever, rewriting prefs and shifting the window every 30s.
            let period = WeeklyWindowEngine.weekDuration
            let raw = sevenEnd.timeIntervalSince(WeeklyWindowEngine.window(anchor: weeklyAnchor,
                                                                          now: now).end)
            let delta = raw - (raw / period).rounded() * period
            if abs(delta) > Self.windowAlignTolerance {
                // The anchor is a (weekday, hour, minute) rule, so round to the minute we're
                // going to store instead of truncating toward the previous one.
                let rounded = Date(timeIntervalSinceReferenceDate:
                    (sevenEnd.timeIntervalSinceReferenceDate / 60).rounded() * 60)
                let c = calendar.dateComponents([.weekday, .hour, .minute], from: rounded)
                if let wd = c.weekday, let h = c.hour, let m = c.minute {
                    weeklyResetWeekday = wd
                    weeklyResetHour = h
                    weeklyResetMinute = m
                    moved = true
                }
            }
        }
        return moved
    }

    /// Back-solve `budget = used ÷ %` for each window independently, in both units.
    /// Returns whether a persist is warranted.
    private func fitBudgetsToServer(five: ServerLimit?, seven: ServerLimit?,
                                    now: Date, entries: [UsageEntry]) -> Bool {
        guard autoPeakBudget else { return false }   // Plan/Custom budgets belong to the user
        var moved = false, fitted = false

        // Each side has its own stamp and its own noise floor, so one being unusable or quiet
        // never invalidates the other. Both units are fitted, not just the active one, so
        // flipping Tokens↔US$ doesn't show a budget from whenever that unit was last selected.
        // A unit with nothing to divide (every model unpriced → cost 0) is left alone, not zeroed.
        // Whether a reading is good enough to replace the stored fit is `shouldAcceptFit`'s call —
        // newer is not better here.
        //
        // Each window's usage is measured over *Claude's* interval, not `blockValue`/
        // `weeklyValue` — see `alignWindowsToServer` for the drift. Alignment fixes it going
        // forward, but this pass still holds the old boundaries, and a percentage divided into a
        // different interval is meaningless: it gave a 21.1M session budget where the answer
        // was 2.3M.
        if let five, let end = five.resetsAt,
           shouldAcceptFit(newPercent: five.utilization, storedPercent: blockFitPercent,
                           storedAt: lastCalibratedAt, sameWindow: !blockReadingPredatesWindow(now: now),
                           now: now) {
            let v = gaugeValues(from: end.addingTimeInterval(-FiveHourBlockEngine.blockDuration),
                                to: now, entries: entries)
            var wrote: Set<BudgetUnit> = []
            if v.weighted > 0 {
                let fit = v.weighted / five.fraction
                moved = drifted(Double(tokenBudget), fit) || moved
                tokenBudget = Int(fit)
                wrote.insert(.tokens)
            }
            if v.cost > 0 {
                let fit = v.cost / five.fraction
                moved = drifted(costBudget, fit) || moved
                costBudget = fit
                wrote.insert(.usd)
            }
            if !wrote.isEmpty {
                lastCalibratedAt = now; blockFitPercent = five.utilization; blockFitUnits = wrote
                fitted = true
            }
        }

        if let seven, let end = seven.resetsAt,
           shouldAcceptFit(newPercent: seven.utilization, storedPercent: weeklyFitPercent,
                           storedAt: weeklyCalibratedAt, sameWindow: !weeklyReadingPredatesWindow(now: now),
                           now: now) {
            let v = gaugeValues(from: end.addingTimeInterval(-WeeklyWindowEngine.weekDuration),
                                to: now, entries: entries)
            var wrote: Set<BudgetUnit> = []
            if v.weighted > 0 {
                let fit = v.weighted / seven.fraction
                moved = drifted(Double(weeklyTokenBudget), fit) || moved
                weeklyTokenBudget = Int(fit)
                wrote.insert(.tokens)
            }
            if v.cost > 0 {
                let fit = v.cost / seven.fraction
                moved = drifted(weeklyCostBudget, fit) || moved
                weeklyCostBudget = fit
                wrote.insert(.usd)
            }
            if !wrote.isEmpty {
                weeklyCalibratedAt = now; weeklyFitPercent = seven.utilization; weeklyFitUnits = wrote
                fitted = true
            }
        }
        guard fitted else { return false }

        // Same reason the manual sheet clears it: `init` re-mirrors the plan estimate over the
        // stored budgets while this is set, so leaving it on would discard the fit on next launch.
        autoBudgetFromPlan = false
        calibrationWasAutomatic = true
        // The stamps are refreshed in memory every pass so a calibration never goes stale while
        // the statusline is live, but a 30s timer must not rewrite `UserDefaults` forever.
        return moved || !calibrationWasPersisted
    }

    /// Move the US$ fits to the current prices after a build changed the default ones.
    ///
    /// A US$ fit is `cost ÷ %`, so old-price budgets under new-price costs misread by the price
    /// change, and nothing refits a Calibrate-sheet fit under Custom. The usage behind the fit is
    /// still in the logs, so the same usage at both tables gives the factor. The fit's own window
    /// start isn't kept; the span before its stamp has the same model mix, which is all a ratio needs.
    private func repriceFitsIfNeeded(entries: [UsageEntry]) {
        guard let old = tableBeforeMerge, !entries.isEmpty else { return }
        tableBeforeMerge = nil
        // Under Plan the stored fields mirror the plan's figures, not a fit.
        if !autoBudgetFromPlan {
            let before = PriceResolver(old), after = PriceResolver(pricing)
            func factor(_ stamp: Date, _ span: TimeInterval) -> Double? {
                var was = 0.0, now = 0.0
                for e in entries where e.timestamp >= stamp.addingTimeInterval(-span) && e.timestamp <= stamp {
                    was += before.cost(for: e)
                    now += after.cost(for: e)
                }
                return was > 0 && now > 0 ? now / was : nil
            }
            // No factor: stop calling the budget a fit, and let any usable reading replace it.
            if let stamp = lastCalibratedAt, blockFitUnits.contains(.usd) {
                if let f = factor(stamp, FiveHourBlockEngine.blockDuration) { costBudget *= f }
                else { blockFitUnits.remove(.usd); blockFitPercent = nil }
            }
            if let stamp = weeklyCalibratedAt, weeklyFitUnits.contains(.usd) {
                if let f = factor(stamp, WeeklyWindowEngine.weekDuration) { weeklyCostBudget *= f }
                else { weeklyFitUnits.remove(.usd); weeklyFitPercent = nil }
            }
        }
        if let data = try? JSONEncoder().encode(pricing) { defaults.set(data, forKey: Key.pricing) }
        persistCalibration()
    }

    /// Exactly what `blockValue`/`weeklyValue` report — cost-weighted when that's on, raw work
    /// otherwise — but over an arbitrary window, so a server percentage can be divided into the
    /// same interval it describes. Both units come back so each can be fitted.
    private func gaugeValues(from start: Date, to end: Date,
                             entries: [UsageEntry]) -> (weighted: Double, cost: Double) {
        var weighted = 0.0, cost = 0.0
        let prices = PriceResolver(pricing)
        for e in entries where e.timestamp >= start && e.timestamp < end {
            weighted += Double(e.workTokens) * (weightTokensByModel ? prices.weight(for: e.family) : 1)
            cost += prices.cost(for: e)
        }
        return (weighted, cost)
    }

    private func drifted(_ old: Double, _ new: Double) -> Bool {
        old <= 0 || abs(new - old) / old > 0.01
    }

    /// How long a fitted cap stays authoritative without being refreshed. Long enough that a 5h
    /// window reset (4–5× a day) never touches it, short enough to follow a plan change.
    public static let calibrationExpiry: TimeInterval = 14 * 86_400

    public func blockFitIsExpired(now: Date = Date()) -> Bool { expired(lastCalibratedAt, now: now) }
    public func weeklyFitIsExpired(now: Date = Date()) -> Bool { expired(weeklyCalibratedAt, now: now) }

    private func expired(_ stamp: Date?, now: Date) -> Bool {
        guard let stamp else { return true }
        return now.timeIntervalSince(stamp) > Self.calibrationExpiry
    }

    /// Above this the reading is saturated: you may already be throttled and still logging turns,
    /// so `used ÷ 1.0` reads as a cap larger than the real one.
    public static let autoCalibrationMaxPercent = 98.0

    /// Should a fresh server reading replace the stored fit for this gauge?
    ///
    /// Not simply "is it newer". A fit's precision is set by the percentage it was divided by, so
    /// the newest sample is routinely the *worst* one — a window that has just reset reads 10–12%,
    /// where ±0.5% rounding is ±5% of the budget, and it was overwriting readings taken at 96%.
    /// Within one window percentages only grow, so a later sample there is strictly better; across
    /// windows we defend the stored fit and let that claim decay linearly to nothing over
    /// `calibrationExpiry`, so a stale-but-precise fit still yields eventually without a cliff.
    private func shouldAcceptFit(newPercent: Double, storedPercent: Double?, storedAt: Date?,
                                 sameWindow: Bool, now: Date) -> Bool {
        guard newPercent >= Self.autoCalibrationMinPercent,
              newPercent <= Self.autoCalibrationMaxPercent else { return false }
        guard let storedPercent, let storedAt, !expired(storedAt, now: now) else { return true }
        if sameWindow { return true }
        let decay = max(0, 1 - now.timeIntervalSince(storedAt) / Self.calibrationExpiry)
        return newPercent >= max(Self.autoCalibrationMinPercent, storedPercent * decay)
    }

    /// Every stamp held in memory has a key on disk. Not the 5h key alone: a cleared stamp is now
    /// removed rather than written as `0`, so after a weekly-only fit that key stays absent, and
    /// reading "absent" as "never persisted" would rewrite `UserDefaults` on every 30s tick.
    private var calibrationWasPersisted: Bool {
        (lastCalibratedAt == nil || defaults.object(forKey: Key.lastCalibratedAt) != nil)
            && (weeklyCalibratedAt == nil || defaults.object(forKey: Key.weeklyCalibratedAt) != nil)
    }

    /// Optional settings are stored by presence, never by a sentinel — see `billingCycleDayOverride`.
    private func persistOptional(_ value: Double?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// Persist only what `applyServerCalibration` touched — no recompute, no full config write.
    private func persistCalibration() {
        defaults.set(sessionResetOffset, forKey: Key.sessionResetOffset)
        defaults.set(weeklyResetWeekday, forKey: Key.weeklyResetWeekday)
        defaults.set(weeklyResetHour, forKey: Key.weeklyResetHour)
        defaults.set(weeklyResetMinute, forKey: Key.weeklyResetMinute)
        defaults.set(autoBudgetFromPlan, forKey: Key.autoBudgetFromPlan)
        defaults.set(tokenBudget, forKey: Key.tokenBudget)
        defaults.set(costBudget, forKey: Key.costBudget)
        defaults.set(weeklyTokenBudget, forKey: Key.weeklyTokenBudget)
        defaults.set(weeklyCostBudget, forKey: Key.weeklyCostBudget)
        persistFits()
    }

    /// Every fit field, for both persisters, so neither can drift from the other. All by presence:
    /// a cleared stamp is removed, never written as `0` — that came back on the next launch as a
    /// 1970 fit and Settings read "Last calibrated 20786d ago" after a hand edit. A gauge's units
    /// go with its stamp.
    private func persistFits() {
        persistOptional(lastCalibratedAt?.timeIntervalSince1970, forKey: Key.lastCalibratedAt)
        persistOptional(weeklyCalibratedAt?.timeIntervalSince1970, forKey: Key.weeklyCalibratedAt)
        persistOptional(blockFitPercent, forKey: Key.blockFitPercent)
        persistOptional(weeklyFitPercent, forKey: Key.weeklyFitPercent)
        persistUnits(lastCalibratedAt == nil ? nil : blockFitUnits, forKey: Key.blockFitUnits)
        persistUnits(weeklyCalibratedAt == nil ? nil : weeklyFitUnits, forKey: Key.weeklyFitUnits)
        defaults.set(calibrationWasAutomatic, forKey: Key.calibrationWasAutomatic)
    }

    private func persistUnits(_ units: Set<BudgetUnit>?, forKey key: String) {
        if let units {
            defaults.set(units.map { $0.rawValue }.sorted(), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// The units a saved stamp vouches for; nil leaves the default. Prefs from before they were
    /// recorded get only what the old writers prove: a statusline fit wrote every unit with usage to
    /// divide (any priced model gives both), but the Calibrate sheet wrote only the unit on screen,
    /// which the prefs don't keep — so a sheet fit vouches for neither. Only a label can move: an
    /// unvouched stamp still divides by the same stored field (see `estimateSource`).
    private func loadFitUnits(_ key: String, stamped: Bool) -> Set<BudgetUnit>? {
        if let raw = defaults.stringArray(forKey: key) {
            return Set(raw.compactMap { BudgetUnit(rawValue: $0) })
        }
        guard stamped else { return nil }
        return calibrationWasAutomatic ? Set(BudgetUnit.allCases) : []
    }

    /// True when the stored 5h percentage predates the current block — a reset has occurred since
    /// it was taken — or there is no stamp at all.
    ///
    /// This no longer invalidates the budget (see `blockBudget`): a cap doesn't reset when the
    /// window does. It survives as the "is this reading from the same window as the stored fit?"
    /// test `shouldAcceptFit` needs, since percentages only climb within a window. Not the
    /// user-facing staleness: that needs a fit to exist (see `blockCalibrationIsStale`).
    private func blockReadingPredatesWindow(now: Date) -> Bool {
        guard let cal = lastCalibratedAt else { return true }
        if let blockStart = activeBlock?.start, cal < blockStart { return true }
        return false
    }

    /// The same for the weekly window, judged **only** against the weekly reset — a 5h rollover
    /// says nothing about whether a weekly percentage is still current.
    private func weeklyReadingPredatesWindow(now: Date) -> Bool {
        guard let cal = weeklyCalibratedAt else { return true }
        return cal < WeeklyWindowEngine.window(anchor: weeklyAnchor, now: now).start
    }

    /// "A limit reset since you calibrated": the 5h gauge reads `fitted` (an untouched fit, in the
    /// unit shown) and its block has reset since. No fit, nothing to call stale — a budget the user
    /// just typed got this copy when a cleared stamp counted as stale.
    public func blockCalibrationIsStale(now: Date = Date()) -> Bool {
        estimateSource(.block, unit: budgetUnit, now: now) == .fitted && blockReadingPredatesWindow(now: now)
    }

    /// The same for the weekly gauge.
    public func weeklyCalibrationIsStale(now: Date = Date()) -> Bool {
        estimateSource(.weekly, unit: budgetUnit, now: now) == .fitted && weeklyReadingPredatesWindow(now: now)
    }

    /// Either gauge holds a fit whose window has reset since. Nothing depends on this except wording.
    public func calibrationIsStale(now: Date = Date()) -> Bool {
        blockCalibrationIsStale(now: now) || weeklyCalibrationIsStale(now: now)
    }

    /// `calibrationIsStale(now:)` with the current clock — convenient for SwiftUI reads.
    public var calibrationIsStale: Bool { calibrationIsStale() }

    /// Short relative age of the last calibration ("just now", "2h ago", "3d ago"),
    /// or nil if never calibrated.
    public var calibrationAgeDescription: String? {
        guard let cal = lastCalibratedAt else { return nil }
        return Format.relativeAge(from: cal)
    }

    public enum GaugeWindow: Sendable { case block, weekly }

    /// Plain-language description of what a gauge's percentage is measured against right now — so
    /// the UI can be honest about the denominator (local anchor vs calibrated vs estimate).
    ///
    /// Per gauge, because the two fit and expire independently: the weekly budget can be Claude's
    /// while the 5h one has aged out to the local anchor, and one shared sentence would
    /// misdescribe whichever it wasn't written about.
    ///
    /// The fit's percentage is named because it *is* the precision: a cap back-solved at 96% is
    /// worth ten of one back-solved at 10%.
    public func budgetBasisDescription(for window: GaugeWindow) -> String {
        let stamp = window == .block ? lastCalibratedAt : weeklyCalibratedAt
        let percent = window == .block ? blockFitPercent : weeklyFitPercent
        let source = estimateSource(window, unit: budgetUnit)
        // `.fitted` already means `holdsUntouchedFit` in the unit shown — in Auto or Custom alike. A
        // number the user typed, or a field no fit wrote, is `.custom` and never reads as calibrated.
        if source == .fitted, let stamp {
            let age = Format.relativeAge(from: stamp)
            let at = percent.map { " at \(Int($0.rounded()))%" } ?? ""
            return calibrationWasAutomatic ? "Claude's live usage — synced \(age)\(at)"
                                           : "Claude's /usage — calibrated \(age)\(at)"
        }
        switch source {
        // Deliberately not "your ceiling ≈ Anthropic's cap". Measured on real data this ran
        // ~3× above the real 5h limit, because a reconstructed window can straddle one of
        // Claude's resets and hold more than one limit's worth.
        case .anchor: return "a rough upper bound from your own history — it runs high, and is not Anthropic's cap"
        case .plan: return "a tier-scaled plan estimate"
        // "Custom" in copy means typed. Under Auto a typed edit drops the stamp and falls to anchor
        // or plan, so `.custom` there is only a stamp no fit vouches for in the unit shown (a legacy
        // sheet fit, a blank %, the other unit): name neither a fit nor a typed number.
        case .fitted, .custom, .server:
            return autoPeakBudget ? "a stored budget" : "your custom budget"
        }
    }

    /// The 5h gauge's basis — kept for callers that predate the split.
    public var budgetBasisDescription: String { budgetBasisDescription(for: .block) }

    // MARK: - Claude Code's /stats figures

    /// Fold in what `/stats` would add on top of its cache, off the main actor, at most once per
    /// `statsRefreshInterval`. Called from every `recompute()`, which is to say whenever a transcript
    /// moves — a request inside the interval leaves one trailing refresh behind it, so the last
    /// burst of a session is never left out.
    ///
    /// A new cache watermark skips the wait: the old delta covers days the cache now holds, so
    /// `StatsSnapshot.merge` drops it rather than double-count, and until a new one lands the panel
    /// is the bare cache — short by today.
    private func requestStatsDelta(now: Date) {
        guard let scanner = statsScanner, let cache = statsCache else { return }
        if statsDeltaInFlight { statsDeltaFollowUp = true; return }
        let fromDay = cache.nextDay
        let wait = statsDelta?.fromDay == fromDay
            ? Self.statsRefreshInterval - now.timeIntervalSince(statsDeltaStartedAt) : 0
        if wait > 0 {
            guard !statsDeltaTrailing else { return }
            statsDeltaTrailing = true
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self else { return }
                self.statsDeltaTrailing = false
                self.requestStatsDelta(now: Date())
            }
            return
        }
        statsDeltaInFlight = true
        statsDeltaStartedAt = now
        let zone = TimeZone.current
        Task { [weak self] in
            let delta = await scanner.delta(fromDay: fromDay, now: now, timeZone: zone)
            guard let self else { return }
            self.statsDelta = delta
            self.rebuildStats(now: Date())
            self.statsDeltaInFlight = false
            // A fold-in reads up to 100 MiB per changed transcript; its buffers are freed, but malloc
            // keeps the arenas unless asked — the same reason a scan ends with this call.
            Self.returnFreedMemoryToTheOS()
            if self.statsDeltaFollowUp {
                self.statsDeltaFollowUp = false
                self.requestStatsDelta(now: Date())
            }
        }
    }

    private func rebuildStats(now: Date) {
        stats = statsCache.map { StatsSnapshot.merge(cache: $0, delta: statsDelta, now: now) }
    }

    /// Whole days since Claude Code last saved its cache, counted on its own UTC days.
    ///
    /// This is the one thing ClaudePet cannot fix. Claude Code deletes transcripts after
    /// `cleanupPeriodDays` (30 by default) and folds them into its all-time totals only when `/stats`
    /// is opened — so a day that ages out before the next visit is gone from `/stats` for good, and
    /// from this panel with it, since it mirrors `/stats` exactly. Measured here: the cache sat at
    /// 17 Sep until 21 Oct, and the transcripts for 18–20 Sep were already partly deleted.
    public func statsCacheAgeDays(now: Date = Date()) -> Int? {
        statsCache?.nextDay.map { StatsDay.index(of: now) - ($0 - 1) }
    }

    /// "29 Jul" — the last day Claude Code folded into its cache.
    public var statsAsOfDescription: String? {
        guard let d = statsCache?.lastComputedDate() else { return nil }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }

    // MARK: - Live server usage (from the statusline cache)

    /// How recently the statusline must have written its cache for us to treat it as "live".
    /// Past this, the snapshot is assumed stale (the statusline stopped running) and we fall back
    /// to the local estimate.
    public static let serverDataMaxAge: TimeInterval = 30 * 60   // 30 min

    /// True only while the statusline cache is recent enough to trust.
    private func serverFresh(now: Date) -> Bool {
        serverUsage?.isFresh(now: now, maxAge: Self.serverDataMaxAge) == true
    }
    private var serverFresh: Bool { serverFresh(now: Date()) }

    /// Claude's real reading for a gauge, when the cache is fresh and that window hasn't reset — the
    /// one test for "this is Claude's %", shared by the fraction, the reset date and the source.
    public func serverLimit(_ window: GaugeWindow, now: Date = Date()) -> ServerLimit? {
        guard serverFresh(now: now),
              let s = window == .block ? serverUsage?.fiveHour : serverUsage?.sevenDay,
              s.isUsable(now: now) else { return nil }
        return s
    }

    /// Whether the account has a 5-hour session limit at all. False on a plan without one (Ultra,
    /// `AccountPlan.hasSessionLimit`): the widget and dashboard then draw no 5h gauge, the pet reads
    /// the weekly gauge, and live.json marks `fiveHour.limited` false. A fresh, usable 5h reading
    /// from Claude overrides the plan, so a plan that gains a session limit shows it at once.
    public func hasSessionLimit(now: Date = Date()) -> Bool {
        plan.hasSessionLimit || serverLimit(.block, now: now) != nil
    }
    public var hasSessionLimit: Bool { hasSessionLimit() }

    /// True when Claude's real 5h utilization is available, fresh, and its window hasn't reset.
    public var serverDriven5h: Bool { serverLimit(.block) != nil }
    /// True when Claude's real 7-day utilization is available, fresh, and its window hasn't reset.
    public var serverDriven7d: Bool { serverLimit(.weekly) != nil }

    /// Relative age of the statusline cache ("2m ago"), or nil if no cache was read.
    public var serverDataAge: String? { serverUsage.map { Format.relativeAge(from: $0.asOf) } }

    /// What a gauge's live badge shows. The statusline only rewrites its cache while a terminal
    /// session renders it, so a cache inside `serverDataMaxAge` can still lag Claude's real figure by
    /// several points (`aging`), and one past it is dropped for the estimate (`stale`). Both carry the
    /// age so the lag is visible, and both are clickable to re-read the file.
    public enum LiveBadge: Equatable {
        case none                  // live data off, or no cache file at all
        case live                  // fresh: under `badgeAgeThreshold`
        case aging(age: String)    // still trusted, but old enough to lag
        case stale(age: String)    // past `serverDataMaxAge`; the gauge shows the estimate
    }

    public static let badgeAgeThreshold: TimeInterval = 5 * 60

    /// `serverDriven` is that gauge's own flag: a fresh cache whose window has reset drives neither.
    public func liveBadge(serverDriven: Bool, now: Date = Date()) -> LiveBadge {
        guard useStatuslineData, let usage = serverUsage else { return .none }
        let age = Format.relativeAge(from: usage.asOf, now: now)
        if !usage.isFresh(now: now, maxAge: Self.serverDataMaxAge) { return .stale(age: age) }
        guard serverDriven else { return .none }
        return now.timeIntervalSince(usage.asOf) >= Self.badgeAgeThreshold ? .aging(age: age) : .live
    }

    /// Ask Codex for its live quota unless one request is already out or the last was under a minute
    /// ago. The child process is slow to start, so it runs off the main actor and lands in
    /// `applyCodexLive`. `force` is for the toggle and the reconnect button.
    public func refreshCodexLive(now: Date = Date(), force: Bool = false) {
        guard codexLiveEnabled, codexLiveTask == nil else { return }
        guard force || now.timeIntervalSince(codexLiveLastAttempt) >= Self.codexLiveInterval else { return }
        codexLiveLastAttempt = now
        let fetch = codexLiveFetch
        codexLiveTask = Task { [weak self] in
            let limits = await Task.detached(priority: .utility) { fetch() }.value
            self?.applyCodexLive(limits)
        }
    }

    func applyCodexLive(_ limits: [CodexLimit], now: Date = Date()) {
        codexLiveTask = nil
        guard codexLiveEnabled, !limits.isEmpty else { return }
        codexLiveReading = (limits, now)
        recompute(now: now)
    }

    /// Re-read the statusline cache now instead of on the next tick. Still local only: ClaudePet
    /// cannot make the statusline write a fresher file, so if this returns false the user has to run
    /// a terminal Claude Code session. Returns whether the 5h or weekly gauge is now Claude's figure.
    @discardableResult
    public func reconnectLiveUsage(now: Date = Date()) -> Bool {
        refreshCodexLive(now: now, force: true)
        recompute(now: now)
        return serverLimit(.block, now: now) != nil || serverLimit(.weekly, now: now) != nil
    }

    /// 5h reset moment — Claude's real reset when server-driven, else the local block end.
    public var blockResetDate: Date? { resetDate(.block) }
    /// Weekly reset moment — Claude's real reset when server-driven, else the local window end.
    public var weeklyResetDate: Date? { resetDate(.weekly) }

    public func resetDate(_ window: GaugeWindow, now: Date = Date()) -> Date? {
        if let r = serverLimit(window, now: now)?.resetsAt { return r }
        return window == .block ? activeBlock?.endsAt : weekReset
    }

    // MARK: - Mascot mood

    /// The pet's mood, from how close the **5-hour session** is to its limit, using the same gauge
    /// fraction the bar shows (server-live or local estimate). Idle when there's no active session,
    /// so the pet sleeps when you're away.
    ///
    /// It used to read `max(blockFraction, weeklyFraction)`, which meant a stormy pet could be caused
    /// by either limit and the picture couldn't tell you which. The weekly figure is now its own
    /// signal — `groundCondition`, the terrain under the pet's feet — so each carries exactly one
    /// number. Don't fold weekly back in here; that would make the ground redundant and the face
    /// ambiguous again.
    ///
    /// The one exception is a plan with no 5-hour limit (`hasSessionLimit`): there the 5h fraction
    /// divides by a cap that doesn't exist, so the face reads the weekly gauge, the only limit the
    /// account has. Ground and face then say the same thing, which is true. It still sleeps when no
    /// session is running: that is activity, not a limit.
    public var mascotEmotion: MascotEmotion { mascotEmotion(now: Date()) }

    public func mascotEmotion(now: Date) -> MascotEmotion {
        guard activeBlock != nil || serverLimit(.block, now: now) != nil else { return .sleeping }
        let window: GaugeWindow = hasSessionLimit(now: now) ? .block : .weekly
        switch gaugeFraction(window, unit: budgetUnit, now: now) {
        case ..<0.05: return .celebrating   // fresh window, lots of room
        case ..<0.25: return .happy
        case ..<0.50: return .content
        case ..<0.70: return .neutral
        case ..<0.85: return .focused
        case ..<0.95: return .worried
        case ..<1.00: return .alarmed
        default:      return .exhausted     // at or past the limit — throttling territory
        }
    }

    // MARK: - Weather & ground

    /// The pet's ambient sky, derived from the same mood the face shows — so the two always agree,
    /// and the whole scene means one thing: your 5-hour session (your week, on a plan with no 5-hour
    /// limit; see `mascotEmotion`).
    public var weatherCondition: WeatherCondition { .from(mascotEmotion) }

    /// The ground under the pet: the **weekly** limit. Unlike the mood there is no idle state — a
    /// week keeps running whether or not a session is active, so the terrain always says something.
    public var groundCondition: GroundCondition { groundCondition(now: Date()) }
    public func groundCondition(now: Date) -> GroundCondition {
        .from(weeklyFraction: gaugeFraction(.weekly, unit: budgetUnit, now: now))
    }

    /// What the mascot block is actually saying, in words — the hover text for the whole scene.
    ///
    /// Without it the two signals are undiscoverable: nothing on screen tells you the pet is your
    /// session and the ground is your week, so a calm pet on cracked earth just looks inconsistent.
    /// Naming both, with both percentages, is what turns it from decoration into a reading.
    public var petSceneDescription: String {
        let session = Int((blockFraction(unit: budgetUnit) * 100).rounded())
        let weekly = Int((weeklyFraction(unit: budgetUnit) * 100).rounded())
        let mood = mascotEmotion == .sleeping
            ? "The pet is asleep — no session is running."
            : hasSessionLimit
            ? "The pet and its sky follow your 5-hour session (\(session)% — \(mascotEmotion.rawValue), "
              + "\(weatherCondition.rawValue))."
            : "Your plan has no 5-hour limit, so the pet and its sky follow your weekly limit "
              + "(\(weekly)% — \(mascotEmotion.rawValue), \(weatherCondition.rawValue))."
        return mood + " The ground it stands on follows your weekly limit "
            + "(\(weekly)% — \(groundCondition.rawValue))."
    }

    /// One-shot weather moments (confetti, lightning) raised on a usage transition. The view drains
    /// these via `consumeWeatherEvents()`; they are never part of the steady weather state.
    public private(set) var pendingWeatherEvents: [WeatherEvent] = []

    // Previous state for edge detection. @ObservationIgnored so updating them inside `recompute()`
    // (which runs often) never triggers a view refresh.
    @ObservationIgnored private var prevWindowToken: WindowToken?
    @ObservationIgnored private var prevEmotion: MascotEmotion?
    @ObservationIgnored private var didInitialEdgePass = false

    /// Identity of the current 5-hour window, robust across local and server-driven modes — so we
    /// can tell when a genuinely *fresh* window has begun (vs. the same window being recomputed).
    private struct WindowToken: Equatable {
        var blockStart: Date?     // local 5h block start
        var serverReset: Date?    // Claude's real window reset (only when server-driven)
        var isActive: Bool        // is any 5h window active at all
    }

    /// Drain the queued one-shot weather events (returns them and clears the queue). The view calls
    /// this from an `.onChange`, never inside its draw closure.
    public func consumeWeatherEvents() -> [WeatherEvent] {
        let events = pendingWeatherEvents
        pendingWeatherEvents = []
        return events
    }

    /// Notice usage transitions and queue one-shot weather events. Called at the end of every
    /// `recompute()`. Each event fires exactly once per transition; nothing fires on the first pass
    /// after launch, so loading an already-active or already-high window doesn't spam confetti or
    /// lightning.
    private func detectWeatherEdges() {
        let token = WindowToken(blockStart: activeBlock?.start,
                                serverReset: serverDriven5h ? serverUsage?.fiveHour?.resetsAt : nil,
                                isActive: activeBlock != nil || serverDriven5h)
        let emotion = mascotEmotion
        defer { prevWindowToken = token; prevEmotion = emotion; didInitialEdgePass = true }

        guard didInitialEdgePass, let prev = prevWindowToken else { return }   // first pass: prime only

        // Fresh 5h window: became active from idle, or the window identity advanced while active.
        // On a plan with no 5-hour limit a local block rolling over frees no room, so only a session
        // starting from idle earns the burst there.
        let freshWindow = (token.isActive && !prev.isActive)
            || (token.isActive && prev.isActive && hasSessionLimit
                && (token.blockStart != prev.blockStart || token.serverReset != prev.serverReset))
        if freshWindow { pendingWeatherEvents.append(.confetti) }

        // Crossed into the danger zone (≥95%) from a calmer mood.
        //
        // Tested against the whole *region*, not against `.alarmed` alone. Adding `.exhausted` above
        // it put a second state in the danger zone, and an equality check would then miss the case it
        // most needs to catch: a big turn landing you at 100%+ jumps `.worried` → `.exhausted` without
        // ever being `.alarmed`, so the bolt would silently never fire.
        let danger: Set<MascotEmotion> = [.alarmed, .exhausted]
        if danger.contains(emotion), let p = prevEmotion, !danger.contains(p) {
            pendingWeatherEvents.append(.lightningStrike)
        }
    }

    // MARK: - Previews / snapshots

    /// Re-read only the statusline cache, leaving every aggregate as it is. The sample figures are
    /// hand-set over an empty `lastEntries`, so `recompute()` would rebuild them all as 0 — and its
    /// server calibration would back-solve budgets from that zero usage.
    public func reloadServerUsageForPreview() {
        serverUsage = useStatuslineData ? StatuslineUsageReader.read(path: statuslineCachePath) : nil
    }

    public func loadSampleForPreview() {
        let now = Date()
        today = Totals(workTokens: 142_000, totalTokens: 41_200_000, costUSD: 4.21)
        week = Totals(workTokens: 1_200_000, totalTokens: 300_000_000, costUSD: 38, weightedTokens: 1_650_000)
        allTime = Totals(workTokens: 14_000_000, totalTokens: 3_400_000_000, costUSD: 402)
        cycleStart = now.addingTimeInterval(-18 * 86_400)   // ~18 days into the cycle
        cycleReset = now.addingTimeInterval(12 * 86_400)    // ~12d until the cycle resets
        // 31 dates spanning that cycle, the last 12 still in the future (and so empty) — exactly
        // the shape the real aggregator produces. `cycle` is then summed FROM these rather than
        // written by hand, so sample data honours the same "bars add up to the headline" invariant
        // the dashboard claims.
        let cycleWork = (0..<31).map { i -> Int in
            guard i <= 18 else { return 0 }                     // future dates: nothing logged yet
            return i % 7 >= 5 ? 40_000 + i * 900 : 150_000 + i * 4_000   // weekends lighter
        }
        cycleDaily = cycleWork.enumerated().map { i, w in
            DayTotal(date: now.addingTimeInterval(Double(i - 18) * 86_400),
                     workTokens: w, totalTokens: w * 220, costUSD: Double(w) / 6800)
        }
        cycle = Totals(workTokens: cycleDaily.reduce(0) { $0 + $1.workTokens },
                       totalTokens: cycleDaily.reduce(0) { $0 + $1.totalTokens },
                       costUSD: cycleDaily.reduce(0) { $0 + $1.costUSD })
        // Split that same total across plausible projects; the last one absorbs the rounding
        // remainder so the list sums to `cycle` to the token, as the real one does.
        var remWork = cycle.workTokens, remTotal = cycle.totalTokens, remCost = cycle.costUSD
        // Generic names on purpose. These are shipped in every build and rendered into the README's
        // screenshots, so they must not be anyone's actual projects. "Data pipeline" keeps a space
        // and a capital, which is what `ProjectKey`'s lossy folder encoding mangles — worth keeping
        // one of those in the fixture.
        let shares: [(String, Double)] = [("/Users/you/my-app", 0.46),
                                          ("/Users/you/Desktop/notes-cli", 0.27),
                                          ("/Users/you/Desktop/Data pipeline", 0.18),
                                          ("/Users/you/scratch", 0.09)]
        cycleByProject = shares.enumerated().map { i, share in
            let isLast = i == shares.count - 1
            let w = isLast ? remWork : Int(Double(cycle.workTokens) * share.1)
            let t = isLast ? remTotal : Int(Double(cycle.totalTokens) * share.1)
            let c = isLast ? remCost : cycle.costUSD * share.1
            remWork -= w; remTotal -= t; remCost -= c
            return ProjectTotal(path: share.0, workTokens: w, totalTokens: t, costUSD: c)
        }
        // `ProjectBreakdownView` reads the LIFETIME split, not the cycle one, so without this the
        // sample rendered a card reading "no usage recorded yet" — an empty panel in every preview,
        // which is exactly the state a layout check can't learn anything from. ~4× the cycle, and one
        // extra project that predates it, so the "+N more" row has something to fold.
        allTimeByProject = (cycleByProject.map {
            ProjectTotal(path: $0.path, workTokens: $0.workTokens * 4,
                         totalTokens: $0.totalTokens * 4, costUSD: $0.costUSD * 4)
        } + [ProjectTotal(path: "/Users/you/Desktop/archive", workTokens: 2_100_000,
                          totalTokens: 402_000_000, costUSD: 61)])
            .sorted { $0.totalTokens > $1.totalTokens }
        monthlyPrice = 100; creditSpent = 13.47; creditLimit = 60; creditBalance = 5.60
        todayByModel = [
            ModelTotal(family: .fable,  workTokens: 22_000, totalTokens: 9_000_000,  costUSD: 2.80),
            ModelTotal(family: .opus,   workTokens: 41_000, totalTokens: 20_000_000, costUSD: 3.10),
            ModelTotal(family: .sonnet, workTokens: 77_000, totalTokens: 18_000_000, costUSD: 1.05),
            ModelTotal(family: .haiku,  workTokens: 10_000, totalTokens: 3_200_000,  costUSD: 0.06),
        ]
        activeBlock = UsageBlock(start: now.addingTimeInterval(-2 * 3600),
                                 actualStart: now.addingTimeInterval(-2 * 3600),
                                 lastActivity: now,
                                 workTokens: 1_240_000, totalTokens: 44_000_000, costUSD: 150,
                                 weightedTokens: 1_700_000)
        weekReset = now.addingTimeInterval(3 * 86_400 + 4 * 3600)   // ~3d 4h until weekly reset
        let work = [600_000, 900_000, 400_000, 1_100_000, 700_000, 1_300_000, 1_500_000]
        // A subagent slice, varied per day and zero on one of them. Neither weekday series has ever
        // carried one, so `SubagentPaceView` and `SubagentShareChart` both rendered as "no data" in
        // every preview — the two views hardest to check by reading the code were the two the sample
        // couldn't exercise.
        var side = [90_000, 135_000, 145_000, 260_000, 105_000, 190_000, 300_000]
        weekDaily = (0..<7).map { i in
            DayTotal(date: now.addingTimeInterval(Double(i - 6) * 86_400),
                     workTokens: work[i], totalTokens: work[i] * 200, costUSD: Double(work[i]) / 7000,
                     sidechainWorkTokens: side[i], sidechainTotalTokens: side[i] * 200)
        }
        // Unlike `weekDaily` above, this one's whole visible point is "always starts on Sunday" —
        // the same `i - 6` rolling-from-today trick would only actually land on Sunday when `now`
        // happens to be a Saturday, showing something like "Th Fr Sa Su Mo Tu We" any other day,
        // which would read as a bug in exactly the feature this is previewing.
        let cal = Calendar.current
        let todayMidnight = cal.startOfDay(for: now)
        let weekdayToday = cal.component(.weekday, from: todayMidnight)
        let calWeekStart = cal.date(byAdding: .day, value: -(weekdayToday - 1), to: todayMidnight)
            ?? todayMidnight
        // One day with no delegation at all, so a preview shows the "0%" state next to the "–" one —
        // they mean different things (ran turns but delegated none, versus nothing logged) and the
        // chart is the only place that distinction is visible. Placed three days off today so it can
        // never land on the current slot, which would render "Subagents today: 0" as the sample's
        // resting state; `weekdayToday` is 1-based, hence the -1.
        side[((weekdayToday - 1) + 3) % 7] = 0
        calendarWeekDaily = (0..<7).map { i in
            let d = cal.date(byAdding: .day, value: i, to: calWeekStart) ?? calWeekStart
            return DayTotal(date: d, workTokens: work[i], totalTokens: work[i] * 200,
                            costUSD: Double(work[i]) / 7000,
                            sidechainWorkTokens: side[i], sidechainTotalTokens: side[i] * 200)
        }
        calendarWeek = Totals(workTokens: work.reduce(0, +), totalTokens: work.reduce(0, +) * 200,
                              costUSD: Double(work.reduce(0, +)) / 7000)
        // The pace baselines read `allTimeDaily`, so without this both bars would render
        // "building daily average…" in every sample preview — the exact placeholder the switch to a
        // lifetime series exists to remove, showing up in the screenshots used to check it.
        // 35 days so the 30-day window is genuinely windowing rather than taking everything.
        //
        // A sidechain slice is included deliberately: the hand-built `weekDaily` above has never had
        // one, so `SubagentPaceView` has always read "building subagent average…" in previews and
        // its bar has never actually been exercised by a non-`CLAUDEPET_REAL` render.
        var sampleCal = Calendar(identifier: .gregorian)   // never bare `.current`: Buddhist here
        sampleCal.timeZone = .current
        let sampleMidnight = sampleCal.startOfDay(for: now)
        allTimeDaily = (0..<35).compactMap { i in
            // Oldest first. Weekends lighter, and a slow upward drift, so the rolling window sits
            // visibly above the older days rather than looking like flat noise.
            guard let d = sampleCal.date(byAdding: .day, value: i - 34, to: sampleMidnight) else { return nil }
            let weekday = sampleCal.component(.weekday, from: d)
            let light = weekday == 1 || weekday == 7
            // Scaled so today lands around two-thirds of a usual day. At the first values tried the
            // mean came out at 848.7k against a 900k Monday, which pinned the sample bar full and
            // coral — the "heavier than usual" state, shown as the default every preview. Fine as a
            // state, misleading as the resting one, since coral means "near a limit" everywhere else.
            let w = (light ? 400_000 : 1_350_000) + i * 15_000
            let s = i % 5 == 0 ? 0 : w / 6         // some days delegate nothing at all
            return DayTotal(date: d, workTokens: w, totalTokens: w * 200,
                            costUSD: Double(w) / 7000,
                            sidechainWorkTokens: s, sidechainTotalTokens: s * 200)
        }
        // A representative morning-peak day (~9–11am busiest) for the "Today by hour" sparkline.
        let hourWork = [0, 0, 0, 0, 0, 0, 500, 3_000, 8_000, 18_000, 22_000, 20_000,
                        12_000, 9_000, 11_000, 8_000, 6_000, 5_000, 4_000, 3_000, 1_500, 500, 0, 0]
        todayHourly = (0...23).map { h in
            HourTotal(hour: h, workTokens: hourWork[h], totalTokens: hourWork[h] * 200,
                      costUSD: Double(hourWork[h]) / 7000)
        }
        // A representative `/stats` cache, dated yesterday so the preview also exercises the "add
        // today's delta" path. Real per-model figures, so the shares are plausible.
        var g = Calendar(identifier: .gregorian)
        g.timeZone = .current
        let yesterday = g.date(byAdding: .day, value: -1, to: now) ?? now
        statsCache = StatsCache(
            models: [
                StatsModelTotal(model: "claude-opus-4-8", inputTokens: 22_078_886, outputTokens: 89_435_705,
                                cacheReadTokens: 19_088_345_916, cacheWriteTokens: 421_818_449),
                StatsModelTotal(model: "claude-sonnet-4-6", inputTokens: 87_802, outputTokens: 10_064_185,
                                cacheReadTokens: 944_789_056, cacheWriteTokens: 39_159_434),
                StatsModelTotal(model: "claude-opus-5", inputTokens: 134_000, outputTokens: 8_339_741,
                                cacheReadTokens: 12_000_000, cacheWriteTokens: 900_000),
                StatsModelTotal(model: "claude-fable-5", inputTokens: 905_133, outputTokens: 2_882_970,
                                cacheReadTokens: 790_424_067, cacheWriteTokens: 18_166_381),
                StatsModelTotal(model: "claude-haiku-4-5-20251001", inputTokens: 517_600, outputTokens: 1_931_406,
                                cacheReadTokens: 462_062_039, cacheWriteTokens: 40_672_724),
            ],
            lastComputedDay: g.dateComponents([.year, .month, .day], from: yesterday),
            totalSessions: 208,
            // The KPI tiles read these too. Without them the preview renders half a grid of dashes,
            // which is a worse thing to check a layout against than plausible figures.
            totalMessages: 125_137,
            activeDays: (0..<26).compactMap {
                g.date(byAdding: .day, value: -$0, to: yesterday)
                    .map { d in g.dateComponents([.year, .month, .day], from: d) }
            },
            hourCounts: [9: 14, 11: 24, 14: 31, 22: 13],
            firstSessionDate: g.date(byAdding: .day, value: -84, to: now),
            longestSession: StatsSession(duration: 5 * 86_400 + 4 * 3600, messageCount: 1_720,
                                         start: g.date(byAdding: .day, value: -40, to: now) ?? now),
            asOf: now)
        rebuildStats(now: now)
        lastUpdated = now
    }
}
