# Token bases, weekly windows and daily series

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Token bases — three distinct things, easy to conflate

- `workTokens` = input + output. `totalTokens` = work + cache reads + cache writes. Under always-on
  prompt caching, work is ~1% of total.
- `weightedTokens` = work tokens scaled by model cost relative to Sonnet (`PricingTable.weight`) —
  used by the **gauges** when `weightTokensByModel` is on, so Opus burns the limit faster.
- `TokenBasis` (`.work`/`.total`, default `.total`) is **display-only**. Every per-day/hour/model
  token figure must route through `MetricsStore.tokens(work:total:)` and friends. Cost is always
  cache-inclusive and never routed through it.

**Codex counts cache the opposite way round, and its row sits directly under the Claude gauges.**
Codex's `input_tokens` is **gross** — `cached_input_tokens` is a *subset* of it — where Anthropic's
excludes cache and reports `cache_read_input_tokens` separately. So the rollouts' `total_tokens` is
exactly `input_tokens + output_tokens` (295 of 295 records over a real week, no exceptions) and is
**cache-inclusive**: measured, 93.6% of it was cache reads, 28.2M against a work-equivalent 2.0M.
Shipped as-is the row read **7× the Claude weekly figure while actually being under half of it**.
`~/.claude/codex-week-tokens.py` therefore differences a derived cumulative,
`input_tokens - cached_input_tokens + output_tokens`, and the fifth TSV field means work tokens. Two
consequences: the app must **not** route that field through `TokenBasis` (it is already and always
cache-excluded), and `CodexLimitBar` spells "work" out literally rather than using
`tokenBasisLabel`, so that under `.total` the Claude row above names a different unit instead of
inviting a comparison it can't support. The statusline and the app are coupled through that field's
meaning — change one and the other mislabels silently.

**The app now computes that figure itself too.** `CodexRolloutReader` ports both `codex_usage` and
`codex-week-tokens.py` and reads `~/.codex/sessions` directly, because the cache lives in `/tmp` —
emptied on every restart — and only a terminal statusline rewrites it (the desktop app's Code tab
never renders one), so after a reboot the Codex row stayed blank for as long as no terminal was open.
Rollouts win when they yield a reading; the TSV is the fallback and what `CLAUDEPET_CODEX` fakes. The
two implementations must keep agreeing: they matched to the token at six window starts over the whole
331 MB corpus, and a change to either algorithm needs that comparison re-run
(`python3 ~/.claude/codex-week-tokens.py <start>` against `CodexRolloutReader.tokensUsed(since:)`).
`MetricsStore` maps a window whose `resetsAt` has passed through `CodexLimit.asReset()` (0%, no token
count, `hasReset`) — it read 4% for a window that had ended 68 hours earlier. Don't drop it instead:
that was tried, and the session row vanishing read as a missing feature.

Also: `week` is the **fixed weekly-reset window** total (mirrors the Claude app, resets to zero at
each boundary), and `weekDaily` is the **seven weekday slots of that window** — so the chart bars sum to `week`
while staying real weekdays. A mid-day reset makes the window touch 8 calendar dates, so the
trailing reset-day hours fold back (`% 7`) onto the slot the window opened with, rather than
growing an 8th bar. `Aggregator.compute` falls back to a rolling last-7-days only when no
`weekWindow` is passed.

Two traps, both hit in practice:

- Anything asking "which bar is today?" must use `MetricsStore.isCurrentDayBucket`, which matches on
  **weekday**, not date — reset day's slot is dated to the window's opening date even once `now` is
  the closing date a week later. Never use the last array index either: mid-week the last slot is
  still in the future.
- Do **not** re-anchor the buckets to the reset *instant*. That sums correctly too, but the bucket
  holding `now` then begins the previous afternoon, so the chart labels and highlights the wrong
  weekday (Saturday on a Sunday, flipping at 15:00). Weekday letters have to mean weekdays.

**`calendarWeek`/`calendarWeekDaily` are a second, deliberately independent pair** — a fixed
Sunday-00:00-to-Sunday-00:00 calendar week, read only by `WeeklyBarChart` and `SubagentShareChart`.
They exist because viewing the fold-back window described above on its own reset weekday, before the
reset instant, shows *last* week's Tue–Fri under labels that read as "future days already have
usage" — real data, correctly counted, but confusing. A midnight-aligned boundary can't split a day,
so there's nothing to fold: unlike `weekDaily`, `calendarWeekDaily` needs no `% 7` and no "no window"
fallback branch (`now`/`calendar` are always enough). `isCurrentDayBucket` still works unmodified
here, not by luck — a Sun–Sat calendar week's 7 buckets are, by construction, 7 *distinct* weekdays,
so weekday-matching and date-matching coincide.

