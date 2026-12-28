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
- **In practice about every 30 s while the app runs.** The snapshot is built on every recompute and
  every 30 s tick, and it carries the header's °C, CPU % and memory, which the app samples
  every 15 s and which move on most samples. So most ticks change the bytes and rewrite the file;
  the byte compare still skips a tick on which nothing moved. A figure is at most one tick (30 s)
  behind the header.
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
  the gauges' `caption` and `limited`, every top-level block from `todayByModel` down,
  `deviceTempC`, `deviceCPUPercent`, `deviceSystemCPUPercent`, `deviceMemoryUsedBytes`,
  `deviceMemoryTotalBytes` and `mascot.animation` were added under it. Without
  `mascot.animation`, draw the static `grid` and `sky`. Without `limited`, draw both gauges.
- **No-limit rule.** When a gauge's `limited` is `false`, the account's plan has no such limit
  (today: `fiveHour` on Ultra, which has a weekly limit only). Draw no gauge for it, as the widget
  does. Its other fields are still written, as the local estimate, so an older reader that ignores
  `limited` draws what it drew before.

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
| `fiveHour` | Gauge | — | The 5-hour session gauge. `limited` is false on a plan with no 5-hour limit. |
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
| `device` | string or null | — | The Mac's coarse thermal state: `nominal`, `fair`, `serious` or `critical`, as the widget header shows it. Null when the writer had no reading. |
| `deviceTempC` | integer or null | °C | The header's temperature: macmon's average CPU temperature when macmon is installed and running, else the hottest reading of the first sensor tier that has one — die sensors (`tdie`), else package/device (`tdev`), else anything named like a CPU, SoC or GPU sensor — ignoring readings outside 10–130 °C, rounded to whole degrees exactly as the header prints it ("71°C"). Null when the Mac's sensors can't be read (the header then shows the state alone) or there is no reading. |
| `deviceCPUPercent` | number or null | % of one core | ClaudePet's **own** CPU use over the last sample, taken every 15–20 s (a 15 s timer with 5 s tolerance), not the Mac's: 100 is one full core and it can exceed 100. Unrounded. The header no longer prints it; a reader that knows `deviceSystemCPUPercent` shows that instead. Null before the first two samples or with no reading. |
| `deviceSystemCPUPercent` | number or null | % of the whole Mac | The header's CPU figure, 0…100 over the last 15 s: macmon's `cpu_usage_pct` (weighted by clock speed), else the kernel's plain busy share. Unrounded; print it as the header does: `CPU <1%` when above 0 and below 1, else `CPU ` + the value rounded to a whole number + `%`. Null before the first two samples or with no reading. |
| `deviceMemoryUsedBytes` | integer or null | bytes | Memory in use, macmon's figure or the same formula read from the kernel. Print in binary gigabytes, as the header's tooltip does: `RAM 19.3/24 GB`. `null` until the first sample, or if the kernel's counters could not be read. |
| `deviceMemoryTotalBytes` | integer or null | bytes | The Mac's installed memory. `null` until the first sample. |

Token figures in the blocks below come in pairs: `work` (input + output, cache excluded) and
`total` (cache reads and writes included). Show the one `today.tokenBasis` names. USD figures are
notional API-equivalent, cache-inclusive, as in Cost. Local days are epochs of local midnight.

### Gauge (`fiveHour`, `weekly`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `limited` | boolean | — | True when the account's plan enforces this window. False only for `fiveHour` on a plan without a 5-hour limit (Ultra, named by `planDisplayName` in `~/.claude.json` on a tier that agrees with it; see `plan`), unless Claude itself reports a usable 5-hour window. The widget draws no gauge when it is false, and a reader shouldn't either. Always true for `weekly`. |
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
| `emotion` | string | — | The pet's mood, from the 5h gauge, or from the weekly gauge when `fiveHour.limited` is false: `sleeping` (no session), `celebrating`, `happy`, `content`, `neutral`, `focused`, `worried`, `alarmed`, `exhausted`, emptiest to fullest. |
| `ground` | string | — | The terrain, from the weekly gauge: `lush`, `grassy`, `dry`, `sparse`, `cracked`, emptiest to fullest. |
| `weather` | string | — | The sky, from the mood: `clearSky`, `sunny`, `partlyCloudy`, `cloudy`, `overcast`, `drizzle`, `storm`, `heavyStorm`. Present even when `sky` is null. |
| `grid` | 16 arrays of 16 integers | palette index | Pet and ground on one lattice, rows top to bottom. The static resting face for `emotion`, never an animation frame or the user's custom images; the pet wins a shared cell (they never share one). 0 is transparent. |
| `sky` | 22 arrays of 16 integers, or null | palette index | The static weather frame for `weather`, drawn behind and above the 16×16 grid (bottom-aligned). Null when weather effects are off. |
| `palette` | object | `#RRGGBB` | Palette index, as a string key, to colour. Covers every non-zero index `grid`, `sky` and `animation` can hold. |
| `animation` | Animation | — | How the widget animates this scene. Depends only on `emotion`, `ground`, `weather` and whether weather effects are on, so it changes only when the scene does. |

### Animation (`mascot.animation`)

The widget's pet and sky move; `grid` and `sky` are their still frames. This block is what a reader
needs to move them the same way. It is built from the code the widget draws with
(`MascotMachine`, `WeatherEngine.motion`), so the two cannot drift.

