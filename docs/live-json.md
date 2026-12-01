# live.json — the live snapshot, version 1

ClaudePet writes `~/.claude/claudepet/live.json` from the normal app flow. The Claude Desktop pane
(the jjstack `claudepet` mod) reads it. This page is the contract. The golden example is
`Tests/ClaudePetCoreTests/Fixtures/live.json`, built by `LiveSnapshotTests` from a pinned store; the
mod's tests read a copy of it. Change a field here, in `LiveSnapshot.swift` and in the fixture in one
change, and bump `version` when a field changes meaning or goes away.

## How it is written

- **Atomically.** A temp file in `~/.claude/claudepet/` (directory created first), then `rename`
  over `live.json`. A reader never sees half a file.
- **On every recompute, skipped when nothing changed.** The bytes are compared with
  `generatedAt` and `validUntil` blanked; equal bytes are not rewritten.
- **At least every 5 minutes** from the app's 30 s idle tick, with a fresh `generatedAt`, so a
  reader can tell a quiet ClaudePet from a dead one.
- **Never by `swift test`, a `CLAUDEPET_*` render path or a throwaway diagnostic run**
  (`CLAUDEPET_PANELFIT`, `_OPENDASHBOARD`, `_OPENSETTINGS`, `_NOLIVE`). Only the normal app flow
  installs the writer; `CLAUDEPET_HEARTBEAT` keeps it, which is how the writer is checked.
- **Outside `~/.claude/projects`**, the folder ClaudePet watches, and not one of the side files it
  stats, so a write never triggers a scan.

Keys are sorted and every optional is written as an explicit `null`, never left out. The file holds
absolute epochs only: no countdowns and no relative-age text ("synced 2m ago"), so its bytes hold
still between real changes. A reader computes countdowns from `resetsAt`.

## Reader rules

- **Alive rule.** The file is alive while `now - generatedAt <= 600` (10 minutes). Past that,
  ClaudePet has stopped or crashed: show none of its figures.
- **Source rule.** A gauge is Claude's real % only when `source == "server"`. Label it `live`.
  Every other source is a local estimate: show its % with a `~` prefix.
- **Statusline fallback.** When live.json is dead or missing, the reader may use the statusline
  cache, `/tmp/claude/statusline-usage-cache.json`, under ClaudePet's own rules: it is **fresh**
  while its mtime is at most 30 minutes old, and each window (`five_hour`, `seven_day`) is
  **usable** while `now < resets_at`. A fresh, usable window gives that gauge's real % and reset
  (marked `live`). Every other block has no fallback: say ClaudePet isn't running.
- **Absent block = older writer.** A ClaudePet that knows a block always writes it, as an explicit
  `null` or `[]` when it has no data. A block missing from the file means the running ClaudePet is
  older than the reader: hide that section rather than drawing it empty. `version` stays `1`;
  the gauges' `caption` and every top-level block from `todayByModel` down were added under it.

## Privacy

The file can be read by any process running as you. Since the dashboard blocks were added it holds
**project folder names** (the last path component only, never a full path) and **per-project
spend** for the current billing cycle, besides the figures above. A project that is a home folder
(`/Users/<name>`, `/home/<name>`) or the folder holding the homes (`/Users`, `/home`) is named `~`,
and `/` itself `—`, so neither the account name nor any folder above a project's own is written.

## Fields

Epochs are integer seconds since 1970 UTC, rounded down. Fractions are 0…1.

