import Testing
import Foundation
@testable import ClaudePetCore

/// A US$ budget fitted to Claude's % is `cost ÷ %`, so it is only right beside costs at the same
/// prices. When a new build ships new default rates, the stored fit has to move with them or the
/// gauge reads low (or high) by the price change until a better reading replaces it, and a
/// Calibrate-sheet fit under Custom is never replaced.
@MainActor
@Suite struct RepricedBudgetTests {

    private func freshDefaults() -> UserDefaults {
        let name = "claudepet-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// $25 at the family rate the old table falls back to, $20 at Opus 5.6's own.
    private let usage = [TestSupport.entry(at: Date(), model: "claude-opus-5-6", output: 1_000_000)]

    /// Prefs as an older build left them: a table without Opus 5.6, and a Custom budget.
    private func oldPrefs(_ configure: (MetricsStore) -> Void) -> UserDefaults {
        let d = freshDefaults()
        let s = TestSupport.store(defaults: d)
        s.pricing.overrides.removeAll { $0.idContains == "opus-5-6" }
        s.budgetSource = .custom
        s.ingestForTesting(usage)
        configure(s)
        s.saveConfigAndRecompute()
        return d
    }

    @Test func aFittedBudgetFollowsNewDefaultPrices() {
        let d = oldPrefs { #expect($0.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .usd)) }
        for launch in 1...2 {                  // the second launch must not scale it again
            let s = TestSupport.store(defaults: d)
            s.ingestForTesting(usage)
            #expect(abs(s.costBudget - 50) < 1e-6, "launch \(launch)")
            #expect(abs(s.weeklyCostBudget - 100) < 1e-6, "launch \(launch)")
            #expect(abs(s.gaugeFraction(.block, unit: .usd) - 0.4) < 1e-6)
            #expect(s.holdsUntouchedFit(.block, unit: .usd))
        }
    }

    /// Settings saved before the first scan lands must not lose the pending change.
    @Test func savingBeforeTheFirstScanKeepsTheChangePending() {
        let d = oldPrefs { #expect($0.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .usd)) }
        TestSupport.store(defaults: d).saveConfigAndRecompute()
        let s = TestSupport.store(defaults: d)
        s.ingestForTesting(usage)
        #expect(abs(s.costBudget - 50) < 1e-6)
    }

    @Test func aTypedBudgetIsLeftAlone() {
        let d = oldPrefs {
            $0.setBudgetByHand(.block, cost: 70)
            $0.setBudgetByHand(.weekly, cost: 300)
        }
        let s = TestSupport.store(defaults: d)
        s.ingestForTesting(usage)
        #expect(s.costBudget == 70)
        #expect(s.weeklyCostBudget == 300)
    }

    /// With none of the fit's usage left on disk there is no ratio to apply, so the budget must
    /// stop claiming to be a fit and let the next reading in.
    @Test func aFitThatCannotBeRepricedStopsClaimingToBeOne() {
        let d = oldPrefs { #expect($0.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .usd)) }
        let s = TestSupport.store(defaults: d)
        s.ingestForTesting([TestSupport.entry(at: Date().addingTimeInterval(-30 * 86_400), output: 10)])
        #expect(!s.holdsUntouchedFit(.block, unit: .usd))
        #expect(!s.holdsUntouchedFit(.weekly, unit: .usd))
        #expect(s.blockFitPercent == nil && s.weeklyFitPercent == nil)
    }
}
