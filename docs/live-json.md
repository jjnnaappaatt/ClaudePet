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
  (marked `live`). Today, cost, Codex and the mascot have no fallback: say ClaudePet isn't running.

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

### Gauge (`fiveHour`, `weekly`)

| Field | Type | Unit | Meaning |
|---|---|---|---|
| `fraction` | number | 0…1 | How full the gauge is, as the widget draws it. |
| `resetsAt` | integer or null | epoch s | When the window resets: Claude's own reset when `source` is `server`, else ClaudePet's local window end. Null when the 5h gauge has no active session. |
| `source` | string | — | Where `fraction` comes from, in resolution order: `server` (Claude's real %, from a fresh statusline cache whose window hasn't reset), `fitted` (used ÷ a budget back-solved from Claude's % within the last 14 days, in the unit shown, and not edited by hand since, whether Budget source is Auto or Custom), `anchor` (used ÷ a budget from your own completed windows, which runs high), `plan` (used ÷ a tier-scaled plan estimate), `custom` (used ÷ the stored budget when ClaudePet can't show it is an untouched fit in the unit shown: a budget you typed in, a fit you later edited by hand, a fit made in the other unit, or, under Custom only, a fit older than 14 days; under Auto an expired fit falls to `anchor` or `plan`). Editing a gauge's budget by hand turns that gauge alone from `fitted` to `custom`; the next fit turns it back. |
| `asOf` | integer or null | epoch s | When Claude reported the % (the statusline cache's mtime). Null unless `source` is `server`. |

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