### Top level

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `version` | integer | — | Contract version. `1` for this page. |
| `generatedAt` | integer | epoch s | When this snapshot was built. Drives the alive rule. |
| `validUntil` | integer | epoch s | ClaudePet's next forced recompute: the earliest instant a figure could change with no new data (an hour, day, window or cycle boundary). Not a liveness deadline; use `generatedAt` for that. |
| `fiveHour` | Gauge | — | The 5-hour session gauge. |
| `weekly` | Gauge | — | The weekly gauge. Independent of `fiveHour` in every field. |
| `today` | Today | — | Today's tokens and the settings that shape them. |
| `cost` | Cost | — | Notional spend. |
| `codex` | array of CodexWindow | — | Codex's own limit windows, short window first. Empty when this Mac has no Codex. |
| `mascot` | Mascot | — | The widget's mascot scene for the same state. |
| `todayByModel` | array of ModelRow | — | Today split by model family, as the widget's models list. `[]` with no usage today. |
| `pace` | Pace | — | The daily-pace baselines. |
| `periods` | Periods | — | The week, calendar-week and billing-cycle totals. |
| `days7` | array of Day | — | The calendar week the widget's 7-day chart draws, oldest first. |
| `hours24` | array of Hour | — | Today in 24 local-hour buckets, as the 24-hour chart draws it. |
| `account` | Account | — | Plan and billing figures for the billing line. |
| `subagents` | Subagents | — | Today's subagent slice and its baselines. |
| `cycleDaily` | array of Day | — | One row per date of the current billing cycle, as the dashboard's cycle calendar draws it. Its `work` and `total` sum exactly to `periods.cycle`; its `usd` sums to it within floating-point rounding. |
| `projects` | Projects | — | This billing cycle split by project. |
| `stats` | Stats or null | — | Claude Code's `/stats` figures. Null when there is no `/stats` cache. |
| `device` | string or null | — | The Mac's coarse thermal state: `nominal`, `fair`, `serious` or `critical`. Null when the writer had no reading. No °C and no CPU %: they change every sample. |

Token figures in the blocks below come in pairs: `work` (input + output, cache excluded) and
`total` (cache reads and writes included). Show the one `today.tokenBasis` names. USD figures are
notional API-equivalent, cache-inclusive, as in Cost. Local days are epochs of local midnight.

