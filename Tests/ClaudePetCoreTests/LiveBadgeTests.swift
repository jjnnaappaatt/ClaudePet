import Testing
import Foundation
@testable import ClaudePetCore

/// The gauges' live badge must show the cache's age once it is old enough to lag Claude's own
/// figure, and keep showing it (as stale) after the gauge falls back to the estimate — a stale
/// cache used to wear a plain "live" badge for up to 30 minutes.
@MainActor
@Suite struct LiveBadgeTests {
    /// Pinned clock: the cache's mtime is `written`, every reading is taken relative to it.
    private let written = Date(timeIntervalSince1970: 1_800_000_000)

    private func store(cacheAge: TimeInterval?) -> (MetricsStore, String) {
        let name = "live-badge-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = TestSupport.store(defaults: d)
        let path = NSTemporaryDirectory() + "live-badge-\(UUID().uuidString).json"
        if cacheAge != nil {
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let reset = f.string(from: written.addingTimeInterval(4 * 3600))
            try! """
            {"five_hour":{"utilization":7,"resets_at":"\(reset)"},
             "seven_day":{"utilization":26,"resets_at":"\(reset)"}}
            """.write(toFile: path, atomically: true, encoding: .utf8)
            try! FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: path)
        }
        s.statuslineCachePath = path
        s.useStatuslineData = true
        return (s, path)
    }

    private func badge(age: TimeInterval?) -> MetricsStore.LiveBadge {
        let (s, path) = store(cacheAge: age)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let now = written.addingTimeInterval(age ?? 0)
        s.reconnectLiveUsage(now: now)
        return s.liveBadge(serverDriven: s.serverLimit(.block, now: now) != nil, now: now)
    }

    @Test func freshCacheIsPlainLive() {
        #expect(badge(age: 60) == .live)
    }

    @Test func agingCacheShowsItsAgeAndStillDrives() {
        #expect(badge(age: 20 * 60) == .aging(age: "20m ago"))
    }

    @Test func cachePastCutoffIsStaleWithAge() {
        #expect(badge(age: 2 * 3600) == .stale(age: "2h ago"))
    }

    @Test func noCacheFileShowsNothing() {
        #expect(badge(age: nil) == MetricsStore.LiveBadge.none)
    }

    @Test func liveDataOffShowsNothing() {
        let (s, path) = store(cacheAge: 60)
        defer { try? FileManager.default.removeItem(atPath: path) }
        s.useStatuslineData = false
        s.reconnectLiveUsage(now: written.addingTimeInterval(60))
        #expect(s.liveBadge(serverDriven: false, now: written.addingTimeInterval(60)) == .none)
    }

    @Test func reconnectReportsWhetherAGaugeIsDriven() {
        let (s, path) = store(cacheAge: 60)
        defer { try? FileManager.default.removeItem(atPath: path) }
        #expect(s.reconnectLiveUsage(now: written.addingTimeInterval(60)))
        #expect(!s.reconnectLiveUsage(now: written.addingTimeInterval(2 * 3600)))
    }
}
