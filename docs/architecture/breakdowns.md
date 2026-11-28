# Per-project attribution and cycle breakdowns

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Per-project attribution

`UsageEntry` carries two different things and they are **not** interchangeable:

- `project` — the turn's own `cwd`. Present on **every** assistant line (audited: 12,244 with, 0
  without), and the only exact source of a project's real *name*.
- `projectDir` — the `~/.claude/projects/<dir>` folder the transcript lives in, supplied by
  `UsageScanner` (the parser can't know it from a line). This is the **grouping key**.

Group by `projectDir`, never by `cwd`: `cwd` is per-turn, so on real data it took **120 distinct
values across 11 projects** — every `.claude/worktrees/wf_…` from a workflow agent (~90 of them) and
every incidental subdirectory (`node_modules/lucide-react/dist/esm/icons`) counts as its own. A list
grouped by `cwd` reads "+92 more".

Then name each group by **re-encoding**, in `ProjectKey.resolveRoot`. The folder name is
`[^A-Za-z0-9] → -` applied to the session's original cwd, which is lossy and not invertible — but a
candidate can be *checked* by re-encoding it and comparing. That resolved 11 of 11 real projects
exactly, and the obvious alternatives don't: picking the most frequent `cwd` labels `-Users-napat` as
"ClaudePet" and `-Users-napat-Desktop-AAI` as "aai_next_dashboard", because in those projects most
turns ran in a subdirectory. `projectDir` is the component **under** the root, not the file's parent —
subagent transcripts sit at `<project>/<session>/subagents/`, so the parent would scatter one project
across a folder per session.

Two directories can resolve to the same path (one session opened in the root, another in a
subdirectory); they're one project, so `Aggregator` merges them after resolving.

### Cycle breakdowns

`cycleDaily` and `cycleByProject` use the **identical** in-cycle predicate as the `cycle` total, so
each sums to it exactly — the dashboard shows all three together and a chart that didn't add up to
the headline above it would read as a bug. That predicate is half-open at *both* ends; it used to be
unbounded above, which let a clock-skewed turn inflate `cycle` while belonging to no bucket.

`cycleDaily` has one bucket per calendar date the cycle touches, and deliberately does **not** copy
`weekDaily`'s `% 7` fold — that trick exists because a week must be exactly 7 *weekday* slots,
whereas these bars are labelled by date, so a short partial first/last bar is honest. The loop is
`while d < cw.end`: with `billingCycleDayOverride` set the bounds land exactly on midnight, and `<=`
adds a spurious empty trailing bar (a mid-day cycle boundary hides this — test both).

`allTimeByProject` is the lifetime twin of `cycleByProject` and is accumulated **outside** the in-cycle
predicate, in its own dictionary, rather than by relaxing that predicate — 24 assertions pin what
`cycleByProject` means, including that it sums exactly to `cycle`. Two series, two invariants: each
sums to its own total. `ProjectBreakdownView` reads the lifetime one; its header and its empty state
both have to say so, or the card silently reports the wrong span.

`DayTotal` carries `sidechainWorkTokens`/`sidechainTotalTokens` as well, accumulated in **both** bucket
loops, so the subagent slice is available per day and not just per window. Same rule as everything else
here: Σ over the weekly window's buckets equals `week.sidechainWorkTokens` exactly.

**Two charts of the same buckets must not be the same mark.** `WeeklyBarChart` and the subagent slice
were briefly one view with a `Series` enum, drawn side by side. Each instance normalises to its own
`maxV`, so the subagent bar stood exactly as tall as the total bar while being ~6× smaller — the
comparison the eye makes is the one identical marks invite. `SubagentShareChart` draws a *share* on a
fixed 0…100% axis instead, which has no free maximum to misread. Note what it does **not** use: the
gauge ramp, because every ramped bar in this app means "close to a limit" and a heavy-delegation day
is not a warning (same reasoning as `SubagentPaceView`). `daySidechainShare` is clamped where the other
`sidechainShare` overloads aren't — those feed a tooltip, this one is a bar height.

`Aggregator`'s row order is a deterministic default keyed on `totalTokens`. A view showing `work` or
`$` must **re-sort by the figure it prints**, or the list looks unsorted — under `work` the default
order put 4M above 8.2M on screen.
