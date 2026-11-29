# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

```bash
swift test                          # full data-engine suite (Swift Testing, no XCTest)
swift test --filter AutoPeakTests   # one suite; --filter also matches a single test name
./bundle.sh                         # debug build → ClaudePet.app (ad-hoc signed)
./bundle.sh release                 # release build → ClaudePet.app
open ClaudePet.app
./release.sh                        # version check + swift test + bundle + dist/ClaudePet-<v>.dmg
```

There are no external dependencies (`Package.swift` declares none), so `swift test` works offline
immediately after cloning. CI (`.github/workflows/test.yml`) runs `swift test` on macOS 15 / Swift 6 on every push to main, and on a PR
only when it touches `Package.swift`, `Package.resolved`, `Sources/`, `Tests/` or `.github/` (selection in `.github/scripts/ci-select.sh`).

`swift-tools-version: 6.0`, but every target sets `.swiftLanguageMode(.v5)` — don't assume Swift 6
strict-concurrency diagnostics are on.

### Headless UI verification (no screen-recording permission needed)

`AppDelegate` checks env vars at launch, renders a SwiftUI view to PNG via `ImageRenderer`, and
exits. Use this instead of screenshots to check UI changes:

```bash
CLAUDEPET_SNAPSHOT=/tmp/w.png ./ClaudePet.app/Contents/MacOS/ClaudePet   # widget, sample data
CLAUDEPET_SNAPSHOT=/tmp/w.png CLAUDEPET_REAL=1 ...                       # real ~/.claude data
CLAUDEPET_LAYOUT=vertical CLAUDEPET_SCALE=1.5 ...                        # override without touching saved prefs
CLAUDEPET_BASIS=total ...           # render work-vs-total side by side, saved pref untouched
CLAUDEPET_UTIL=96,40 ...            # fake statusline utilization → force gauge/weather/mood states
CLAUDEPET_CODEX=47 ...              # fake the Codex row: "<pct>[,<age_seconds>]", or "none" for a
                                    # machine without Codex. Writes its own temp file — never point
                                    # anything at the live /tmp/claude/codex-usage-cache.tsv.
CLAUDEPET_STATSDELTA=2026-09-18 ... # print what StatsReplica adds on top of a /stats cache whose
                                    # last day is the day before, as JSON, and exit — the check that
                                    # the port still agrees with Claude Code (see "/stats figures")
CLAUDEPET_HANDLES=1 ...             # force resize grips visible
CLAUDEPET_DEVICE=88,serious,3 ...   # fake the header's device readout: "<°C|none>,<state>,<cpu%>"
CLAUDEPET_NOLIVE=1 ...              # ignore the statusline + drop the calibration anchor, so the
                                    # local-history budget estimate is what you're looking at
```

**The snapshot path cannot see the widget panel's size.** `ImageRenderer` draws the content at its
own ideal size and never asks the panel, so a panel stuck 184pt short of its content — header and
footer clipped in the real app — rendered perfectly here. `CLAUDEPET_PANELFIT=1` runs the normal app
flow, waits for the first scan, and prints `OK` or `FAIL: panel is Npt off its content`. Run it after
anything that changes how the panel is sized or when the content's height changes.

```bash
CLAUDEPET_DASHBOARD=/tmp/d.png ...                  # the dashboard window's view
CLAUDEPET_DASHBOARD=/tmp/d.png CLAUDEPET_DASHSIZE=900x800 CLAUDEPET_REAL=1 ...   # at its minimum
CLAUDEPET_DASHBOARD=/tmp/d.png CLAUDEPET_DASHSCALE=2 ...  # retina capture for docs only; default 1 keeps px == pt for measuring
```

`DashboardView` is layout-driven, so unlike the widget it has no intrinsic size — the snapshot path
wraps it in an explicit `.frame`, and `CLAUDEPET_DASHSIZE` sets that. Always re-check the **minimum**
size with `CLAUDEPET_REAL=1`: the sample data's short project list hides overflow that real data
(8 rows plus a "+N more" line) exposes. Guessing the minimum was wrong twice — 620 cut the billing
footer off entirely, 740 fit the sample and still clipped on real data.

`CLAUDEPET_OPENDASHBOARD` is the dashboard's equivalent of `CLAUDEPET_OPENSETTINGS`: it drives the
real expand-button flow and reports the things that fail *silently* rather than erroring — whether
the window can go full screen, whether ⌃⌘F is actually wired, whether `contentMinSize` stuck, and
whether the widget gets out of the way and comes back.

