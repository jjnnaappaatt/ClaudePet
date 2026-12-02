import Testing
import Foundation
@testable import ClaudePetCore

/// The writer's three promises — atomic replace, skip a no-op write, rewrite for liveness — each
/// against a throwaway path and an injected clock, never the user's `~/.claude/claudepet`.
@Suite struct LiveSnapshotWriterTests {

    private let t0 = Date(timeIntervalSince1970: 1_795_176_420)

    /// Only the two clock fields follow `now`; the content is pinned to `t0`.
    private func snapshot(at now: Date, fraction: Double = 0.4, device: String? = nil,
                          cpu: Double? = nil) -> LiveSnapshot {
        let epoch = Int(t0.timeIntervalSince1970)
        let caption = LiveSnapshot.Caption(unit: .tokens, weighted: true, value: 1, budget: nil,
                                           remaining: nil, usedWork: 1, usedTotal: 2, usedUSD: 1,
                                           blockStartedAt: nil)
        let zero = LiveSnapshot.Amount(work: 0, total: 0, usd: 0)
        let fiveHour = LiveSnapshot.Gauge(fraction: fraction, resetsAt: epoch + 7200, source: .server,
                                          asOf: epoch - 60, caption: caption, limited: true)
        let weekly = LiveSnapshot.Gauge(fraction: 0.2, resetsAt: epoch + 86_400, source: .plan,
                                        asOf: nil, caption: caption, limited: true)
        return LiveSnapshot(
            version: LiveSnapshot.currentVersion, generatedAt: Int(now.timeIntervalSince1970),
            validUntil: Int(now.timeIntervalSince1970) + 3600,
            fiveHour: fiveHour, weekly: weekly,
            today: .init(workTokens: 1, totalTokens: 2, tokenBasis: .total,
                         countRepeatedLogLines: false, includeSubagents: true),
            cost: .init(todayUSD: 1, weekUSD: 2, cycleUSD: 3, cycleStart: nil, cycleResetsAt: nil),
            codex: [],
            mascot: .init(emotion: "content", ground: "lush", weather: "sunny",
                          grid: [[0]], sky: nil, palette: [:],
                          animation: LiveSnapshot.animation(emotion: .content, ground: .lush, weather: .sunny)),
            todayByModel: [],
            pace: .init(avgWork: 0, avgTotal: 0, avgUSD: 0, baselineDays: 30),
            periods: .init(week: zero, calendarWeek: zero, cycle: zero),
            days7: [], hours24: [],
            account: .init(plan: "—", monthlyPriceUSD: 0, creditSpentUSD: 0, creditLimitUSD: 0,
                           creditBalanceUSD: 0),
            subagents: .init(subWork: 0, subTotal: 0, avgSubWork: 0, avgSubTotal: 0, avgSubUSD: 0),
            cycleDaily: [],
            projects: .init(window: "cycle", rows: []),
            stats: nil, device: device, deviceTempC: device == nil ? nil : 60, deviceCPUPercent: cpu)
    }

    /// The thermal state is sampled on every tick, but only a change of state is a change of content:
    /// a steady Mac must not rewrite the file every 30 s, and a Mac that heats up must.
    @Test func rewritesWhenOnlyTheThermalStateChanges() {
        let url = target()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let w = LiveSnapshotWriter(url: url)
        #expect(w.publish(snapshot(at: t0, device: "fair"), now: t0))
        #expect(!w.publish(snapshot(at: t0.addingTimeInterval(30), device: "fair"), now: t0.addingTimeInterval(30)))
        #expect(w.publish(snapshot(at: t0.addingTimeInterval(60), device: "serious"), now: t0.addingTimeInterval(60)))
        #expect(w.writeCount == 2)
    }

    /// The header's CPU figure moves on most samples, and the owner chose to carry it anyway: a
    /// change to it alone is a write (ADR 0003), while an unchanged one still isn't.
    @Test func rewritesWhenOnlyTheCPUFigureChanges() {
        let url = target()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let w = LiveSnapshotWriter(url: url)
        let t30 = t0.addingTimeInterval(30), t60 = t0.addingTimeInterval(60)
        #expect(w.publish(snapshot(at: t0, device: "fair", cpu: 0.4), now: t0))
        #expect(!w.publish(snapshot(at: t30, device: "fair", cpu: 0.4), now: t30))
        #expect(w.publish(snapshot(at: t60, device: "fair", cpu: 0.7), now: t60))
        #expect(w.writeCount == 2)
    }

