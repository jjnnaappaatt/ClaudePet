import Testing
import Foundation
@testable import ClaudePetCore

/// The plan's name comes from Claude's own `planDisplayName` when `~/.claude.json` has one, and a
/// plan without a 5-hour limit (Ultra) draws no 5h gauge. Ultra shares `default_claude_max_20x`
/// with Max 20×, so the tier alone showed "Max 20×" and a session gauge against a cap that doesn't
/// exist. The name yields to the tier only when the tier names another plan: a stale "Ultra" left
/// beside the tier a downgrade wrote.
@MainActor
@Suite struct PlanLimitTests {

    // MARK: - Reading the plan from ~/.claude.json

    /// A throwaway home holding only a `.claude.json` with these `oauthAccount` fields.
    private func home(_ oauth: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claudepet-plan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["oauthAccount": oauth])
        try data.write(to: dir.appendingPathComponent(".claude.json"))
        return dir
    }

    @Test func ultraIsNamedByClaudeAndHasNoSessionLimit() throws {
        let dir = try home(["planDisplayName": "Ultra",
                            "organizationRateLimitTier": "default_claude_max_20x"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = AccountInfo.detect(homeURL: dir).plan
        #expect(plan.displayName == "Ultra")
        #expect(plan.hasSessionLimit == false)
        // Nothing local states Ultra's price or caps, so those stay the tier's.
        let tier = AccountPlan.plan(forTier: "default_claude_max_20x")
        #expect(plan.tier == tier.tier)
        #expect(plan.monthlyPrice == tier.monthlyPrice)
        #expect(plan.tokenBudget == tier.tokenBudget && plan.weeklyTokenBudget == tier.weeklyTokenBudget)
    }

    @Test func withoutPlanDisplayNameTheTierNamesThePlan() throws {
        for (tier, name) in [("default_claude_max_20x", "Max 20×"), ("default_claude_max_5x", "Max 5×"),
                             ("claude_pro", "Pro")] {
            let dir = try home(["organizationRateLimitTier": tier])
            defer { try? FileManager.default.removeItem(at: dir) }
            let plan = AccountInfo.detect(homeURL: dir).plan
            #expect(plan.displayName == name)
            #expect(plan.hasSessionLimit)
        }
    }

    /// Claude's name can be less specific than the tier's ("Max" on a 20× tier): keep the tier's.
    @Test func aLessSpecificClaudeNameKeepsTheTierName() {
        let max = AccountPlan.plan(forTier: "default_claude_max_20x", planDisplayName: "Max")
        #expect(max.displayName == "Max 20×")
        #expect(max.hasSessionLimit)
        let blank = AccountPlan.plan(forTier: "default_claude_max_5x", planDisplayName: "  ")
        #expect(blank == AccountPlan.plan(forTier: "default_claude_max_5x"))
    }

    /// A downgrade from Ultra leaves the stale name beside the new tier (measured 2026-12-02:
    /// "Ultra" with `default_claude_max_5x`). The tier wins, with its own name and session limit.
    @Test func aPlanNameThatContradictsItsTierYieldsToTheTier() throws {
        let dir = try home(["planDisplayName": "Ultra",
                            "organizationRateLimitTier": "default_claude_max_5x"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let plan = AccountInfo.detect(homeURL: dir).plan
        #expect(plan == AccountPlan.plan(forTier: "default_claude_max_5x"))
        #expect(plan.displayName == "Max 5×")
        #expect(plan.hasSessionLimit)
        for tier in ["claude_pro", "default_claude_max", "claude_free"] {
            let p = AccountPlan.plan(forTier: tier, planDisplayName: "ultra")
            #expect(p == AccountPlan.plan(forTier: tier))
        }
    }

    /// The guard only rejects a contradiction by a tier that names another plan: Ultra on its own
    /// tier, with no tier, or on a tier this code doesn't recognise still reads as Ultra; a name
    /// outside the table is taken as it is on any tier.
    @Test func aPlanNameConsistentWithItsTierStillNamesThePlan() {
        let ultra = AccountPlan.plan(forTier: "default_claude_max_20x", planDisplayName: "Ultra")
        #expect(ultra.displayName == "Ultra" && !ultra.hasSessionLimit)
        let noTier = AccountPlan.plan(forTier: "", planDisplayName: "Ultra")
        #expect(noTier.displayName == "Ultra" && !noTier.hasSessionLimit)
        let newTier = AccountPlan.plan(forTier: "default_claude_ultra", planDisplayName: "Ultra")
        #expect(newTier.displayName == "Ultra" && !newTier.hasSessionLimit)
        let max = AccountPlan.plan(forTier: "default_claude_max_20x", planDisplayName: "Max")
        #expect(max.displayName == "Max 20×" && max.hasSessionLimit)
        let other = AccountPlan.plan(forTier: "default_claude_max_5x", planDisplayName: "Team Premium")
        #expect(other.displayName == "Team Premium" && other.hasSessionLimit)
    }

    // MARK: - The store

    private static let ultra = AccountInfo(
        plan: AccountPlan.plan(forTier: "default_claude_max_20x", planDisplayName: "Ultra"),
        subscriptionStart: nil)

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// The statusline cache as Ultra writes it: `five_hour` null, `seven_day` set. Pass `fiveHour`
    /// to add a usable 5h window too.
    private func cache(now: Date, sevenDay: Double, fiveHour: Double? = nil) -> String {
        let reset = iso(now.addingTimeInterval(3 * 86_400))
        let five = fiveHour.map { #"{"utilization":\#($0),"resets_at":"\#(iso(now.addingTimeInterval(7200)))"}"# }
            ?? "null"
        let json = #"{"five_hour":\#(five),"seven_day":{"utilization":\#(sevenDay),"resets_at":"\#(reset)"}}"#
        let path = NSTemporaryDirectory() + "claudepet-plan-cache-\(UUID().uuidString).json"
        try! json.write(toFile: path, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-60)],
                                               ofItemAtPath: path)
        return path
    }

    /// A session five minutes old, light enough that the 5h estimate is near empty, and a weekly
    /// limit that is nearly spent.
    private func store(account: AccountInfo, cache: String, now: Date) -> MetricsStore {
        let name = "claudepet-plan-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        let s = TestSupport.store(defaults: d)
        s.calendar = TestSupport.utc
        s.account = account
        s.statuslineCachePath = cache
        s.ingestForTesting([TestSupport.entry(at: now.addingTimeInterval(-300), model: "claude-sonnet-4-6",
                                              input: 1_000, output: 500)])
        s.recompute(now: now)
        return s
    }

    @Test func ultraHasNoSessionLimitAndThePetReadsTheWeek() {
        let now = Date()
        let path = cache(now: now, sevenDay: 97)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let ultra = store(account: Self.ultra, cache: path, now: now)
        #expect(ultra.hasSessionLimit(now: now) == false)
        #expect(ultra.mascotEmotion(now: now) == .alarmed, "the only limit is 97% spent")

        // The same usage on a plan with a 5h limit keeps the face on the session, as before.
        let other = store(account: .unknown, cache: path, now: now)
        #expect(other.hasSessionLimit(now: now))
        #expect(other.mascotEmotion(now: now) == .celebrating)
    }

    /// The plan is a fallback, not a veto: if Claude ever reports a usable 5h window, it's real.
    @Test func aLive5hReadingOverridesThePlan() {
        let now = Date()
        let path = cache(now: now, sevenDay: 10, fiveHour: 40)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let s = store(account: Self.ultra, cache: path, now: now)
        #expect(s.hasSessionLimit(now: now))
        #expect(s.mascotEmotion(now: now) == .content, "40% of the session, not 10% of the week")
    }

    @Test func liveSnapshotMarksTheMissing5hLimit() throws {
        let now = Date()
        let path = cache(now: now, sevenDay: 44)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let snap = store(account: Self.ultra, cache: path, now: now).liveSnapshot(now: now)
        #expect(snap.fiveHour.limited == false)
        #expect(snap.weekly.limited)
        #expect(snap.weekly.source == .server && snap.weekly.fraction == 0.44)
        #expect(snap.account.plan == "Ultra")
        let five = try #require((try JSONSerialization.jsonObject(with: snap.encoded())
            as? [String: Any])?["fiveHour"] as? [String: Any])
        #expect(five["limited"] as? Bool == false)

        let other = store(account: .unknown, cache: path, now: now).liveSnapshot(now: now)
        #expect(other.fiveHour.limited && other.weekly.limited)
    }
}