Other paths: `CLAUDEPET_SETTINGS` (Settings view), `CLAUDEPET_MASCOT` (all mascot frames),
`CLAUDEPET_ICON` (1024px icon master), `CLAUDEPET_HEARTBEAT` (writes metrics JSON per recompute —
today's tokens plus both Auto budgets and `budgetBasisDescription`, the only way to check those
against real data since Settings isn't on screen; note `CLAUDEPET_NOLIVE` pairs with it, and unlike
the snapshot vars it runs in the normal app flow rather than rendering and exiting),
`CLAUDEPET_OPENSETTINGS` (diagnoses the real gear→Settings activation flow).

## Two hard constraints

From `CONTRIBUTING.md` — these are why the app is trustworthy, not style preferences:

1. **Local files only.** Reads `~/.claude/projects/**/*.jsonl`, `~/.claude.json`, and optionally
   `/tmp/claude/statusline-usage-cache.json`, `/tmp/claude/codex-usage-cache.tsv`, `~/.claude/stats-cache.json`,
   and Codex's own rollouts in `~/.codex/sessions` (`CodexRolloutReader`). Never reads the OAuth token, never makes a network
   request. A feature needing data that isn't already local is out of scope. The one non-file read
   is the Mac's temperature sensors (`DeviceMonitor`, private IOKit API via `dlsym`) — on-device,
   and it degrades to `ProcessInfo.thermalState` if the symbols go away. Outside the `CLAUDEPET_*`
   verification hooks ClaudePet writes exactly one file, `~/.claude/claudepet/live.json`
   (`LiveSnapshotWriter`, contract in `docs/live-json.md`), and nothing else.
   `.claude/hooks/no-network.sh` flags any networking API written into `Sources/` (PostToolUse);
   extend its pattern, don't silence it.
2. **Original art only.** The mascot is code-drawn in `MascotArt.swift` / `PixelMatrixRenderer.swift`
   as an homage to Clawd. Don't bundle third-party art.

## Architecture

Two SwiftPM targets: `ClaudePetCore` (pure Swift — no AppKit/SwiftUI, fully unit-testable) and
`ClaudePet` (the executable: SwiftUI + AppKit). Tests only cover Core.

### Data pipeline

`FileWatcher` (FSEvents, 0.25s debounce) → `UsageScanner` (actor; per-file `(mtime, size)` cache so
only changed files re-parse) → `JSONLParser` (streams 1 MB chunks per file — transcripts reach
100 MB+, so never `Data(contentsOf:)`) → `Deduplicator` → `Aggregator` + `FiveHourBlockEngine` +
`WeeklyWindowEngine` → `MetricsStore` → SwiftUI.

### MetricsStore

`@MainActor @Observable`, the single view model. `recompute()` re-aggregates `lastEntries` against a
fresh `now` with the current config — cheap, no disk hit. A 30s timer calls it so the 5h/day/week/
cycle windows roll to empty on the clock while the user is idle, not only when a token is logged.

### Read before touching an area

Each file below is the long story — measured traps and the reason behind each invariant. Read the one
for the area you are changing before you change it; the line after it is the rule you must not break
even without reading further.

- `docs/architecture/memory-and-cpu.md` — scan pipeline, memory high-water mark, dedup, CPU. Peak
  memory and scan CPU regress silently (identical output); `AllocationTests`, `InFileDedupTests`,
  `DeltaScanTests` are the only guards. **Check `countRepeatedLogLines` before diagnosing any figure
  that looks too large**, and dedupe a verification walk by inode.
- `docs/architecture/gauges.md` — the gauge value chain: server % → fitted budget → anchor → plan →
  custom. The 5h and weekly gauges are independent everywhere; never call `calibrateLimits` from
  `recompute()`.
- `docs/architecture/token-bases.md` — work vs total vs weighted tokens, Codex's gross input, the
  weekly window vs the calendar week, the daily baselines. `TokenBasis` is display-only.
- `docs/architecture/pricing.md` — `PricingTable` overrides are first-match-wins; `throughDate` is
  read on a Gregorian calendar.
- `docs/architecture/mascot.md` — pet and sky are the 5h session, ground is the week; art distinctness.
- `docs/architecture/breakdowns.md` — group projects by `projectDir`, never `cwd`; every breakdown
  sums exactly to its own headline total.
- `docs/architecture/stats.md` — the `/stats` panel is an exact port of Claude Code's; never
  `Calendar.current` for its days (UTC, Buddhist calendar here).
