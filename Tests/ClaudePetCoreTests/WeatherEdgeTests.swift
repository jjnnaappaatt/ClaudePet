import Testing
import Foundation
@testable import ClaudePetCore

/// One-shot weather events (confetti on a fresh 5h window, lightning on crossing into the danger
/// zone) must fire exactly once per transition — never on first load, never repeatedly.
@MainActor
@Suite struct WeatherEdgeTests {

    private func freshStore() -> MetricsStore {
        let name = "weather-edge-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = TestSupport.store(defaults: d)
        s.useStatuslineData = false
        return s
    }

    /// Writes/overwrites a statusline-cache fixture with a *pinned* reset time, so two writes with
    /// the same `reset` keep the window identity stable (only utilization changes).
    @discardableResult
    private func writeCache(to path: String? = nil, fiveHour: Double, sevenDay: Double,
                            reset: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let r = f.string(from: reset)
        let json = """
        {"five_hour":{"utilization":\(fiveHour),"resets_at":"\(r)"},
         "seven_day":{"utilization":\(sevenDay),"resets_at":"\(r)"}}
        """
        let p = path ?? (NSTemporaryDirectory() + "weather-edge-\(UUID().uuidString).json")
        try! json.write(toFile: p, atomically: true, encoding: .utf8)
        return p
    }

    private func futureReset(hours: Double = 2) -> Date { Date().addingTimeInterval(hours * 3600) }

    @Test func firstLoadFiresNoEvents() {
        let s = freshStore()
        let reset = futureReset()
        s.statuslineCachePath = writeCache(fiveHour: 99, sevenDay: 99, reset: reset)
        s.useStatuslineData = true
        defer { try? FileManager.default.removeItem(atPath: s.statuslineCachePath) }
        s.recompute()                                  // prime only
        #expect(s.consumeWeatherEvents().isEmpty)      // no startup confetti/lightning
    }

    @Test func freshLocalWindowFiresConfettiOnce() {
        let s = freshStore()
        s.recompute()                                  // prime: idle, no active block
        #expect(s.consumeWeatherEvents().isEmpty)

        s.ingestForTesting([TestSupport.entry(at: Date(), input: 600, output: 400)])
        #expect(s.activeBlock != nil)                  // a window is now active
        #expect(s.consumeWeatherEvents() == [.confetti])

        s.recompute()                                  // same window → no refire
        #expect(s.consumeWeatherEvents().isEmpty)
    }

    /// On a plan with no 5-hour limit (Ultra) a local block rolling over while you keep working frees
    /// no room, so it throws no confetti; the same rollover on a plan with one still does. The store
    /// sits inside block A, then a turn 5.3h after A's start opens block B.
    @Test func blockRolloverThrowsConfettiOnlyWithASessionLimit() {
        let now = Date()
        let a = TestSupport.entry(at: now.addingTimeInterval(-5.4 * 3600), input: 600, output: 400)
        let b = TestSupport.entry(at: now.addingTimeInterval(-0.1 * 3600), input: 600, output: 400)
        func events(_ account: AccountInfo) -> [WeatherEvent] {
            let s = freshStore()
            s.account = account
            s.ingestForTesting([a])                    // prime: A has ended by `now`, so idle
            s.recompute(now: now.addingTimeInterval(-0.5 * 3600))   // inside A
            #expect(s.activeBlock?.start == a.timestamp)
            _ = s.consumeWeatherEvents()               // idle → active: confetti on any plan
            s.ingestForTesting([a, b])                 // B opens while A was active
            #expect(s.activeBlock?.start == b.timestamp)
            return s.consumeWeatherEvents()
        }
        #expect(events(.unknown) == [.confetti])
        let ultra = AccountInfo(plan: AccountPlan.plan(forTier: "default_claude_max_20x",
                                                       planDisplayName: "Ultra"),
                                subscriptionStart: nil)
        #expect(events(ultra).isEmpty)
    }

    @Test func serverWindowRollFiresConfetti() {
        let s = freshStore()
        s.useStatuslineData = true
        let path = NSTemporaryDirectory() + "weather-roll-\(UUID().uuidString).json"
        s.statuslineCachePath = path
        defer { try? FileManager.default.removeItem(atPath: path) }

        writeCache(to: path, fiveHour: 40, sevenDay: 0, reset: futureReset(hours: 2))
        s.recompute()                                  // prime
        #expect(s.consumeWeatherEvents().isEmpty)

        writeCache(to: path, fiveHour: 40, sevenDay: 0, reset: futureReset(hours: 3))   // window rolled
        s.recompute()
        #expect(s.consumeWeatherEvents() == [.confetti])
    }

    @Test func crossingIntoAlarmedFiresLightningOnce() {
        let s = freshStore()
        s.useStatuslineData = true
        let path = NSTemporaryDirectory() + "weather-alarm-\(UUID().uuidString).json"
        s.statuslineCachePath = path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let reset = futureReset()                       // pinned → same window throughout

        writeCache(to: path, fiveHour: 90, sevenDay: 0, reset: reset)
        s.recompute()                                   // prime: worried
        #expect(s.mascotEmotion == .worried)
        #expect(s.consumeWeatherEvents().isEmpty)

        writeCache(to: path, fiveHour: 99, sevenDay: 0, reset: reset)
        s.recompute()                                   // → alarmed
        #expect(s.mascotEmotion == .alarmed)
        #expect(s.consumeWeatherEvents() == [.lightningStrike])

        writeCache(to: path, fiveHour: 99, sevenDay: 0, reset: reset)
        s.recompute()                                   // stays alarmed → no refire
        #expect(s.consumeWeatherEvents().isEmpty)
    }

    @Test func freshWindowThatLandsAlarmedFiresBoth() {
        let s = freshStore()
        s.recompute()                                   // prime: idle
        #expect(s.consumeWeatherEvents().isEmpty)

        let path = NSTemporaryDirectory() + "weather-both-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        writeCache(to: path, fiveHour: 99, sevenDay: 0, reset: futureReset())
        s.statuslineCachePath = path
        s.useStatuslineData = true
        s.recompute()                                   // idle → active AND alarmed at once
        #expect(s.consumeWeatherEvents() == [.confetti, .lightningStrike])
    }
    /// The bolt must fire on entering the danger zone, not on becoming exactly `.alarmed`. A single
    /// large turn can take you from `.worried` straight to `.exhausted` (100%+), skipping `.alarmed`
    /// entirely — an equality check silently never fired for the worst case of all.
    @Test func lightningFiresWhenJumpingStraightPastAlarmed() {
        let s = freshStore()
        let path = NSTemporaryDirectory() + "weather-jump-\(UUID().uuidString).json"
        s.statuslineCachePath = path
        s.useStatuslineData = true
        defer { try? FileManager.default.removeItem(atPath: path) }
        let reset = Date().addingTimeInterval(2 * 3600)

        writeCache(to: path, fiveHour: 90, sevenDay: 0, reset: reset)
        s.recompute()                                   // prime: worried, below the zone
        #expect(s.mascotEmotion == .worried)
        _ = s.consumeWeatherEvents()

        writeCache(to: path, fiveHour: 100, sevenDay: 0, reset: reset)
        s.recompute()                                   // → exhausted, never passing through alarmed
        #expect(s.mascotEmotion == .exhausted)
        #expect(s.consumeWeatherEvents() == [.lightningStrike])

        writeCache(to: path, fiveHour: 100, sevenDay: 0, reset: reset)
        s.recompute()                                   // still in the zone → no refire
        #expect(s.consumeWeatherEvents().isEmpty)
    }

}
