import Testing
import Foundation
@testable import ClaudePetCore

@Suite struct CodexAppServerTests {
    private let now = Date(timeIntervalSince1970: 1_797_300_000)

    /// The reply captured from a real `codex app-server` 0.177.4 on 2026-12-15, trimmed.
    private let reply = #"""
    {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1797334368},"secondary":{"usedPercent":19,"windowDurationMins":10080,"resetsAt":1797710454}}}}
    """#

    @Test func parsesBothWindowsShortFirstStampedWithTheFetchTime() throws {
        let limits = try #require(CodexAppServerReader.parse(responseLine: Data(reply.utf8), recordedAt: now))
        #expect(limits.map(\.windowMinutes) == [300, 10080])
        #expect(limits.map(\.utilization) == [100, 19])
        #expect(limits[0].resetsAt == Date(timeIntervalSince1970: 1_797_334_368))
        #expect(limits.allSatisfy { $0.recordedAt == now && $0.tokensUsed == nil })
    }

    @Test func ignoresOtherMessagesAndIncompleteWindows() {
        let init1 = #"{"id":1,"result":{"userAgent":"x"}}"#
        let noResets = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":5,"windowDurationMins":300}}}}"#
        let note = #"{"method":"account/rateLimits/updated","params":{}}"#
        for line in [init1, noResets, note, "not json"] {
            #expect(CodexAppServerReader.parse(responseLine: Data(line.utf8), recordedAt: now) == nil)
        }
    }

    @Test func mergeKeepsLivePercentAndBorrowsTheRolloutTokenCount() throws {
        let live = try #require(CodexAppServerReader.parse(responseLine: Data(reply.utf8), recordedAt: now))
        let stale = CodexLimit(windowMinutes: 300, utilization: 88,
                               resetsAt: live[0].resetsAt.addingTimeInterval(30),
                               recordedAt: now.addingTimeInterval(-900), tokensUsed: 772_000)
        let otherWindow = CodexLimit(windowMinutes: 10080, utilization: 17,
                                     resetsAt: live[1].resetsAt.addingTimeInterval(86_400),
                                     recordedAt: now, tokensUsed: 830_000)
        let merged = CodexAppServerReader.merge(live: live, rollouts: [stale, otherWindow])
        #expect(merged[0].utilization == 100)
        #expect(merged[0].tokensUsed == 772_000)
        #expect(merged[1].utilization == 19)
        #expect(merged[1].tokensUsed == nil)   // a different window's count is not this one's
    }

    @MainActor @Test func offByDefaultAndPersistsByPresence() {
        let suite = "cas-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let store = TestSupport.store(defaults: d)
        #expect(store.codexLiveEnabled == false)
        store.codexLiveEnabled = true
        store.saveConfigAndRecompute()
        let reloaded = TestSupport.store(defaults: d)
        reloaded.loadConfig()
        #expect(reloaded.codexLiveEnabled)
    }
}