- `docs/architecture/app-layer.md` — `FloatingPanel` flags are load-bearing; never `.opacity` a
  `Theme` text colour; dashboard layout traps and the sizes to measure at (900×800, 1990×820).

## Conventions

**Adding a setting on `MetricsStore`** — follow `weeklyResetWeekday` exactly: a `public var` with a
default, a `Key` constant, a load line in `loadConfig()`, a save line in `saveConfigAndRecompute()`.
Optional settings presence-check `defaults.object(forKey:)` on load and `removeObject(forKey:)` on
save when nil (see `billingCycleDayOverride`) — never persist a sentinel.

**Tests must be deterministic.** Anything touching `Date()`/`Calendar.current` without a pinned
reference can pass or fail depending on when the suite runs — this has already caused a real flaky
failure. Inject a fixed `now`/`calendar` (see `AggregatorTests`, `WeeklyWindowTests`), or where the
code always calls `Date()` internally, pin the *config* instead (see
`AutoPeakTests.pinWeeklyAnchorFarFrom`). Tests build entries via `TestSupport.entry(...)` and use
fresh throwaway `UserDefaults` suites.

**`ingestForTesting` bypasses the scanner, so it cannot cover the wiring.** Every `MetricsStore` test
used it, which left `refresh()`'s single `deduplicated:` argument unprotected: inverting it triples
every figure in the app and the whole suite stayed green. `MetricsStore(scannerRoot:)` exists purely so
`ScannerWiringTests` can drive the real on-disk path — and that test earns its place only because it
was checked by deliberately inverting the flag and watching it fail. **A test for a silent defect is
worth nothing until you have seen it fail**; the defect it guards produces figures that stay
internally consistent (the Auto budget anchors inflate alongside the usage they're fitted to) and are
simply all wrong together.

**Comments explain *why*, never *what*** — a non-obvious constraint, a workaround, an invariant a
future reader could break. `MetricsStore.swift` is representative. Group with `// MARK: -`.

**Prefer extending an existing pattern** over inventing a new one — a new window engine follows
`WeeklyWindowEngine`'s shape, a new display toggle follows `TokenBasis`'s.

## Version bumps

The version lives in three hand-maintained places and `release.sh` refuses to build if they disagree:
`Sources/ClaudePetCore/ClaudePetCore.swift`, `Sources/ClaudePet/Supporting/Info.plist`
(`CFBundleShortVersionString`), and the top dated heading in `CHANGELOG.md`. Ordinary changes just
go under `## [Unreleased]`. Shipping one is the user-only `/release` skill (`.claude/skills/release`):
it bumps all three plus `CFBundleVersion`, and publishes that version's CHANGELOG section as the notes.

## frontend/

A self-contained HTML mirror of the widget for claude.ai/design (`/design-sync` skill). Each file's
first line is a `<!-- @dsCard group="..." -->` marker; each inlines the same `:root` tokens so it
renders with zero external requests. It's generated output — the mascot SVGs come from the same
pixel logic as `MascotArt.swift`, so changing the mascot means regenerating rather than hand-editing.

## Agent skills

### Issue tracker

Issues live as GitHub issues in `jjnnaappaatt/ClaudePet`, driven through the `gh` CLI.
See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical roles, unrenamed: `needs-triage`, `needs-info`, `ready-for-agent`,
`ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context — `CONTEXT.md` and `docs/adr/` at the repo root, created lazily rather than
scaffolded. See `docs/agents/domain.md`.

## Subagents in the feature loop
poteto-agent writes the code. Repo agents join at fixed points:
- review: after verify and before `gh pr create`, and in /jjstack:doublej. Sort what it finds by Ticket scope in Feature loop.
- spec: during /jjstack:jjflow, ask it the domain-fact questions the grill needs.
- verify: run it during verify, next to the verify skill.

| Agent | Role | Covers |
|---|---|---|
| claudepet-figures-reviewer | review | (also answers spec questions) `Sources/ClaudePetCore`: parse/scan/dedup/aggregate, gauge budgets and calibration, pricing, /stats replica, Codex reader, memory and CPU invariants |
| claudepet-ui-reviewer | review | (also answers spec questions) `Sources/ClaudePet`: SwiftUI widget and dashboard layout, Theme contrast, mascot art, AppKit panel and window behaviour |
| claudepet-verifier | verify | the `verify-claudepet` skill: isolated bundle, real-data renders, panel-fit and dashboard flows, `swift test` |

## Learning loop
/jjstack:doublej reflects once per spec, when the spec closes, and only when its gates left evidence (a FAIL, a fix round,
a parked or BLOCKED PR, a correction from me). The same steps run whenever I correct an agent (a ticket session does not
reflect: doublej sees what its review caught):
1. Draft lessons from the record (the gate's state file and posted comments, or my correction), never from a whole transcript.
   Steps 2-4 decide where a lesson lands and how it ships; nothing under `plugins/cache/` is edited.
2. Agents propose lessons in their final reports and never write their own memory. Route a lesson about a
   repo agent's domain to that agent's memory in `.claude/agent-memory/<agent>/`; you, the parent, write it
   on step 4's branch. Edit the agent file itself only when its role or scope changes.
   A lesson about how to gate, verify, fix or ship (not a domain fact) goes to `.claude/skills/lessons/`,
   one file per lesson, by jjstack's `lessons` skill; jjstack's own skills are never edited from here.
   A lesson that recurs, or that more than one agent needs, moves to the domain skill's `references/` and
   leaves memory in the same edit. A lesson that would push a file over the budgets in jjstack's
   agent-architecture standard lands in a `references/` file, with an index line.
3. Prune as you add: read the whole file a lesson lands in and cut, in the same edit, lines it replaces
   or contradicts, repeats, and lines stale against the code. The PR body shows the additions and cuts together,
   each as exact text: my merge is the approval.
4. Ship them as one small `chore(agents): lessons from #<spec>` PR cut from origin/main, never on a ticket branch:
   lessons on parallel ticket branches collide in the same `.claude/**` files. No gate reviews or merges that PR: I do.
   A lesson whose file an open PR also edits waits for that PR to merge.

An agent that still has a `memory:` field can write into the checkout it runs in, despite step 2. After any
repo-agent run, list each write under `.claude/agent-memory/` (path plus one line) in your reply, and ship it
with the step-4 PR or name it as held for me.

A mistake made twice goes to /pstack:correct instead, which enforces it in the code.

## Feature loop
1. /jjstack:jjflow <idea>: grill, spec issue, tickets. The grill is the only place I am asked: its last answers set the slices and the spec's `Merge:` line. jjflow then starts one session per ticket and one /jjstack:doublej gate for the spec.
2. A ticket session runs /pstack:poteto-mode implement #<ticket> and ends at its PR. From there /jjstack:doublej owns CI, review threads and fixes.
3. /jjstack:doublej #<spec> reviews each PR by its ticket's tier, fixes what fails (two rounds a ticket, then the PR is parked, open with a `jjstack gate: parked` comment) and starts the tickets a merge unblocks.
4. Merges follow the spec's `Merge:` line: `auto` merges the PRs the gate proved clean, `auto-partial` also those proved only on a stand-in (their unproven lines listed in the verdict comment and the spec's closing notes); under `pick`, and for any PR that is not clean, I pick.
Ticket scope: one ticket, one PR. Fix in that PR only what fails today against the ticket's acceptance criteria or a repo invariant. A problem main already has is this PR's to fix when the PR copies it, moves it or newly reaches it, as the gate blocks on those; it is never "pre-existing" then. A repo invariant outranks an acceptance line: when a line (parity with main, the same output as before) would keep an invariant broken, fix the code, change that line's test, and name the conflict beside the line in the PR body. Hardening, a risk from some later edit, and any other finding, from any reviewer, go under a `Not in this PR` heading in the PR body, one line each with file and line; a ticket session files no issue for them. /jjstack:doublej fixes the small ones on the PR and lists the rest in the spec's closing comment; none becomes an issue. An acceptance line never goes there. A new session or PR starts only when I ask for one. A bug outside the ticket that cannot wait comes to me as a question, with its issue already filed. Judge "cannot wait" by naming every live path the bug or finding breaks, and whether it bites before the next /jjstack:jjflow round or a fixed field date. A broken sign-in, claim or token link always cannot wait.
Lessons: see Learning loop. Repeated mistakes: /pstack:correct

Verification: `.claude/skills/verify-claudepet/` drives the app headlessly (see its SKILL.md). Never verify with
`./bundle.sh` — it deletes the `ClaudePet.app` the user is usually running. `.claude/hooks/guard.sh` asks before
`bundle.sh`/`release.sh` run while that app is up, and denies writes to the live `/tmp/claude` caches. No setup step is postponed.