**Reduced motion.** When the reader's platform asks for reduced motion, or its view is hidden, draw
the still `grid` and `sky` and run nothing: the widget pauses both layers then. When it resumes,
continue from where it stopped rather than catching up.

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `fps` | number | frames/s | The widget's draw rate: 15. The frames below are timed in seconds, so this is how often to redraw, not how long a frame lasts. At 15 the fastest rain (`WeatherEngine.maxRainRowsPerSecond`, 13.8 rows/s) moves under one row per frame; at `lowPowerFps` it moves up to 2.3 rows a frame, so drops skip rows there, as they do in the widget. |
| `lowPowerFps` | number | frames/s | The draw rate under Low Power Mode: 6. |
| `maxStepSeconds` | number | s | Clamp each redraw's elapsed time to this (0.5), for the pet and the sky, so a stalled or resumed view doesn't fast-forward. |
| `frames` | array of 16×16 arrays | palette index | Distinct pet-over-ground frames, on `grid`'s lattice and palette. Frame 0 is `grid`. |
| `states` | object | — | One entry per idle state (`sit`, `blink`, `walk`, `hop`, `glance`), always all five: `{frames: [index…], seconds}`, the frames to show in order and how long each shows. |
| `next` | array of `{state, below}` | — | The odds of the next state, as cumulative bounds. When a state's last frame has shown for its `seconds`, roll a uniform number in [0, 1) and play the first row whose `below` exceeds it. The last `below` is 1. |
| `sky` | Sky or null | — | The sky's simulation. Null when weather effects are off; draw no sky then. |

**Playing the pet.** Start in `sit` at frame 0. Each redraw, add the clamped elapsed time to an
accumulator; while it is at least the current state's `seconds`, subtract that, step to the next
frame, and when the state's frames run out pick the next state from `next` and start it at its first
frame. When the file's mood changes, keep the current state and frame position (clamped to the new
state's frame count) and switch to the new `frames`, `states` and `next`: the widget swaps the face
mid-action rather than restarting it. That is why `states` lists all five even when this mood's
`next` can't pick some of them. The widget rolls with a xorshift64 generator (shifts 13, 7, 17)
seeded with `0xC1A0DE` at launch, `roll = (next() mod 1000) / 1000`; a reader need not match its
sequence, only its odds. Never seed from the clock if you want two runs to agree.

### Sky (`mascot.animation.sky`)

The sky is particles, not a loop of frames: rain falls at random columns and each cloud drifts at
its own speed. So the file carries the simulation, and the reader runs it on the same 16-wide,
22-tall lattice as `mascot.sky`, bottom-aligned behind the pet. Draw back to front: sun, clouds,
rain, bolt. Cells off the lattice are skipped; positions are floored to whole cells.

`motion` is this weather's:

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `sun` | boolean | — | Draw the sun (`sprites.sun`). |
| `raysPerSecond` | number or null | 1/s | When set, also draw `sprites.rays` while `floor(t × raysPerSecond)` is even, `t` the seconds animated so far: they twinkle. Null: no rays. |
| `clouds` | array of `{x, y, vx, dark, big}` | cells, cells/s | Each cloud's starting column and row, and its drift in columns per second (negative is left). Each redraw, `x += vx × dt`; past `16 + wrapMargin` it jumps to `−wrapMargin`, below `−wrapMargin` to `16 + wrapMargin`. Drawn at `(floor(y), floor(x))` plus each offset of `sprites.cloud` (and `sprites.cloudBig` when `big`), in `inkCloudDark` or `inkCloudLight`. |
| `rain` | object or null | — | `{drops, rowsPerSecond, jitter, tall}`. Seed `drops` drops at a uniform column in [0, 16) and row in [0, 22), each falling at `rowsPerSecond × u`, `u` uniform in [2 − `jitter`, `jitter`). Each redraw, `y += speed × dt`; past row 22 a drop restarts at a uniform row in [−`respawnAbove`, 0) and a fresh uniform column, keeping its speed. Drawn at `(floor(y), floor(x))` in `inkRain`, plus the row above when `tall`. Null: no rain. |
| `lightning` | object or null | s | `{firstAfter, everyMin, everyMax, flashSeconds}`. The first flash comes `firstAfter` seconds after the weather starts, each next one a uniform `everyMin`…`everyMax` seconds later, and each shows `sprites.bolt` in `inkBolt` for `flashSeconds`. Null: no lightning. |

`sprites` never changes with the weather: `sun`, `rays` and `bolt` are absolute `[row, col]` cells;
`cloud` and `cloudBig` are `[row, col]` offsets from a cloud's cell; `wrapMargin` and `respawnAbove`
are as used above; `inkSun`, `inkCloudLight`, `inkCloudDark`, `inkRain` and `inkBolt` are palette
indices. The one-shot moments (the confetti burst when a session starts, the forced strike when the
session crosses into `alarmed`) are events, not weather, and are not in the file.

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
| `plan` | string | — | The plan's display name, e.g. `Max 5×` or `Ultra`: Claude's own `planDisplayName` when `~/.claude.json` has one, else named from the rate-limit tier. A name that only comes on one tier is dropped when the tier contradicts it (`Ultra` beside a non-20× tier is a stale name after a downgrade), and the tier names the plan instead. `—` when unknown. |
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
