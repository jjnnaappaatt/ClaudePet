---
name: claudepet-ui
description: 'ClaudePet UI domain: the SwiftUI widget and dashboard hosted in AppKit, Theme contrast, mascot art and the layout traps that render without error and are wrong. Preloaded by the UI reviewer and the verifier; read before reviewing, changing or verifying anything in Sources/ClaudePet or the mascot art.'
---

# ClaudePet UI

ClaudePet is a Swift macOS floating widget plus dashboard window: SwiftUI hosted in AppKit. Two SwiftPM
targets: `ClaudePetCore` (pure Swift, unit-tested) and `ClaudePet` (UI, untested). The long stories live in
`docs/architecture/app-layer.md` and `docs/architecture/mascot.md`; this file is the checklist.

## Where things live
- `Sources/ClaudePet/App/FloatingPanel.swift` (NSPanel subclass), `Sources/ClaudePet/App/WindowController.swift` (sizes panel to `content.fittingSize`, remembers position per display arrangement).
- `Sources/ClaudePet/UI/`: `ContentView.swift` (widget), `DashboardView.swift`, `Theme.swift`, `CycleCalendarView.swift`, `StatsKPIGrid.swift`, `SubagentShareChart.swift`, `WeeklyBarChart.swift`, `ProjectBreakdownView.swift`, `DailyPaceView.swift`.
- `Sources/ClaudePetCore/MascotArt.swift` and `GroundArt.swift` (code-drawn art), drawn by `Sources/ClaudePet/Mascot/PixelMatrixRenderer.swift`. `Tests/ClaudePetCoreTests/ArtDistinctnessTests.swift`.

## AppKit and scaling
- FloatingPanel's flags are load-bearing, so never "clean them up": frameless comes from omitting `.titled`; `.nonactivatingPanel` must be set at init; `level = .floating` is required for always-on-top. Flag any diff touching them.
- Widget scale goes through the `widgetScale` environment key multiplying font sizes, never `.scaleEffect` (text must stay crisp).
- `MascotEngine` and `WeatherEngine` are plain `@MainActor` classes, deliberately not `@Observable` (mutated inside `TimelineView` draw closures; observation causes render loops). Same for edge-detection state in `MetricsStore` (`@ObservationIgnored`). Do not optimise the mascot animation; it measures under 1% of main-thread samples.

## Mascot and art
- Pet and sky = 5h session (`mascotEmotion` reads `blockFraction` alone); ground = week. Ground and mascot share the 16x16 lattice; pet ends at row 11, ground owns row 12+, row 12 must never be empty. Weather is 16x22 in a taller frame.
- New moods/ground states can compose to the same drawing. `ArtDistinctnessTests` enforces a 6-pixel floor; also render `CLAUDEPET_MASCOT` and look.

## Colour and text
- Never `.opacity(...)` a `Theme` text colour: it compounds (textSecondary is already 0.70 white). Use `textPrimary/Secondary/Tertiary/Faint`. Verify contrast on rendered pixels, not source.

## Layout traps (all render without error and are wrong)
- `refHeight` must be >= the height needed at scale 1; it is also the type-size dial. Wrong value breaks at every size.
- A `fixedSize` child is a minimum width; the dashboard honours minimums by running off the window. Use `StatsKPIGrid`'s `LedgerLayout` pattern (report proposed width, size columns inside it).
- `ViewThatFits` uses its LAST child when none fit, so the last child must always fit (end with an empty option if dropping is fine).
- `.frame(width:)` does not clip; a pinned card with fixedSize header needs `ViewThatFits` (see `SubagentShareChart.header`, `CycleCalendarView.legend`).
- A capped `Spacer().frame(maxHeight:)` between stack rows is not capped (brings a second stack gap).
- Width gates must name the view, not the position (`chartW >= 350 * scale` hid the primary chart after a swap).
- Calendar cells are square; size the column from row height (`CycleCalendarView.naturalWidth`, 40% cap), inside its own `GeometryReader`.
- Nothing looks tight before it clips. Measure the bottom-most card pixel against the window edge at 1990x820 (boosts at full strength, height tight) and at the 900x800 minimum, with `CLAUDEPET_REAL=1` (sample data hides overflow). Exactly one row stretches (the cycle chart).
- The snapshot path cannot see panel size; use `CLAUDEPET_PANELFIT=1` after changes to panel sizing or content height.

## Data-in-views traps
- Two charts of the same buckets must not be the same mark (`WeeklyBarChart` vs `SubagentShareChart`, which uses a fixed 0-100% share axis and not the gauge ramp).
- "Which bar is today?" must use `MetricsStore.isCurrentDayBucket` (weekday match), never the last index; exclude today from long series by DATE.
- A view showing `work` or `$` must re-sort by the figure it prints (default order is by `totalTokens`).
- Token figures route through `MetricsStore.tokens(work:total:)`; Codex row is always work tokens and never goes through `TokenBasis`.

## Evidence
Render through `.claude/skills/verify-claudepet` (read its SKILL.md first; never run `./bundle.sh`, it deletes
the user's running app). Sample-data renders prove layout only; use `CLAUDEPET_REAL=1` for figures.

## References (read on demand)
- Before ruling on panel, scaling, contrast or dashboard layout: `docs/architecture/app-layer.md`.
- Before ruling on mascot, weather or ground art: `docs/architecture/mascot.md`.
- Before ruling on which bucket a chart shows: `docs/architecture/token-bases.md`.
