# Headless UI verification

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
CLAUDEPET_DEVICE=88,serious,3 ...   # fake the header's device readout: "<°C|none>,<state>,<cpu%>[,<used GB>/<total GB>]"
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
