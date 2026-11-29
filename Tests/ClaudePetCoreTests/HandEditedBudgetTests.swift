import Testing
import Foundation
@testable import ClaudePetCore

/// The owner's rule: typing over a gauge's budget clears that gauge's calibration, so `fitted`
/// means an untouched fit and `custom` means typed. A fit and a typed number share the same stored
/// fields, so without the clear a typed budget kept reading "calibrated" for up to 14 days.
@MainActor
@Suite struct HandEditedBudgetTests {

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
        let path = NSTemporaryDirectory() + "csl-hand-\(UUID().uuidString).json"
        try! """
        {"five_hour":{"utilization":\(fiveHour),"resets_at":"\(five)"},
         "seven_day":{"utilization":\(sevenDay),"resets_at":"\(seven)"}}
        """.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// Custom, fitted by the Calibrate sheet at 40% / 20%: budgets 2500 / 5000, both stamped.
    private func fittedCustomStore(_ defaults: UserDefaults? = nil) -> MetricsStore {
        let s = TestSupport.store(defaults: defaults ?? freshDefaults())
        s.weightTokensByModel = false
        s.budgetSource = .custom
        s.ingestForTesting(oneThousandNow)
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))
        return s
    }

    private func sources(_ s: MetricsStore) -> (GaugeSource, GaugeSource) {
        let snap = s.liveSnapshot(now: Date())
        return (snap.fiveHour.source, snap.weekly.source)
    }

    private func estimates(_ s: MetricsStore) -> (GaugeSource, GaugeSource) {
        (s.estimateSource(.block, unit: .tokens), s.estimateSource(.weekly, unit: .tokens))
    }

    @Test func editingTheSessionBudgetClearsOnlyTheSessionFit() {
        let s = fittedCustomStore()
        s.setBudgetByHand(.block, tokens: 3_000_000)
        #expect(sources(s) == (.custom, .fitted))
        #expect(s.lastCalibratedAt == nil && s.blockFitPercent == nil)
        #expect(s.weeklyCalibratedAt != nil && s.weeklyFitPercent == 20)
        #expect(s.budgetBasisDescription(for: .block) == "your custom budget")
        #expect(s.budgetBasisDescription(for: .weekly).contains("calibrated"))
        // The gauge divides by what was typed, exactly as before the rule.
        #expect(s.blockBudget(unit: .tokens) == 3_000_000)
        #expect(s.weeklyBudget(unit: .tokens) == 5000)
    }

    @Test func editingTheWeeklyBudgetClearsOnlyTheWeeklyFit() {
        let s = fittedCustomStore()
        s.setBudgetByHand(.weekly, tokens: 9_000_000)
        #expect(sources(s) == (.fitted, .custom))
        #expect(s.weeklyCalibratedAt == nil && s.weeklyFitPercent == nil)
        #expect(s.lastCalibratedAt != nil && s.blockFitPercent == 40)
        #expect(s.budgetBasisDescription(for: .block).contains("calibrated"))
        #expect(s.budgetBasisDescription(for: .weekly) == "your custom budget")
    }

    /// The US$ fields are the same budget in another unit, so typing there clears the same stamp.
    @Test func editingACostBudgetClearsThatGaugesFitToo() {
        let s = fittedCustomStore()
        s.setBudgetByHand(.block, cost: 123)
        #expect(estimates(s) == (.custom, .fitted))
        s.setBudgetByHand(.weekly, cost: 456)
        #expect(estimates(s) == (.custom, .custom))
        #expect(s.costBudget == 123 && s.weeklyCostBudget == 456)
    }

    /// A text field can commit the number it already shows; that is not an edit.
    @Test func committingTheSameValueIsNotAnEdit() {
        let s = fittedCustomStore()
        s.setBudgetByHand(.block, tokens: s.tokenBudget)
        s.setBudgetByHand(.weekly, cost: s.weeklyCostBudget)
        #expect(estimates(s) == (.fitted, .fitted))
    }

    /// Settings persists after the edit. The cleared weekly stamp must stay cleared on the next
    /// launch: `loadConfig`'s copy-the-5h-stamp migration is for pre-split prefs only, and running it
    /// here would relabel the typed weekly budget as fitted again.
    @Test func aHandEditStaysCustomAfterARelaunch() {
        let defaults = freshDefaults()
        let a = fittedCustomStore(defaults)
        a.setBudgetByHand(.weekly, tokens: 9_000_000)
        a.saveConfigAndRecompute()

        let b = TestSupport.store(defaults: defaults)
        #expect(estimates(b) == (.fitted, .custom))
        #expect(b.weeklyTokenBudget == 9_000_000)
        #expect(b.weeklyCalibratedAt == nil)
    }

    /// The Calibrate sheet after a hand edit is a fit again.
    @Test func theSheetStampsAgainAfterAHandEdit() {
        let s = fittedCustomStore()
        s.setBudgetByHand(.block, tokens: 3_000_000)
        s.setBudgetByHand(.weekly, tokens: 9_000_000)
        #expect(estimates(s) == (.custom, .custom))
        #expect(s.calibrateLimits(sessionPct: 50, weeklyPct: 25, unit: .tokens))
        #expect(sources(s) == (.fitted, .fitted))
        #expect(s.tokenBudget == 2000)          // 1000 / 0.50
    }

    /// The statusline fit after a hand edit is a fit again — the cleared stamp claims no precision,
    /// so the first usable reading is accepted.
    @Test func theStatuslineFitStampsAgainAfterAHandEdit() {
        let path = writeCache(fiveHour: 50, sevenDay: 25)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let s = fittedCustomStore()
        s.setBudgetByHand(.block, tokens: 3_000_000)
        s.setBudgetByHand(.weekly, tokens: 9_000_000)
        #expect(estimates(s) == (.custom, .custom))

        s.statuslineCachePath = path
        s.budgetSource = .auto
        s.recompute()
        #expect(s.tokenBudget == 2000 && s.weeklyTokenBudget == 4000)
        s.budgetSource = .custom
        #expect(estimates(s) == (.fitted, .fitted))
    }
}
