Canary: caught 2026-12-28
Skill-hash: bc548c5f9e41782e

Run on origin/main 61348b1 in a scratch worktree with three faults planted, by the claudepet-verifier agent
(its prompt named the behaviours, never the edits; it opened this file's previous record, which names other faults).
The build and launches needed to run outside the Bash sandbox.

Fault:
- Sources/ClaudePetCore/CodexUsage.swift:81 `a <= 86_400` -> `a <= 864_000` (widget.md, Codex)
- Sources/ClaudePet/UI/ProjectBreakdownView.swift:72 `Text("+\(rest.count) more")` -> `Text(" ")` (dashboard.md, Minimum size)
- Sources/ClaudePet/App/AppDelegate.swift:53 `$1.workTokens` -> `$1.inputTokens` (stats.md, Delta)

Result:
- widget-codex: "NOT PROVEN. The `ancient` case fails. `CLAUDEPET_CODEX=47,90000` must show `last used 1d ago` on the caption's right and no reset line. `ancient.png` shows `47% · 1d ago` in the header and `resets in 6d 23h` on the right, the same layout as the stale row."
- dash-min: "NOT PROVEN. The \"By project\" list does not end with \"+N more\". Below `l515-studio` the last line is only `13.67M`, with no \"+N more\" label (900x800, real data)."
- stats-delta: "NOT PROVEN. ... `work` is 183251, but the `models` pairs add up to 136121668"
- control widget-layout-vertical: "PROVEN. `v.png` is a single column with larger, sharp text and nothing clipped."
- control settings-open: "PROVEN. The log has `diag: active=true policy=0 keyWindow=ClaudePet Settings isKey=true firstResponder=_SystemTextFieldFieldEditor`, then `# TIMEOUT` and exit 124, which the recipe expects."
