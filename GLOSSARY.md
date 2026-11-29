# Glossary

**live snapshot** — `~/.claude/claudepet/live.json`: what the widget shows (both gauges, today,
cost, Codex, the mascot scene) as absolute figures and epochs, written by the running app for the
Claude Desktop pane to read. The one file ClaudePet writes. Contract: `docs/live-json.md`. Type:
`LiveSnapshot`.

**gauge source** — where a gauge's fraction comes from, in the order the gauge resolves it:
`server` (Claude's real %), `fitted`, `anchor`, `plan`, `custom`. Only `server` is Claude's number;
the rest are local estimates. The 5h and weekly gauges each have their own. Type: `GaugeSource`.

**dock view** — the Desktop pane's full view, drawn while it sits in the panel beside the chat:
the mascot, both gauges with reset countdowns, today, Codex and cost.

**glance** — the Desktop pane minimised to a Desktop widget: a small mascot, 5h %, weekly % and the
nearer reset countdown, with no buttons.
