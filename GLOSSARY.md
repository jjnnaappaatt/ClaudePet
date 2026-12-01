# Glossary

**live snapshot** — `~/.claude/claudepet/live.json`: what the widget and dashboard show (both
gauges with their captions, today and its breakdowns, the 7-day, 24-hour and cycle series, Codex,
cost and billing, this cycle's projects, the /stats figures, the Mac's thermal state and °C,
ClaudePet's own CPU %, the mascot scene and how it animates) as absolute figures and epochs, written by the running app for the Claude Desktop pane to
read. The one file ClaudePet writes. Contract: `docs/live-json.md`. Type: `LiveSnapshot`.

**gauge source** — where a gauge's fraction comes from, in the order the gauge resolves it:
`server` (Claude's real %), `fitted`, `anchor`, `plan`, `custom`. Only `server` is Claude's number;
the rest are local estimates. The 5h and weekly gauges each have their own. Type: `GaugeSource`.

**dock view** — the Desktop pane's full view, drawn while it sits in the panel beside the chat:
the widget's sections followed by the dashboard's, in one column when narrow and in the
dashboard's arrangement when wide, in Desktop's light or dark theme.

**glance** — the Desktop pane minimised to a Desktop widget: a mini widget header (small pet
scene, the 5h and weekly bars with their `live`/`~` figures, the nearer reset countdown), with no
buttons.

**older writer** — a ClaudePet whose live snapshot lacks a block the pane knows; the pane hides
that section instead of drawing it empty.