### Gauge (`fiveHour`, `weekly`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `fraction` | number | 0…1 | How full the gauge is, as the widget draws it. |
| `resetsAt` | integer or null | epoch s | When the window resets: Claude's own reset when `source` is `server`, else ClaudePet's local window end. Null when the 5h gauge has no active session. |
| `source` | string | — | Where `fraction` comes from, in resolution order: `server` (Claude's real %, from a fresh statusline cache whose window hasn't reset), `fitted` (used ÷ a budget back-solved from Claude's % within the last 14 days, in the unit shown, and not edited by hand since, whether Budget source is Auto or Custom), `anchor` (used ÷ a budget from your own completed windows, which runs high), `plan` (used ÷ a tier-scaled plan estimate), `custom` (used ÷ the stored budget when ClaudePet can't show it is an untouched fit in the unit shown: a budget you typed in, a fit you later edited by hand, a fit made in the other unit, or, under Custom only, a fit older than 14 days; under Auto an expired fit falls to `anchor` or `plan`). Editing a gauge's budget by hand turns that gauge alone from `fitted` to `custom`; the next fit turns it back. |
| `asOf` | integer or null | epoch s | When Claude reported the % (the statusline cache's mtime). Null unless `source` is `server`. |
| `caption` | Caption | — | The figures under the bar. Built from this gauge's own window only. |

### Caption (`fiveHour.caption`, `weekly.caption`)

The widget prints "`value` / `budget` · `remaining` left" for a local estimate, and "`used…` used
this window" when `source` is `server`. Both are carried. `value`, `budget` and `remaining` are in
**gauge units**: when `weighted` is true they are model-weighted (Sonnet-equivalent) work tokens,
so they do not match the raw `used…` figures. `used…` are the raw figures on both bases.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `unit` | string | — | `tokens` or `usd`: the gauge's unit. |
| `weighted` | boolean | — | True when `unit` is `tokens` and tokens are weighted by model cost. |
| `value` | number | gauge unit | What the gauge counts as used in this window. |
| `budget` | number or null | gauge unit | The denominator the gauge divides by. Null when `source` is `server`: Claude gives a %, not a cap. |
| `remaining` | number or null | gauge unit | `max(0, budget − value)`. Null when `budget` is. |
| `usedWork` | integer | tokens | Work tokens used in this window, never weighted. |
| `usedTotal` | integer | tokens | Total tokens used in this window, never weighted. |
| `usedUSD` | number | USD | Notional spend in this window. |
| `blockStartedAt` | integer or null | epoch s | 5h: when the active session's first turn landed, null with no session. Weekly: always null. |

**Burn rate is not in the file**: it moves every second and would break byte stability. The widget
shows it for the 5h gauge only; compute it as `usedWork` (or `usedTotal`, `usedUSD`) ÷ hours since
`blockStartedAt`, with the hours floored at 1/60 (one minute).

### Today

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `workTokens` | integer | tokens | Today's input + output tokens, cache excluded. |
| `totalTokens` | integer | tokens | Today's tokens with cache reads and writes included. |
| `tokenBasis` | string | — | `work` or `total`: which of the two the user chose to see. Show that one. |
| `countRepeatedLogLines` | boolean | — | True when every logged line is counted (Claude Code's `/stats` figure), which reads about 2–3× the deduplicated one. |
| `includeSubagents` | boolean | — | True when subagent (sidechain) turns are counted in the figures. |

### Cost

All amounts are **notional API-equivalent** USD at list prices, always cache-inclusive, whatever
`tokenBasis` says. Not a bill.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `todayUSD` | number | USD | Today. |
| `weekUSD` | number | USD | The current weekly-limit window. |
| `cycleUSD` | number | USD | The current billing cycle. |
| `cycleStart` | integer or null | epoch s | When the billing cycle started. |
| `cycleResetsAt` | integer or null | epoch s | When the billing cycle resets. |

### CodexWindow

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `windowMinutes` | integer | minutes | The window's length: 300 for 5 hours, 10080 for a week. |
| `utilization` | number | 0…100 % | Codex's own utilization. 0 once the window has reset. |
| `resetsAt` | integer | epoch s | When the window resets (or reset). |
| `recordedAt` | integer | epoch s | When Codex reported this reading. Its freshness, not the file's. |
| `workTokens` | integer or null | tokens | Work tokens spent in the window (cache excluded), or null when unknown. Null once the window has reset. |
| `hasReset` | boolean | — | The window has ended and Codex hasn't reported since. Shown at 0%, as the widget shows it. |

### Mascot

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `emotion` | string | — | The pet's mood, from the 5h gauge: `sleeping` (no session), `celebrating`, `happy`, `content`, `neutral`, `focused`, `worried`, `alarmed`, `exhausted`, emptiest to fullest. |
| `ground` | string | — | The terrain, from the weekly gauge: `lush`, `grassy`, `dry`, `sparse`, `cracked`, emptiest to fullest. |
| `weather` | string | — | The sky, from the mood: `clearSky`, `sunny`, `partlyCloudy`, `cloudy`, `overcast`, `drizzle`, `storm`, `heavyStorm`. Present even when `sky` is null. |
| `grid` | 16 arrays of 16 integers | palette index | Pet and ground on one lattice, rows top to bottom. The static resting face for `emotion`, never an animation frame or the user's custom images; the pet wins a shared cell (they never share one). 0 is transparent. |
| `sky` | 22 arrays of 16 integers, or null | palette index | The static weather frame for `weather`, drawn behind and above the 16×16 grid (bottom-aligned). Null when weather effects are off. |
| `palette` | object | `#RRGGBB` | Palette index, as a string key, to colour. Covers every non-zero index `grid` and `sky` can hold. |

### ModelRow (`todayByModel`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `family` | string | — | Model family: `fable`, `opus`, `sonnet`, `haiku` or `other`. |
| `workTokens` | integer | tokens | Today's work tokens on this family. |
| `totalTokens` | integer | tokens | Today's total tokens on this family. |
| `costUSD` | number | USD | Today's notional spend on this family. |
| `unpriced` | boolean | — | True when a model in this family has no price, so `costUSD` undercounts. |

### Pace

The mean of the last `baselineDays` **prior active** days (today excluded by date; a day with no
usage takes no slot). 0 when there is no history. The pace bar is today ÷ this average, clamped to
full; today is `today.workTokens` / `today.totalTokens` / `cost.todayUSD`.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `avgWork` | number | tokens | A usual day's work tokens. |
| `avgTotal` | number | tokens | A usual day's total tokens. |
| `avgUSD` | number | USD | A usual day's notional spend. |
| `baselineDays` | integer | days | How many prior active days the means cover at most: 30. |

### Periods

Each of `week`, `calendarWeek` and `cycle` is an Amount `{work, total, usd}` (tokens, tokens, USD).

| Field | Meaning |
|---|---|
| `week` | The current weekly-limit window (the rate-limit week, not the calendar week). The widget's "Week" figure. |
| `calendarWeek` | The calendar week `days7` covers. |
| `cycle` | The current billing cycle. The widget's "Cycle" figure. |

### Day (`days7`, `cycleDaily`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `date` | integer | epoch s | Local midnight starting the day. Match today by date; there is no `isToday`. |
| `work` | integer | tokens | Work tokens that day. |
| `total` | integer | tokens | Total tokens that day. |
| `usd` | number | USD | Notional spend that day. |
| `subWork` | integer | tokens | The subagent (sidechain) slice of `work`. |
| `subTotal` | integer | tokens | The subagent slice of `total`. |

### Hour (`hours24`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `hour` | integer | 0…23 | Local hour of today. |
| `work` | integer | tokens | Work tokens in that hour. |
| `total` | integer | tokens | Total tokens in that hour. |
| `usd` | number | USD | Notional spend in that hour. |

### Account

The widget's billing line shows the API value as a multiple of what was paid: `cost.cycleUSD ÷
(monthlyPriceUSD + creditSpentUSD)`, rounded to a whole number, when that sum is above 0.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `plan` | string | — | The plan's display name, e.g. `Max 5×`. `—` when unknown. |
| `monthlyPriceUSD` | number | USD | What the user pays per billing cycle, as set in Settings (seeded from the plan). 0 when unknown. |
| `creditSpentUSD` | number | USD | Usage credits spent this cycle, as entered in Settings. |
| `creditLimitUSD` | number | USD | The monthly usage-credit limit, as entered. |
| `creditBalanceUSD` | number | USD | The usage-credit balance, as entered. |

### Subagents

Today's subagent (sidechain) slice and its baselines, worked out like Pace but over each prior
active **subagent** day. The per-day share comes from `days7`'s `subWork`/`subTotal`. All 0 when
`today.includeSubagents` is false.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `subWork` | integer | tokens | Today's subagent work tokens. |
| `subTotal` | integer | tokens | Today's subagent total tokens. |
| `avgSubWork` | number | tokens | A usual subagent day's work tokens. |
| `avgSubTotal` | number | tokens | A usual subagent day's total tokens. |
| `avgSubUSD` | number | USD | A usual subagent day's spend, approximated as each day's cost × its subagent share of tokens on the chosen basis. |

### Projects

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `window` | string | — | Always `cycle`: the current billing cycle. The app's own dashboard lists all-time projects; the file carries this cycle's. |
| `rows` | array | — | **Every** project of the cycle, grouped by project directory as the app groups them, so the rows' `work` and `total` sum exactly to `periods.cycle` and their `usd` within floating-point rounding. Sort by the chosen basis and cut where you like ("top 8 + N more"). |
| `rows[].name` | string | — | The folder's own name, never a path, never containing `/`. `~` for a home folder or the folder holding the homes, never the account name. `—` when the transcript recorded none, and for `/`. Two projects can share a name. |
| `rows[].work`, `.total`, `.usd` | integer, integer, number | tokens, tokens, USD | The project's slice of the cycle. |

### Stats

Claude Code's `/stats` "All time" figures, exactly as `/stats` would print them. **Its days are UTC
days**, written as `YYYY-MM-DD` strings, not local epochs: `/stats` cuts days at UTC midnight.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `isLive` | boolean | — | True when turns newer than Claude Code's cache are folded in; false when this is the cache alone. |
| `models` | array | — | `{model, workTokens, totalTokens}` per raw model id, heaviest first by work tokens. `totalTokens` includes cache. |
| `sessions` | integer | — | Sessions. |
| `messages` | integer | — | Messages. |
| `activeDays` | integer | days | Days with any message. |
| `totalDays` | integer | days | First session to latest activity, inclusive. |
| `currentStreak` | integer | days | Consecutive active UTC days ending today; 0 when today has no message yet. |
| `longestStreak` | integer | days | The longest run of active days. |
| `longestSession` | object or null | — | `{durationSeconds, messages, startedAt}`: whole seconds rounded down, a count, epoch s. |
| `firstSessionAt` | integer or null | epoch s | When the first session started. |
| `mostActiveDay` | string or null | UTC date | The day with the most messages. |
| `peakHour` | integer or null | 0…23 | The local hour most sessions start in. |
| `favouriteModel` | string or null | — | The raw model id with the most tokens including cache; it matches a `models[].model`. |
| `heatmap` | array of `[date, count, level]` | — | Active days of the last 371 UTC days (53 weeks), oldest first: the UTC date string, its message count, and `/stats`' shading level 1…4 (quartiles over the whole history, so the reader cannot recompute them from this window). A day not listed is level 0. |
