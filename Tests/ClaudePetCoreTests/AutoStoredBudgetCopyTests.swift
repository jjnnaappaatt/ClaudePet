import Testing
import Foundation
@testable import ClaudePetCore

/// "Custom" in copy a user reads means a number they typed. Under Auto a typed edit drops the stamp
/// and falls to anchor or plan, so an Auto gauge reading `custom` is a stamp no fit vouches for in
/// the unit shown — and its basis sentence called it "your custom budget" though nothing was typed.
/// Only the words move: the source, the figures and live.json stay as they were.
@MainActor
@Suite struct AutoStoredBudgetCopyTests {

    private static let neutral = "a stored budget"
    private static let typed = "your custom budget"

    private func freshDefaults() -> UserDefaults {
        let name = "claudepet-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// One entry at `now`: the active block and the current week both hold exactly 1000 work tokens.
    private func oneThousand(at now: Date) -> [UsageEntry] {
        [TestSupport.entry(at: now, model: "claude-sonnet-4-6", input: 600, output: 400)]
    }

    private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    /// Prefs from before the fit units were recorded, holding a Calibrate-sheet fit at 40% / 20%
    /// (budgets 2500 / 5000) an hour old. The prefs don't say which unit was on screen, so it
    /// vouches for neither.
    private func legacySheetFitStore(auto: Bool, now: Date) -> MetricsStore {
        let d = freshDefaults()
        let stamp = now.timeIntervalSince1970 - 3600
        d.set(auto, forKey: "autoPeakBudget")
        d.set(false, forKey: "autoBudgetFromPlan")
        d.set(stamp, forKey: "lastCalibratedAt")
        d.set(stamp, forKey: "weeklyCalibratedAt")
        d.set(false, forKey: "calibrationWasAutomatic")
        d.set(2500, forKey: "tokenBudget")
        d.set(5000, forKey: "weeklyTokenBudget")
        d.set(40.0, forKey: "blockFitPercent")
        d.set(20.0, forKey: "weeklyFitPercent")
        let s = TestSupport.store(defaults: d)
        s.weightTokensByModel = false
        s.ingestForTesting(oneThousand(at: now))
        return s
    }

    private func sheetFitStore(_ source: MetricsStore.BudgetSource, weeklyPct: Double,
                               now: Date) -> MetricsStore {
        let s = TestSupport.store(defaults: freshDefaults())
        s.weightTokensByModel = false
        s.budgetSource = source
        s.ingestForTesting(oneThousand(at: now))
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: weeklyPct, unit: .tokens, now: now))
        return s
    }

    // MARK: - Under Auto: neutral copy, same source and figures

    /// (a) A legacy sheet fit under Auto.
    @Test func aLegacySheetFitUnderAutoReadsAsAStoredBudget() {
        let now = Date()
        let s = legacySheetFitStore(auto: true, now: now)
        #expect(s.estimateSource(.block, unit: .tokens, now: now) == .custom)
        #expect(s.estimateSource(.weekly, unit: .tokens, now: now) == .custom)

        #expect(s.budgetBasisDescription(for: .block) == Self.neutral)
        #expect(s.budgetBasisDescription(for: .weekly) == Self.neutral)

        let snap = s.liveSnapshot(now: now)
        #expect(snap.fiveHour.source == .custom && snap.weekly.source == .custom)
        #expect(s.blockBudget(unit: .tokens, now: now) == 2500)
        #expect(s.weeklyBudget(unit: .tokens, now: now) == 5000)
        #expect(near(s.gaugeFraction(.block, unit: .tokens, now: now), 0.4))
        #expect(near(s.gaugeFraction(.weekly, unit: .tokens, now: now), 0.2))
    }

    /// (b) A sheet fit under Auto with the weekly % left blank: the 5h gauge is a fit, the weekly one
    /// only carries the stamp.
    @Test func aBlankWeeklyPercentUnderAutoReadsAsAStoredBudget() {
        let now = Date()
        let s = sheetFitStore(.auto, weeklyPct: 0, now: now)
        let weeklyField = Double(s.weeklyTokenBudget)
        #expect(s.estimateSource(.block, unit: .tokens, now: now) == .fitted)
        #expect(s.estimateSource(.weekly, unit: .tokens, now: now) == .custom)

        #expect(s.budgetBasisDescription(for: .block).contains("calibrated"))
        #expect(s.budgetBasisDescription(for: .weekly) == Self.neutral)

        let snap = s.liveSnapshot(now: now)
        #expect(snap.fiveHour.source == .fitted && snap.weekly.source == .custom)
        #expect(s.blockBudget(unit: .tokens, now: now) == 2500)          // 1000 / 0.40
        #expect(s.weeklyBudget(unit: .tokens, now: now) == weeklyField)
    }

    /// (c) A sheet fit in Tokens under Auto, then shown in US$: neither $ field is a fit.
    @Test func aTokensFitShownInDollarsUnderAutoReadsAsAStoredBudget() {
        let now = Date()
        let s = sheetFitStore(.auto, weeklyPct: 20, now: now)
        s.budgetUnit = .usd
        #expect(s.estimateSource(.block, unit: .usd, now: now) == .custom)
        #expect(s.estimateSource(.weekly, unit: .usd, now: now) == .custom)

        #expect(s.budgetBasisDescription(for: .block) == Self.neutral)
        #expect(s.budgetBasisDescription(for: .weekly) == Self.neutral)

        let snap = s.liveSnapshot(now: now)
        #expect(snap.fiveHour.source == .custom && snap.weekly.source == .custom)
        #expect(s.blockBudget(unit: .usd, now: now) == s.costBudget)
        #expect(s.weeklyBudget(unit: .usd, now: now) == s.weeklyCostBudget)
    }

    // MARK: - Under Custom: still "your custom budget"

    /// The control: under Custom the same unvouched stamps keep "your custom budget" — there the
    /// stored field is the one the user types into.
    @Test func underCustomTheSameStatesStillReadAsYourCustomBudget() {
        let now = Date()
        let a = legacySheetFitStore(auto: false, now: now)
        #expect(a.budgetSource == .custom)
        #expect(a.estimateSource(.block, unit: .tokens, now: now) == .custom)
        #expect(a.budgetBasisDescription(for: .block) == Self.typed)
        #expect(a.budgetBasisDescription(for: .weekly) == Self.typed)

        let b = sheetFitStore(.custom, weeklyPct: 0, now: now)
        #expect(b.estimateSource(.weekly, unit: .tokens, now: now) == .custom)
        #expect(b.budgetBasisDescription(for: .weekly) == Self.typed)

        let c = sheetFitStore(.custom, weeklyPct: 20, now: now)
        c.budgetUnit = .usd
        #expect(c.estimateSource(.block, unit: .usd, now: now) == .custom)
        #expect(c.budgetBasisDescription(for: .block) == Self.typed)
        #expect(c.budgetBasisDescription(for: .weekly) == Self.typed)
    }
}
