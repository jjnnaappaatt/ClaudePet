---
name: claudepet-figures
description: 'ClaudePet Core figures domain: how every number in Sources/ClaudePetCore is parsed, deduplicated, aggregated, budgeted and priced, and the silent invariants that guard memory and CPU. Preloaded by the figures reviewer; read before reviewing or changing parsing, scanning, dedup, aggregation, gauges, pricing, /stats or the Codex reader.'
---

# ClaudePet figures

Code is in `Sources/ClaudePetCore` (pure Swift, tested) and `Sources/ClaudePet` (SwiftUI/AppKit, untested).
Tests: `Tests/ClaudePetCoreTests`. The long stories, with the measurements behind each rule, live in
`docs/architecture/`; this file is the checklist.

Pipeline: FileWatcher -> UsageScanner (actor, per-file (mtime,size) cache) -> JSONLParser (1 MB chunks) -> dedup -> Aggregator + FiveHourBlockEngine + WeeklyWindowEngine -> MetricsStore (@MainActor @Observable) -> views. Input is only local files: ~/.claude/projects/**/*.jsonl, ~/.claude.json, /tmp/claude/*cache*, ~/.claude/stats-cache.json, ~/.codex/sessions. No OAuth token, no network.

## Dedup and counting
- One entry per messageID (128-bit MessageKey), chosen by `UsageEntry.keptBefore`, a total order. Never sort by timestamp alone; use it in merge, the delta batch and appendKeepingEarliest. Never sum repeats (tokens and cost ~3x).
- `countRepeatedLogLines` turns dedup off (supported mode, matches /stats). Check that preference before diagnosing any oversized figure.
- /stats does no dedup and skips subagents/workflows/. The /stats panel follows /stats; every other figure is ClaudePet's own. Do not "fix" one toward the other.

## Memory and CPU invariants
Silent: output stays identical, only AllocationTests / InFileDedupTests / DeltaScanTests see them.
- `UsageScanner.merge` takes `consuming`; `timeOrdered` returns the same array when sorted; `lastEntries` is @ObservationIgnored. Any extra copy is a COW regression.
- UsageEntry is 96 bytes, no per-entry String; field order matters; new String fields go through StringInterner.
- Any chunked file read must call `readData` inside the autoreleasepool (JSONLParser, CodexRolloutReader, StatsReplica).
- Append resumes from a byte offset guarded by an FNV-1a fingerprint; `parsedUpTo` stops at the last newline and `tailCount` entries are dropped before appending.
- Delta scans (`ScanDelta.appended`, `mergeAppended`) must return `.full` on any removal, replacement, re-parse from zero, dropped tailCount, deletion, mode flip, or repeat at/before the kept copy.
- Cache keyed by standardized path, not URL (FSEvents gives /private/var paths).
- A new clock-driven figure must add its boundary to `computeNextDeadline`, or `tick()` updates it up to an hour late.
- Avoid `String.contains(String)` in hot paths (use `asciiContains`); build one `PriceResolver` per loop.

## Gauges and budgets
- Order: fresh serverUsage (statusline, 30 min, window not reset), else `estimateSource` by Budget source. Auto: fitted -> an unexpired stamp no fit vouches for in the unit shown (`custom`, same field and figure) -> PeakEstimator quantile x (1+headroom) -> plan. Plan: plan. Custom: fitted -> custom. A fit expires by age (14 days), never by window reset. 5h and weekly gauges are independent (separate stamps, units, staleness, descriptions); never re-merge them.
- `fitted` comes only from `holdsUntouchedFit`: that gauge's stamp is unexpired and its fit wrote the unit on screen (`blockFitUnits` / `weeklyFitUnits`). A typed budget goes through `setBudgetByHand`, which drops that gauge's stamp and fit %. Stamps persist by presence (`persistFits`): a nil is removed, never written as `0`. "your custom budget" shows only under Custom; under Auto a stored budget no fit vouches for reads "a stored budget". Long form: gauges.md, "`fitted` means an untouched fit".
- When a diff gives a stored pref a new meaning (a stamp, a units key, a source or copy label, a reason stated in copy, a doc or CHANGELOG), check every figure, label and stated reason against each prefs state earlier releases wrote, not only the states the diff's own code writes: a pre-units sheet fit (vouches for neither unit) or automatic fit (both), pre-v0.5.0 prefs (no `calibrationWasAutomatic`, so the weekly stamp is copied from the 5h one), an old `0` 5h stamp, and a budget typed over a fit (the stamp stayed). gauges.md's "Prefs from before the units were recorded" bullet lists them. PR #23's round-3 fix checked only new states and regressed true copy for existing Calibrate-sheet users.
- Never call `calibrateLimits` from `recompute()`. Clear `autoBudgetFromPlan` when writing budgets. Statusline fits above 98% (`autoCalibrationMaxPercent`) are refused.
- mascotEmotion reads blockFraction only; ground is weekly.

## Token bases
- workTokens = in+out; totalTokens = work + cache read + write; weightedTokens = work x model weight (gauges only). TokenBasis is display-only and routes through `MetricsStore.tokens(work:total:)`; cost is always cache-inclusive.
- Codex `input_tokens` is gross (cached is a subset); the TSV 5th field and CodexRolloutReader mean work = input - cached + output. Do not route it through TokenBasis. The reader and ~/.claude/codex-week-tokens.py must agree.

## Calendars and dates
- PricingTable `throughDate` is read on Gregorian; `StatsDay` and stats days are UTC pure arithmetic. Never Calendar.current (Buddhist here: year 2569).
- Calendar-week and daily series use `calendar.date(byAdding: .day:)`, never +86_400 or WeeklyWindowEngine. Exclude "today" by date, not `isCurrentDayBucket`, over long series. Filter >0 before `.suffix`.

## Attribution and breakdowns
- Group projects by `projectDir` (folder under the root), name via `ProjectKey.resolveRoot` re-encoding; never group by `cwd`.
- cycleDaily / cycleByProject use the same half-open predicate as `cycle` and must sum to it exactly; weekDaily sums to week. Views showing work or $ must re-sort by the printed figure.

## Tests and measurement
- Inject fixed now/calendar; use `TestSupport.store(defaults:)` for any budget assertion (default statusline path is the live /tmp file) and throwaway UserDefaults suites.
- `ingestForTesting` bypasses the scanner; wiring is covered only by ScannerWiringTests (`MetricsStore(scannerRoot:)`).
- When verifying against transcripts, dedupe the walk by (st_dev, st_ino) (workflow dirs are symlinked into several sessions) and key on message.id ?? requestId.
- Measure memory with `vmmap -summary` / `heap`, quote Physical footprint (peak) as a range; benchmark whole functions, not micro-pieces. `.claude/skills/measure-claudepet` scripts it.

## References (read on demand)
- Before ruling on a memory, CPU, scan or dedup change: `docs/architecture/memory-and-cpu.md`.
- Before ruling on a gauge, budget or calibration change: `docs/architecture/gauges.md`.
- Before ruling on token bases, weekly windows, calendar weeks or daily baselines: `docs/architecture/token-bases.md`.
- Before ruling on pricing: `docs/architecture/pricing.md`.
- Before ruling on project attribution or cycle breakdowns: `docs/architecture/breakdowns.md`.
- Before ruling on the /stats replica: `docs/architecture/stats.md`.
