import Testing
import Foundation
@testable import ClaudePetCore

/// A fit is a fit whatever the Budget source picker says. Switching Auto off to Custom keeps the
/// fitted budget in the same stored fields and divides by it unchanged, so the gauge is still
/// reading Claude's back-solved cap — and live.json and the basis sentence must say `fitted`, not
/// `custom`. These use only API that predates the hand-edit rule, so they run against the old code.
@MainActor
@Suite struct FittedUnderCustomTests {

    private func freshDefaults() -> UserDefaults {
        let name = "claudepet-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// One entry, now: the active block and the current week both hold exactly 1000 work tokens.
    private let oneThousandNow = [TestSupport.entry(at: Date(), model: "claude-sonnet-4-6",
                                                    input: 600, output: 400)]

    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    private func writeCache(fiveHour: Double, sevenDay: Double) -> String {
        let five = iso(Date().addingTimeInterval(2 * 3600))
        let seven = iso(Date().addingTimeInterval(2 * 3600))
        let path = NSTemporaryDirectory() + "csl-custom-\(UUID().uuidString).json"
        try! """
        {"five_hour":{"utilization":\(fiveHour),"resets_at":"\(five)"},
         "seven_day":{"utilization":\(sevenDay),"resets_at":"\(seven)"}}
        """.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    private func store(_ defaults: UserDefaults) -> MetricsStore {
        let s = TestSupport.store(defaults: defaults)
        s.weightTokensByModel = false          // weighted == work, so the arithmetic is visible
        return s
    }

    private func estimates(_ s: MetricsStore, now: Date = Date()) -> (GaugeSource, GaugeSource) {
        (s.estimateSource(.block, unit: .tokens, now: now), s.estimateSource(.weekly, unit: .tokens, now: now))
    }

    /// The Calibrate sheet, with Budget source on Custom.
    @Test func anUntouchedSheetFitUnderCustomIsFitted() {
        let s = store(freshDefaults())
        s.budgetSource = .custom
        s.ingestForTesting(oneThousandNow)
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))

        let now = Date()
        let snap = s.liveSnapshot(now: now)
        #expect((snap.fiveHour.source, snap.weekly.source) == (.fitted, .fitted))
        #expect(s.budgetBasisDescription(for: .block).contains("calibrated"))
        #expect(s.budgetBasisDescription(for: .weekly).contains("calibrated"))
        // Only the name moved: the gauge divides by the very same fitted fields.
        #expect(s.blockBudget(unit: .tokens, now: now) == 2500)    // 1000 / 0.40
        #expect(s.weeklyBudget(unit: .tokens, now: now) == 5000)   // 1000 / 0.20
    }

    /// The statusline fit, then the user switches Auto off to Custom: the fit is still untouched.
    @Test func anUntouchedServerFitStaysFittedWhenAutoIsSwitchedOff() {
        let path = writeCache(fiveHour: 50, sevenDay: 25)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let s = store(freshDefaults())
        s.statuslineCachePath = path
        s.ingestForTesting(oneThousandNow)
        #expect(s.tokenBudget == 2000)          // fitted in Auto: 1000 / 0.50
        #expect(estimates(s) == (.fitted, .fitted))

        s.budgetSource = .custom
        #expect(estimates(s) == (.fitted, .fitted))
        #expect(s.blockBudget(unit: .tokens) == 2000)
        #expect(s.weeklyBudget(unit: .tokens) == 4000)
    }

    /// Loading saved prefs is not an edit: a Custom fit comes back from disk still `fitted`.
    @Test func aCustomFitIsStillFittedAfterARelaunch() {
        let defaults = freshDefaults()
        let a = store(defaults)
        a.budgetSource = .custom
        a.ingestForTesting(oneThousandNow)
        #expect(a.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))

        let b = store(defaults)
        #expect(estimates(b) == (.fitted, .fitted))
        #expect(b.tokenBudget == 2500)
    }

    /// Plan divides by the plan's figures, never the stored fields, so a fit left in them is not
    /// what that gauge reads and must not be named.
    @Test func planIgnoresAFitInTheStoredFields() {
        let s = store(freshDefaults())
        s.budgetSource = .custom
        s.ingestForTesting(oneThousandNow)
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))
        s.budgetSource = .plan
        #expect(estimates(s) == (.plan, .plan))
    }

    /// An expired fit under Custom is just the number in the field.
    @Test func anExpiredFitUnderCustomIsCustom() {
        let s = store(freshDefaults())
        s.budgetSource = .custom
        s.lastCalibratedAt = Date().addingTimeInterval(-15 * 86_400)
        s.weeklyCalibratedAt = Date().addingTimeInterval(-15 * 86_400)
        #expect(estimates(s) == (.custom, .custom))
        #expect(s.budgetBasisDescription(for: .block) == "your custom budget")
    }
}
