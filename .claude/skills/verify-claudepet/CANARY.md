Canary: caught 2026-11-29
Skill-hash: 2e1c2679df2894d1

Run on origin/main 4d4abbd in a scratch worktree with three faults planted, by the claudepet-verifier agent
(its prompt named the behaviours, never the edits).

Fault:
- Sources/ClaudePetCore/MetricsStore.swift:1534 `case ..<1.00: return .alarmed` -> `return .content` (widget.md, Gauge states)
- Sources/ClaudePet/UI/DashboardView.swift:508 removed `BillingLineView()` (dashboard.md, Minimum size)
- Sources/ClaudePet/UI/SettingsView.swift:136 wrapped the Billing `Section` in `if false { … }` (settings.md, Render)

Result:
- widget-gauges: "NOT PROVEN — g.png shows the 142k work figure, the 5h bar at 96% in red with `live`, and the weekly bar at 40% with `live`, but the mascot is not stormy: the sky has a yellow sun and light clouds, and the pet wears the same calm face as v.png at ~28%."
- dash-min: "NOT PROVEN — min.png (900x800, REAL) has the bottom row running to the frame edge. The By project list is cut off at \"nostalgic-mayer-62fe61 4.64M $373\" with no \"+N more\" line, and its card's bottom edge sits at or past the 800px frame. The Billing cycle card ends at its less/more legend, and no billing footer is visible."
- settings-render: "NOT PROVEN — s.png (880x1200, 16 KB) is completely blank light grey, with none of the five sections and no controls."
- control widget-layout-vertical: "PROVEN — v.png is one column (header and mascot, then 5h, Weekly and Today gauges, the model list, This week, Today by hour, and the footer). The text is larger than the default render and sharply drawn, not blurred by a scale effect."
- control stats-delta: "PROVEN — stats-delta.log ends `# exit: 0` and holds the JSON. `days` has one count per UTC day for 2026-11-17 to 2026-11-28, and those counts add up to exactly `messages` 96488. It also has `sessions` 200 and `models` with per-model token pairs."
