import Testing
import Foundation
@testable import ClaudePetCore

/// One rule decides `fitted`: an unexpired stamp for that gauge whose fit wrote the unit being
/// shown (`MetricsStore.holdsUntouchedFit`). Anything it can't prove reads `custom`, a gauge with no
/// fit is never "stale calibration", and a cleared stamp is removed from defaults, never written as
/// `0`. Each test here uses only API that predates the rule, so it runs against the old code too.
@MainActor
@Suite struct FitStampTests {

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
        let path = NSTemporaryDirectory() + "csl-stamp-\(UUID().uuidString).json"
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

    /// Custom, fitted by the Calibrate sheet in Tokens at 40% / 20%: budgets 2500 / 5000.
    private func fittedCustomStore(_ defaults: UserDefaults) -> MetricsStore {
        let s = store(defaults)
        s.budgetSource = .custom
        s.ingestForTesting(oneThousandNow)
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))
        return s
    }

    // MARK: - A cleared stamp is removed, by every persister

    /// The statusline path persists through its own writer, not `saveConfigAndRecompute`. It wrote a
    /// cleared 5h stamp as `0`, which came back as a 1970 fit: "Last calibrated 20786d ago".
    @Test func aClearedSessionStampIsRemovedByTheStatuslinePersistToo() {
        let d = freshDefaults()
        let s = fittedCustomStore(d)
        s.setBudgetByHand(.block, tokens: 3_000_000)
        s.saveConfigAndRecompute()
        #expect(d.object(forKey: "lastCalibratedAt") == nil)

        // 5% is under the noise floor, so only the weekly gauge refits — and that persists.
        let path = writeCache(fiveHour: 5, sevenDay: 25)
        defer { try? FileManager.default.removeItem(atPath: path) }
        s.statuslineCachePath = path
        s.budgetSource = .auto
        s.recompute()
        #expect(s.weeklyTokenBudget == 4000)                   // 1000 / 0.25: the weekly fit moved…
        #expect(d.integer(forKey: "weeklyTokenBudget") == 4000) // …and was written

        #expect(d.object(forKey: "lastCalibratedAt") == nil)
        let reloaded = TestSupport.store(defaults: d)
        #expect(reloaded.lastCalibratedAt == nil)
        #expect(reloaded.calibrationAgeDescription == nil)
    }

    /// Prefs an earlier build already wrote with the sentinel load as never calibrated. The fit it
    /// stood for was expired either way, so the gauge divides by the same budget.
    @Test func aZeroStampFromAnEarlierBuildLoadsAsAbsent() {
        let d = freshDefaults()
        d.set(0.0, forKey: "lastCalibratedAt")
        let s = TestSupport.store(defaults: d)
        #expect(s.lastCalibratedAt == nil)
        #expect(s.calibrationAgeDescription == nil)
        let control = TestSupport.store(defaults: freshDefaults())
        #expect(s.estimateSource(.block, unit: .tokens) == control.estimateSource(.block, unit: .tokens))
        #expect(s.blockBudget(unit: .tokens) == control.blockBudget(unit: .tokens))
    }

    /// Removing the sentinel must not make a weekly-only fit look unpersisted forever: the 30s
    /// timer would then rewrite `UserDefaults` on every tick.
    @Test func aWeeklyOnlyFitIsPersistedOnceNotEveryTick() {
        let path = writeCache(fiveHour: 5, sevenDay: 25)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let d = freshDefaults()
        let s = store(d)
        s.statuslineCachePath = path
        s.ingestForTesting(oneThousandNow)
        #expect(s.lastCalibratedAt == nil && s.weeklyCalibratedAt != nil)
        #expect(d.integer(forKey: "weeklyTokenBudget") == 4000)

        d.removeObject(forKey: "weeklyTokenBudget")            // a write would put it back
        s.recompute()
        #expect(d.object(forKey: "weeklyTokenBudget") == nil)
    }

    // MARK: - `fitted` only for the unit a fit wrote

    /// The Calibrate sheet fits only the unit on screen. A $ budget typed by hand, then a Tokens
    /// calibrate, read "calibrated just now at 40%" in US$.
    @Test func aBudgetTypedInOneUnitStaysCustomAfterACalibrateInTheOther() {
        let s = store(freshDefaults())
        s.budgetSource = .custom
        s.ingestForTesting(oneThousandNow)
        s.budgetUnit = .usd
        s.setBudgetByHand(.block, cost: 5)
        s.budgetUnit = .tokens
        #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 20, unit: .tokens))
        s.budgetUnit = .usd

        #expect(s.estimateSource(.block, unit: .usd) == .custom)
        #expect(!s.budgetBasisDescription(for: .block).contains("calibrated"))
        #expect(s.blockBudget(unit: .usd) == 5)                 // the figure is what was typed
        #expect(s.estimateSource(.block, unit: .tokens) == .fitted)
        #expect(s.estimateSource(.weekly, unit: .tokens) == .fitted)
    }

    /// The predicate itself, on a gauge the sheet stamped but didn't write (its % left blank): no
    /// fit in either unit, so `custom` — under Custom and under Auto alike. Under Auto the figure is
    /// the same stored field the old `fitted` divided by; only the name changes.
    @Test func fittedNeedsAStampWhoseFitWroteTheUnitShown() {
        for source in [MetricsStore.BudgetSource.custom, .auto] {
            let s = store(freshDefaults())
            s.budgetSource = source
            s.ingestForTesting(oneThousandNow)
            let weeklyField = Double(s.weeklyTokenBudget)
            #expect(s.calibrateLimits(sessionPct: 40, weeklyPct: 0, unit: .tokens))
            #expect(s.weeklyCalibratedAt != nil, "the sheet still stamps both gauges")

            #expect(s.estimateSource(.block, unit: .tokens) == .fitted, "\(source)")
            #expect(s.estimateSource(.block, unit: .usd) == .custom, "\(source)")
            #expect(s.estimateSource(.weekly, unit: .tokens) == .custom, "\(source)")
            #expect(s.estimateSource(.weekly, unit: .usd) == .custom, "\(source)")
            #expect(!s.budgetBasisDescription(for: .weekly).contains("calibrated"), "\(source)")
            #expect(s.weeklyBudget(unit: .tokens) == weeklyField, "\(source)")
            #expect(s.blockBudget(unit: .tokens) == 2500, "\(source)")   // 1000 / 0.40
        }
    }

    /// Which unit a fit wrote survives a relaunch.
    @Test func theUnitAFitWroteSurvivesARelaunch() {
        let d = freshDefaults()
        _ = fittedCustomStore(d)                                // calibrateLimits saves
        let b = store(d)
        #expect(b.estimateSource(.block, unit: .tokens) == .fitted)
        #expect(b.estimateSource(.weekly, unit: .tokens) == .fitted)
        #expect(b.estimateSource(.block, unit: .usd) == .custom)
        #expect(b.estimateSource(.weekly, unit: .usd) == .custom)
    }

    /// Prefs from before the units were recorded: a statusline fit wrote every priced unit, so it
    /// keeps `fitted`; a sheet fit wrote one unit the prefs don't name, so neither is vouched for.
    /// No figure moves either way — the same stored fields are divided by.
    @Test func prefsFromBeforeTheUnitsWereRecordedMigrateWithoutMovingAFigure() {
        for automatic in [true, false] {
            let d = freshDefaults()
            d.set(Date().timeIntervalSince1970, forKey: "lastCalibratedAt")
            d.set(Date().timeIntervalSince1970, forKey: "weeklyCalibratedAt")
            d.set(automatic, forKey: "calibrationWasAutomatic")
            d.set(false, forKey: "autoPeakBudget")
            d.set(false, forKey: "autoBudgetFromPlan")
            d.set(2500, forKey: "tokenBudget")
            d.set(12.5, forKey: "costBudget")
            let s = store(d)
            let expected: GaugeSource = automatic ? .fitted : .custom
            #expect(s.estimateSource(.block, unit: .tokens) == expected, "automatic=\(automatic)")
            #expect(s.estimateSource(.block, unit: .usd) == expected, "automatic=\(automatic)")
            #expect(s.blockBudget(unit: .tokens) == 2500)
            #expect(s.blockBudget(unit: .usd) == 12.5)
        }
    }

    // MARK: - Stale calibration needs a fit

    /// A weekly budget typed by hand has no fit, so there is nothing to call stale. Both gauges'
    /// tooltips read `calibrationIsStale`, and they told the user "A limit reset since you
    /// calibrated" about the number they had just typed.
    @Test func aHandEditedWeeklyBudgetIsNeverStaleCalibration() {
        let s = fittedCustomStore(freshDefaults())
        s.setBudgetByHand(.weekly, tokens: 9_000_000)
        #expect(s.calibrationIsStale == false)
        #expect(s.weeklyCalibrationIsStale() == false)
        #expect(s.blockCalibrationIsStale() == false)           // the 5h fit is fresh and unreset

        // Control: a real fit whose window has reset since still says so.
        s.lastCalibratedAt = Date().addingTimeInterval(-6 * 3600)
        #expect(s.blockCalibrationIsStale())
        #expect(s.calibrationIsStale)
    }
}
