# 1. ClaudePet writes live.json for a Claude Desktop pane

Date: 2026-11-29. Status: accepted. Spec: jjnnaappaatt/ClaudePet#19.

## Context

ClaudePet shows the 5h and weekly limits, today, Codex and cost in a floating macOS widget. Inside
Claude Desktop's Code tab the owner has to look away from the session to see them, and the terminal
statusline, the one in-session source of Claude's real %, does not render in Desktop. Until now
ClaudePet only read local files and wrote none.

## Decision

The running app publishes a **live snapshot**, `~/.claude/claudepet/live.json`, and a jjstack mod
draws it in Desktop as **one pane**: the dock view beside the chat, the glance when minimised.

**Why a file.** Every figure is already computed by ClaudePet's own pipeline: the scan, dedup, the
gauge value chain and its calibration, the mascot state. A file hands the mod the finished numbers
instead of a second implementation that would drift from the widget. It keeps both constraints:
no network, no token, nothing a process outside the Mac can reach. It is one file, outside
`~/.claude/projects` (so a write can't trigger a scan), never in `/tmp/claude` (the statusline's
files), and written atomically. A socket or local server was rejected: it needs ClaudePet running
for the mod to start, and a listener is a network surface the "no networking" hook exists to keep
out.

**Why a pane, not an AbovePrompt row.** The band above the prompt is one line wide and already used
by cache-tax. ClaudePet's content (a mascot scene, two gauges with sources and countdowns, today,
Codex, cost) does not fit a line, and a row would compete with cache-tax for the space. A pane
carries the full view docked and still has a glance when minimised.

## Consequences

- The "local files only" constraint now names one written file. CONTRIBUTING.md and CLAUDE.md say
  so.
- The file is a contract with another repo. `docs/live-json.md` documents it and a golden fixture,
  built by a Core test from a pinned store, pins it on both sides.
- `swift test` and every `CLAUDEPET_*` render path must never write it: the writer is installed
  only in the normal app flow and has no default path.