**Built from `calendar.date(byAdding: .day:)`, never from `WeeklyWindowEngine`.** That engine steps a
fixed 7×24h in raw *seconds* from an epoch anchor (its own doc comment admits it "may drift ±1h
across a DST change"), which is tolerated for the rate-limit window — an approximation recalibrated
against the server anyway — but would silently exclude up to an hour of entries near the Sunday
boundary from every bucket here, for roughly half of every year in a DST zone. Calendar-day
arithmetic absorbs DST by construction; don't "simplify" this back to a `WeeklyWindowEngine` call.

The weekly gauge, its countdown, and the "Week" footer figure stay on the rate-limit window,
untouched. Two independent aggregates, same as `week` vs `cycle`.

**The pace bars split down the middle, and it matters which half moved.** `dailyTodayValue`/
`subagentTodayValue` — today's own reading, e.g. the "Today: 2M" line in `DailyPaceView` — read
`calendarWeekDaily`, same reason as the two charts: on the reset weekday, before the reset instant,
`weekDaily`'s folded bucket combined last week's post-reset evening with today's own usage. Measured
live on a real Monday: 1,612,803 (last Monday's tail) + 432,336 (this Monday, actual) read as
"2,045,139 today." See `Tests/ClaudePetCoreTests/CalendarWeekTests.swift`'s
`todayValueDoesNotFoldLastWeeksPostResetTailIntoTodaysFigure` for the reproduction.

`dailyAverage`/`subagentDailyAverage` — the "N/day avg" baseline — then moved **separately and for a
different reason**, to `allTimeDaily` windowed to the last `MetricsStore.dailyBaselineDays` (30)
active days. On `weekDaily` a weekly reset emptied every prior bucket, so for the rest of reset day
there were no priors at all and the bar read "building daily average…" beside a perfectly correct
figure — reported live an hour after a Monday 15:00 reset, and recurring weekly. Rolling rather than
all-time so the baseline follows current habits: all-time read 3.11M against the window's 3.53M, and
that gap only widens as history accumulates. **Three series, three reasons; none is a substitute for
another, and what keeps them consistent is that all are whole calendar days, not that they share an
array.** `weekDaily` now has no reader outside `Aggregator`.

Two traps here, both silent, both pinned by `DailyBaselineTests`:

- **Exclude today by DATE, never with `isCurrentDayBucket`.** That helper matches on *weekday*, which
  is right for a 7-slot week (7 slots are 7 distinct weekdays) and wrong over a long series, where it
  drops every same-weekday day instead of one. On the real corpus it discarded 4 extra days and moved
  the mean +4.8% — and since the number of same-weekday days shifts with the calendar, the error
  wandered −6.6%…+3.5% by nothing but which day you looked at.
- **Filter `> 0` before `.suffix`, not after.** The window is "the last 30 days that had usage", not
  "the last 30 slots, some empty". It also means the two baselines legitimately span different dates —
  measured live, 07-01…08-01 for work against 06-28…07-31 for subagents — because a day that ran turns
  and delegated none must not consume a subagent slot.

`allTimeDaily` itself is the one series here with **no pre-built grid** (its span isn't known until the
entries are read) and **active days only** (a day you didn't work is not evidence about a usual day).
It is built oldest-first, and that ordering is a contract, not incidental — `.suffix` depends on it.

**The loop that fills it made `Aggregator.compute` cheaper, not dearer** — it caches one `startOfDay`
per day instead of per entry, and that cached key also replaced the per-entry
`calendar.isDate(_:inSameDayAs:)` the "today" branch used to call. Measured end to end, 21 runs on
127k real entries, p50: **275.5 ms before the series existed, 345.3 ms with it added naively, 233.9 ms
as shipped.** `recompute()` is on the main actor on a 30s timer, so the naive +70 ms was not payable.

**Benchmark the whole function, not the Calendar calls in isolation.** A microbenchmark of
`isDate(_:inSameDayAs:)` over 126k synthetic dates said 79 ms, which suggested the substitution alone
would nearly pay for the feature; against the real loop the true saving was ~42 ms net. The isolated
figure was not wrong, it was measuring something else — and quoting it as the end-to-end result
overstated the win by an order of magnitude before an A/B on the real corpus caught it. Also: a
`git stash` of one file here reverts *all* its uncommitted work, which silently produced a
"before" binary identical to the "after" one; verify the build actually changed before trusting a
comparison.

The cache assumes ascending input for *speed* only — `LogScanner`
sorts, which makes the sort load-bearing for performance as well as dedup determinism — but an
out-of-order entry just misses and recomputes, so results are identical for any ordering
(`dayKeyCacheIsCorrectForUnsortedEntries`). Step it with `calendar.date(byAdding: .day:)`, never
`+86_400`; same DST rule as the calendar week.
