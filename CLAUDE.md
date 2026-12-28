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

### Headless UI verification

`AppDelegate` renders a view to PNG (or runs a real flow) when a `CLAUDEPET_*` env var is set, then exits — no
screen-recording permission needed. Every var and its trap is in `docs/architecture/headless-verification.md`;
read it before verifying UI. Two rules hold even without it: the snapshot path cannot see the panel's size, so
run `CLAUDEPET_PANELFIT=1` after any change to panel sizing or content height; and re-check the dashboard at its
900×800 minimum with `CLAUDEPET_REAL=1`, since sample data hides overflow.

## Two hard constraints

From `CONTRIBUTING.md` — these are why the app is trustworthy, not style preferences:

1. **Local files only.** Reads `~/.claude/projects/**/*.jsonl`, `~/.claude.json`, and optionally
   `/tmp/claude/statusline-usage-cache.json`, `/tmp/claude/codex-usage-cache.tsv`, `~/.claude/stats-cache.json`,
   and Codex's own rollouts in `~/.codex/sessions` (`CodexRolloutReader`). Never reads the OAuth token, never makes a network
   request. A feature needing data that isn't already local is out of scope. The one non-file read
   is the Mac itself (`DeviceMonitor`: temperature, CPU, memory), from a `macmon pipe` child when macmon
   is installed, else private IOKit API via `dlsym` and the kernel's counters — on-device, and the
   temperature degrades to `ProcessInfo.thermalState` if the symbols go away. Never `macmon serve`: it opens a port. Outside the `CLAUDEPET_*`
   verification hooks ClaudePet writes exactly one file, `~/.claude/claudepet/live.json`
   (`LiveSnapshotWriter`, contract in `docs/live-json.md`), and nothing else.
   The one exception is `CodexAppServerReader` (`Settings → Codex`, **off by default**): it starts the
   user's own `codex app-server` and asks it for the live quota over stdio, because no file on disk
   holds that figure. ClaudePet opens no socket and never reads `~/.codex/auth.json`; Codex itself
   contacts its server with its own login. Don't widen it — no other process, no other question.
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

Generated HTML mirror of the widget for claude.ai/design; read `frontend/README.md` first. Regenerate it, never hand-edit.

## Agent skills

### Issue tracker

Issues live as GitHub issues in `jjnnaappaatt/ClaudePet`, driven through the `gh` CLI.
See `docs/agents/issue-tracker.md`.

### Triage labels

The five canonical role names, unrenamed; see `docs/agents/triage-labels.md`.

### Domain docs

Single-context — `GLOSSARY.md` and `docs/adr/` at the repo root, created lazily rather than
scaffolded. See `docs/agents/domain.md`.

## Subagents in the feature loop
poteto-agent writes the code. Repo agents join at fixed points:
- review: after verify and before `gh pr create`, and in /jjstack:doublej. Sort what it finds by Ticket scope in Feature loop.
- spec: during /jjstack:jjflow, ask it the domain-fact questions the grill needs.
- verify: run it during verify, next to the verify skill.
Effort: picked per task and passed as the Agent call's `effort`; no agent file sets it. `low` to look something up or make a change a check proves; `medium` for ordinary review, verify and build work; `high` when the task touches auth, roles, secrets or other security, PII, consent, money, a schema or migration, or concurrency, or its answer settles a design choice. A skill that names an effort for the call wins.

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

## Repo lessons
`.claude/skills/lessons/` holds this repo's own lessons (R###): what its gates, fixes and my corrections taught about
this repo. Every session reads `.claude/skills/lessons/INDEX.md` before it starts work, and the lesson files whose line
bears on that work. A correction from me in any session (a ticket, a gate, a plain chat) becomes the next R### here,
shipped by step 4's PR. A lesson stays here by default: one repo's trouble is fixed in that repo, not in jjstack.
It goes up to jjstack only when the same rule is an R### in two or more repos (`/jjstack:doublej #<spec> promote`),
or when it proves a jjstack line false: then file it as an issue on jjnnaappaatt/jjstack, and never edit jjstack from here.

## Feature loop
1. /jjstack:jjflow <idea>: grill, spec issue, tickets. The grill asks me everything about the plan: its last answers set the slices and the spec's `Merge:` line. A question that comes up later reaches me in `Watch #<spec>`. jjflow then starts one session per ticket and one /jjstack:doublej gate for the spec.
2. A ticket session runs /pstack:poteto-mode implement #<ticket> and ends at its PR. From there /jjstack:doublej owns CI, review threads and fixes.
3. /jjstack:doublej #<spec> reviews each PR by its ticket's tier, fixes what fails (two rounds a ticket, then the PR is parked, open with a `jjstack gate: parked` comment; a PR too big to fix goes back to its ticket) and starts the tickets a merge unblocks.
4. Merges follow the spec's `Merge:` line: `auto` merges the PRs the gate proved clean, `auto-partial` also those proved only on a stand-in (their unproven lines listed in the verdict comment and the spec's closing notes); under `pick`, and for any PR that is not clean, I pick.
Ticket scope: one ticket, one PR. Fix in that PR only what fails today against the ticket's acceptance criteria or a repo invariant. A problem main already has is this PR's to fix when the PR copies it, moves it or newly reaches it, as the gate blocks on those; it is never "pre-existing" then. A repo invariant outranks an acceptance line: when a line (parity with main, the same output as before) would keep an invariant broken, fix the code, change that line's test, and name the conflict beside the line in the PR body. Hardening, a risk from some later edit, and any other finding, from any reviewer, go under a `Not in this PR` heading in the PR body, one line each with file and line; a ticket session files no issue for them. /jjstack:doublej fixes the small ones on the PR and lists the rest in the spec's closing comment; none becomes an issue. An acceptance line never goes there. A new session or PR starts only when I ask for one. A bug outside the ticket that cannot wait comes to me as a question, with its issue already filed. Judge "cannot wait" by naming every live path the bug or finding breaks, and whether it bites before the next /jjstack:jjflow round or a fixed field date. A broken sign-in, claim or token link always cannot wait.
Merge default: auto
Lessons: see Learning loop. Repeated mistakes: /pstack:correct

Verification: `.claude/skills/verify-claudepet/` drives the app headlessly (see its SKILL.md). Never verify with
`./bundle.sh` — it deletes the `ClaudePet.app` the user is usually running. `.claude/hooks/guard.sh` asks before
`bundle.sh`/`release.sh` run while that app is up, and denies writes to the live `/tmp/claude` caches. No setup step is postponed.
