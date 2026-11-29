import Foundation

/// Where a gauge's fraction comes from, in the order the gauge resolves it. Only `server` is
/// Claude's real %; every other source is a local estimate over a denominator ClaudePet chose.
public enum GaugeSource: String, Codable, Sendable, CaseIterable {
    case server, fitted, anchor, plan, custom
}

/// The **live snapshot**: what the widget shows, published to `~/.claude/claudepet/live.json` for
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

    public struct Gauge: Codable, Equatable, Sendable {
        public var fraction: Double
        public var resetsAt: Int?
        public var source: GaugeSource
        /// When Claude reported this % (the statusline cache's mtime); null unless `source` is server.
        public var asOf: Int?

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(fraction, forKey: .fraction)
            try c.encode(resetsAt, forKey: .resetsAt)
            try c.encode(source, forKey: .source)
            try c.encode(asOf, forKey: .asOf)
        }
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

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(emotion, forKey: .emotion)
            try c.encode(ground, forKey: .ground)
            try c.encode(weather, forKey: .weather)
            try c.encode(grid, forKey: .grid)
            try c.encode(sky, forKey: .sky)
            try c.encode(palette, forKey: .palette)
        }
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

    /// The widget's pet over its ground on one lattice: the pet wins, though by construction they
    /// never share a cell (the pet ends at row 11, the ground owns 11 and below on empty cells).
    public static func grid(emotion: MascotEmotion, ground: GroundCondition) -> [[UInt8]] {
        let pet = MascotArt.face(emotion)
        let soil = GroundArt.matrix(for: ground)
        return zip(pet, soil).map { p, g in zip(p, g).map { $0 != 0 ? $0 : $1 } }
    }
}

private func epoch(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded(.down)) }

extension MetricsStore {
    /// The snapshot of this store at `now`. Every gauge figure goes through the same `now`-taking
    /// resolution the widget's own getters wrap, so a pinned clock pins the whole file.
    public func liveSnapshot(now: Date) -> LiveSnapshot {
        func gauge(_ w: GaugeWindow) -> LiveSnapshot.Gauge {
            let source = gaugeSource(w, unit: budgetUnit, now: now)
            return .init(fraction: gaugeFraction(w, unit: budgetUnit, now: now),
                         resetsAt: resetDate(w, now: now).map(epoch),
                         source: source,
                         asOf: source == .server ? serverUsage.map { epoch($0.asOf) } : nil)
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
                              MascotPalette.hex.map { (String($0.key), $0.value) })))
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
