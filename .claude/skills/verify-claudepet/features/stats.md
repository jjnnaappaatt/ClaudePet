# /stats panel

The dashboard's `/stats` card shows what Claude Code's terminal `/stats` would print right now. That
is `~/.claude/stats-cache.json` plus a live fold-in of every day since its `lastComputedDate`.

## Sub-features

- `stats-delta`: the fold-in for the days after a given date matches what `/stats` adds.
- `stats-card`: the card renders the merged figures, and an amber "open /stats · Nd" tag appears once the cache is 21 or more UTC days old (`age >= staleAfterDays`); younger, the tag is a plain grey `/stats`.

## How to get to it (user POV)

- Open the dashboard. The `/stats` card is on the right.

## Driving it with verify.sh

Preconditions: `$S doctor` prints OK, and `~/.claude/stats-cache.json` exists.

- **Delta.** Run `$S run stats-delta CLAUDEPET_STATSDELTA=<day after lastComputedDate>`. Exit 0, and the log holds one JSON object with exactly the keys `days` ({UTC date: messages}, main transcripts only), `messages` (= the sum of `days`), `sessions` (one total, not per day), `models` ({model id: [input, output]}, non-empty on any day with assistant turns) and `work` (= the sum of every `models` pair). Every `days` key is on or after the given date. A date that doesn't parse falls into the normal app flow and prints no JSON.
- **Card.** Run `$S run stats-card CLAUDEPET_DASHBOARD=@ART@/d.png CLAUDEPET_DASHSIZE=1400x900 CLAUDEPET_REAL=1`. The `/stats` card shows the totals and its freshness tag.

## Gotchas

- Days are **UTC**. Pass the date as `YYYY-MM-DD` in UTC, not in local time and never in the Buddhist calendar year.
- To validate against Claude Code itself, follow "Re-validate after a Claude Code update" in `docs/architecture/stats.md`: copy the cache, open `/stats`, and compare. That needs a terminal, so this map can't do it headlessly.
- `/stats` doesn't dedup, so its figures legitimately differ from the rest of the dashboard.
