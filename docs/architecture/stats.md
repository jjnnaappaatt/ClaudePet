# Claude Code's /stats figures

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Claude Code's /stats figures

**`MetricsStore.stats` is what `/stats` would print right now: the cache plus a live fold-in.**
`~/.claude/stats-cache.json` is written **only when the `/stats` dialog is opened** — nothing else
refreshes it (confirmed in Claude Code's bundle: `Stats cache saved successfully` is logged from the
dialog's load path). It sat at 17 Sep through 34 days of daily use. Claude Code never shows that stale
file itself: on open it folds every day after `lastComputedDate` in from the transcripts, then adds
today. `StatsReplica` does the same, and `StatsSnapshot.merge` joins the two the way Claude Code's own
merge (`Yd`) does.

**It is an exact port, not an estimate — and an earlier version of this file said it couldn't be done.**
"Don't try to recompute it; every rule lands 3–7% off" was true of every rule tried then. The two that
were missing: **a transcript over 100 MiB is read from its last 100 MiB only** (dropping the first
partial line), and **days are UTC** (`toISOString()`), not local. With those, validated by opening
`/stats` against a backed-up 17 Sep cache: **30 of 30 days matched exactly** on messages, sessions and
per-model tokens, and the whole span to the unit — 479 sessions, 110,720 messages, 54,093,080 tokens.
Leaving out the tail rule alone made the delta **12.7% high**. The full rule list is on `StatsReplica`;
each one is pinned by `StatsReplicaTests`, and the tail and sidechain rules were mutation-checked.

**Re-validate after a Claude Code update that touches `/stats`.** The port follows v2.1.303. Copy the
cache, open `/stats` in a terminal, and compare the difference between the two copies against
`CLAUDEPET_STATSDELTA=<first day after the old copy's lastComputedDate>` — it must match except for
today, which the new cache doesn't hold yet. Find the rules in the bundle with
`strings $(which claude)` around `stats-cache.json` (`Fo` is the aggregation, `tSt` the tail reader).

Note what this means for ClaudePet's own accounting: `/stats` does **no dedup** (every repeated log line
counts) and never counts `subagents/workflows/` agents. The panel follows `/stats`; every other figure on
the dashboard is ClaudePet's own. Don't "fix" either toward the other.

**Claude Code prints two different figures under "Total tokens", ~200× apart.** Its terminal `/stats`
shows `in + out + cache read + cache write` (87.6b on 21 Oct, of which cache reads were 85.0b); its
desktop app shows `in + out` (287.4M). ClaudePet follows the app. "ClaudePet says 287M, /stats says 87.6b"
is two definitions, not a discrepancy.

Cost, measured: the cold fold-in over a 34-day-stale cache read 5.2 s / **136 MB peak**; today alone is
0.8 s / 50 MB. Refreshes are incremental (an append parses only the new lines) and at most one per
`MetricsStore.statsRefreshInterval` (60 s), except that a file **over** 100 MiB is re-read whole — its
window slides as it grows. That interval is the CPU dial. Don't read the per-file chunks in a `while`
condition: `readData` autoreleases, and outside the pool all 2,223 chunks stayed live — a 3.8 GB peak.

**The desktop app's Code tab `/stats` is a different figure — don't chase it.** It runs Claude Code's
"storageV5" mode (its own bundled CLI, e.g. 2.1.304 under `~/Library/Application Support/Claude/claude-code/`),
which keeps its stats cache in the app's state store, **not** `~/.claude/stats-cache.json`, and lists
transcripts through that store. Measured 21 Oct: 507 sessions, 93/136 days, 2.4M in / 51.9M out, against
the terminal's 1,249 / 146/167 / 288M. Its session count and span match `/stats`' rules applied to
**only the transcripts still on disk** (510 sessions, first day 8 Jun, peak hour 16:00), so it has lost
everything Claude Code already cleaned up; its token totals matched no file-based rule tried (closest
2.4M / 45.2M, no tail cap + dedup), so it also reads different content. The aggregation code itself is
identical in both builds. ClaudePet mirrors the terminal `/stats` — the one with full history.

**The one thing ClaudePet can't fix is a cache older than `cleanupPeriodDays` (30 by default).** Claude
Code deletes old transcripts, so days it hasn't folded in by then drop out of `/stats` for good — and out
of this panel, which mirrors it. When the 17 Sep cache was refreshed on 21 Oct, 18–20 Sep were already
partly gone. Past 21 days the panel's `/stats` tag turns into an amber "open /stats · Nd".

Traps:

- **`costUSD` is present and always 0.** `PricingTable` remains the source for every `$`.
- **`lastComputedDate` is a bare `"2026-10-20"` — a UTC date.** Convert with `StatsDay` (pure
  arithmetic), never `Calendar.current`: under the Thai Buddhist calendar today's `year` is **2569**,
  and a comparison against it once silently stopped the live figures from ever updating.
- **A delta is only valid against the watermark it was computed for** (`StatsDelta.fromDay`). When
  `/stats` is opened, the cache absorbs the delta's days; `merge` drops the old delta rather than count
  them twice, and the panel is briefly the bare cache until the next fold-in lands.
- **"Longest session" is by wall-clock duration** (28d 22h here), as `/stats` picks it, not by messages.