    /// A directory that doesn't exist yet, so the first write must create it.
    private func target() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("claudepet-writer-\(UUID().uuidString)/claudepet/live.json")
    }

    private func inode(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
    }

    @Test func createsTheDirectoryAndReplacesTheFileByRename() throws {
        let url = target()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let w = LiveSnapshotWriter(url: url)

        #expect(w.publish(snapshot(at: t0), now: t0))
        #expect(try JSONDecoder().decode(LiveSnapshot.self, from: Data(contentsOf: url)) == snapshot(at: t0))
        let first = inode(url)

        #expect(w.publish(snapshot(at: t0, fraction: 0.5), now: t0.addingTimeInterval(30)))
        // A new inode is the mark of temp-file-then-rename: an in-place write keeps the old one,
        // and a reader could catch it half-written.
        #expect(inode(url) != first)
        // Nothing left behind but the file itself.
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(left == ["live.json"])
    }

    @Test func skipsAWriteThatChangesOnlyTheClockFields() throws {
        let url = target()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let w = LiveSnapshotWriter(url: url)
        #expect(w.publish(snapshot(at: t0), now: t0))
        let later = t0.addingTimeInterval(120)
        #expect(!w.publish(snapshot(at: later), now: later))
        #expect(w.writeCount == 1)
        #expect(try JSONDecoder().decode(LiveSnapshot.self, from: Data(contentsOf: url)).generatedAt
                == Int(t0.timeIntervalSince1970))
        // A real change goes straight through, liveness interval or not.
        #expect(w.publish(snapshot(at: later, fraction: 0.41), now: later))
    }

    @Test func rewritesUnchangedContentEveryFiveMinutesForLiveness() throws {
        let url = target()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
        let w = LiveSnapshotWriter(url: url)
        #expect(w.publish(snapshot(at: t0), now: t0))
        let almost = t0.addingTimeInterval(LiveSnapshotWriter.livenessInterval - 1)
        #expect(!w.publish(snapshot(at: almost), now: almost))
        let due = t0.addingTimeInterval(LiveSnapshotWriter.livenessInterval)
        #expect(w.publish(snapshot(at: due), now: due))
        #expect(try JSONDecoder().decode(LiveSnapshot.self, from: Data(contentsOf: url)).generatedAt
                == Int(due.timeIntervalSince1970))
    }

    /// No write→scan loop. The store scans on an FSEvents callback from `watchedRoots` (or the
    /// periodic full walk, which ignores content), and an idle tick recomputes only when a clock
    /// deadline passes or a `sideFileTriggerPaths` mtime moves. So the writer's real path, kept out
    /// of both, cannot start either — checked on the shipped paths alone, with no file written and
    /// no watcher running, so no other session on the machine can move the result.
    @MainActor
    @Test func theLivePathIsOutsideEveryScanAndRecomputeTrigger() {
        func standardized(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        func isAtOrUnder(_ path: String, _ dir: String) -> Bool {
            let d = standardized(dir)
            return path == d || path.hasPrefix(d.hasSuffix("/") ? d : d + "/")
        }
        let live = standardized(LiveSnapshotWriter.standardURL.path)

        #expect(!MetricsStore.watchedRoots.isEmpty)
        for root in MetricsStore.watchedRoots {
            #expect(!isAtOrUnder(live, root.path), "live.json sits under the FSEvents root \(root.path)")
        }

        // A store on its shipped defaults — not `TestSupport.store`, which swaps the side paths for
        // throwaway ones. Only the path strings are read; nothing is scanned or stat'd.
        let name = "claudepet-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = MetricsStore(defaults: d)
        #expect(s.sideFileTriggerPaths.count >= 3)
        for p in s.sideFileTriggerPaths {
            #expect(!isAtOrUnder(live, p), "live.json is a side file the tick stamps: \(p)")
        }
    }

    /// The store side of liveness: an idle tick recomputes nothing but still reaches the writer,
    /// or ten quiet minutes would make a running ClaudePet look dead.
    @MainActor
    @Test func everyTickReachesTheTickObserversEvenWhenNothingRecomputes() {
        let name = "claudepet-test-\(UUID().uuidString)"
        let s = TestSupport.store(defaults: UserDefaults(suiteName: name)!)
        s.ingestForTesting([])
        var ticks = 0, recomputes = 0
        s.onTick.append { ticks += 1 }
        s.onRecompute.append { recomputes += 1 }
        let now = s.lastUpdated ?? Date()
        s.tick(now: now)
        s.tick(now: now)
        #expect(ticks == 2)
        #expect(recomputes == 0)
    }
}
