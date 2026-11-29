# Gauges: the value chain

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### The gauge value chain (spread across several files — read this before touching a gauge)

`gaugeFraction(_:unit:now:)` (wrapped by `blockFraction` / `weeklyFraction`) resolves in order, and
`gaugeSource` names the step it landed on (`GaugeSource`: `server`, `fitted`, `anchor`, `plan`,
`custom`, published in live.json):

1. **Server-driven** — `serverLimit(_:now:)`: `serverUsage` from the statusline cache, if fresh
   (`serverDataMaxAge` = 30 min) and its window hasn't already reset (`ServerLimit.isUsable`). This is Claude's real %, and drives
   the `live` badge plus the real reset date.
2. Otherwise `value / budget`, where `budget` comes from `blockBudget` / `weeklyBudget`:
   unexpired fitted budget → `PeakEstimator` anchor over your completed windows ×
   `(1 + peakHeadroom)` → plan estimate → custom. `estimateSource(_:unit:now:)` picks that step once;
   the budget functions and `budgetBasisDescription(for:)` both switch on it, so the sentence can't
   name a different denominator from the one the gauge divides by — keep it that way, **per gauge**:
   there are two very different denominators behind "Auto" and the two gauges are often on different
   ones. `budgetSource` (`.auto`/`.plan`/`.custom`, no relation) is a UI facade over the
   `autoPeakBudget` / `autoBudgetFromPlan` flags.

**`fitted` means an untouched fit; `custom` means typed.** A fit and a typed budget share the same
stored fields (`tokenBudget` and friends), so the stamp is what tells them apart: an unexpired
`lastCalibratedAt` / `weeklyCalibratedAt` reports `fitted` under Auto *and* Custom (Plan divides by
the plan's figures, so it stays `plan`). Typing over a gauge's budget in Settings goes through
`setBudgetByHand`, which drops that gauge's stamp and fit % only, so it reads `custom` — a typed
number, or a fit edited by hand — and its basis sentence stops saying "calibrated". The next fit
stamps it again. Keep the clear at that boundary: both fit writers assign the fields *before*
stamping them, and `loadConfig` / `init` assign them too, so a `didSet` would fire on every one.
The denominator is the same stored field either way, so only the label moves. The weekly stamp's
copy-from-5h migration in `loadConfig` runs only for pre-v0.5.0 prefs (no
`calibrationWasAutomatic` key); after that a missing weekly stamp is deliberate.

**A fitted budget expires by age (`calibrationExpiry`, 14 days), never by window reset.** A reset
expires the *percentage*; the limit belongs to the plan. Tying the budget to the window discarded a
good fit 4–5× a day and showed the local anchor instead — 6.2M against a real ~1.9M.
`blockCalibrationIsStale` / `weeklyCalibrationIsStale` survive only as the "same window?" test that
`shouldAcceptFit` needs; don't wire them back into the budget.

**Newer is not better.** `budget = used ÷ %` has error ∝ 1/%, so a window that just reset (10–12%)
gives a far worse fit than one near its limit — the same cap read anywhere from 1.87M to 3.16M
depending only on when it was sampled. `shouldAcceptFit` stores each fit's percentage and defends
it, decaying that claim linearly to nothing over `calibrationExpiry`. Readings ≥
`autoCalibrationMaxPercent` (98) are refused — throttled turns still get logged, so `used ÷ 1.0`
overshoots.

The anchor comes from **completed** windows only (the still-growing one is excluded) so the
denominator doesn't chase the numerator. It is **not** `max`: the 5h grid accumulates completed
windows ~15× faster than the weekly grid (137 vs 9 on real data), and max-of-n climbs with n, so a
plain max left the two gauges calibrated ~2× apart and drifting. `PeakEstimator` takes a fixed
quantile instead, degrading to `max` below 21 windows.

Even so, **the anchor is an upper bound on your habits, not an estimate of Anthropic's cap** — it
measured ~3× the real 5h limit. Our 5h windows are reconstructed; Claude re-anchors its own per
session (its resets were 13:00 one day and 12:59 the next, which can't share a 5h lattice), so a
reconstructed span straddling one of its resets holds more than one limit's worth. Not recoverable
locally: a fixed lattice and a chained model gave 5.72M and 6.67M against the same ~1.9M truth.
Don't try to retune it — prefer a fitted budget and treat this as the last resort.

That anchor still only describes **your own habits**, never Anthropic's cap — measured against the
live numbers it ran 5.9× high on the 5h gauge. So `applyServerCalibration` (in `recompute`)
back-solves `budget = used ÷ server%` whenever the statusline cache offers a usable window, writing
the same fields the Calibrate sheet does so step 1 of the list above picks them up unchanged. It
also phase-aligns our own windows to `resetsAt`, which is what keeps step 2's numerator honest.

**The two gauges are independent everywhere in this path.** They reset on different clocks, so they
carry separate stamps (`lastCalibratedAt` / `weeklyCalibratedAt`), separate staleness
(`blockCalibrationIsStale` / `weeklyCalibrationIsStale`), separate noise-floor checks, and separate
`budgetBasisDescription(for:)` strings. Coupling them meant every 5h rollover — several a day —
expired a perfectly good weekly fit (22M → 57M). Don't re-merge them, and don't let one side's
stamp stand in for the other's: a session-only fit must not make the weekly budget read as synced.

Four traps this code already handles — don't undo them:

- **Count the tokens over Claude's window, not ours.** `activeBlock` is gap-anchored to the user's
  first message and drifts off Anthropic's 5h grid; a block spanning a server reset divided by the
  fresh % gave a 21.1M session budget instead of 2.3M. Use `resetsAt` minus the window length.
- **Fold the 5h alignment correction backwards.** `activeSession` clamps `steps` at 0, so an anchor
  pushed past `now` pins the window's start into the future instead of re-phasing the grid.
- **Round the weekly reset to the minute and gate it on elapsed drift**, not on whether the
  (weekday, hour, minute) triple differs. The server's instant wobbles across the minute boundary
  (`07:59:59.74Z`, then `08:00:00.46Z`), which flipped the stored anchor 15:00 ⇄ 14:59 forever.
- **Never call `calibrateLimits` from inside `recompute()`** — it ends in `saveConfigAndRecompute()`,
  which recomputes. And clear `autoBudgetFromPlan`, or `init` re-mirrors the plan estimate over the
  stored budgets on next launch.

`MetricsStore.statuslineCachePath` defaults to the **real** `/tmp/claude` file, so any test that
asserts a budget must go through `TestSupport.store(defaults:)` — otherwise it passes or fails by
time of day, on the developer's own live usage.
