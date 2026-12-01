# 2. The live snapshot carries the widget and dashboard, additively under version 1

Date: 2026-11-30. Status: accepted. Spec: jjnnaappaatt/ClaudePet#25.

The Desktop pane should read like the widget and dashboard, so the live snapshot now carries their
data: captions, series, breakdowns, billing, this cycle's projects (folder names only), /stats and
the thermal state. The new blocks are added under version 1 rather than a version 2, because
ClaudePet.app and the mod update independently. A new writer always writes every block (null or []
when empty), so an absent block can only mean an older writer, and the pane hides that section.
Volatile figures stay out of the file: the burn rate is computed by the pane from the block start,
and °C/CPU are not exported, to keep the rule that the file is rewritten only when its bytes
change. (Amended 2026-12-01 by ADR 0003: °C and CPU % are now exported, and the file rewrites on
most ticks.) The pane follows Desktop's light/dark theme with a light palette that lives only in the
mod, held by a contrast test; ClaudePet.app stays dark-only.
