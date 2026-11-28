# App layer: AppKit panel, scaling and dashboard layout

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### App layer

`FloatingPanel` (an `NSPanel` subclass) hosts SwiftUI. Its header documents load-bearing AppKit facts
verified against Apple docs (frameless comes from *omitting* `.titled`; `.nonactivatingPanel` must be
set at init; `level = .floating` is required for always-on-top) — don't "clean up" those settings.
`WindowController` sizes the panel to `content.fittingSize` and remembers position **per display
arrangement**, clamping back on-screen if a monitor is unplugged. Dockless agent app
(`LSUIElement`, `.accessory` policy).

Widget scaling multiplies font sizes via the `widgetScale` environment key rather than
`.scaleEffect`, so text stays crisp.

Two traps in the shared UI layer, both measured, both easy to reintroduce:

- **Never `.opacity(…)` a `Theme` text colour — it compounds.** `Theme.textSecondary` is already white
  at 0.70, so `.opacity(0.6)` on it is 0.42 absolute, not 0.6. In code that reads as "slightly
  dimmer"; on screen it is 4.0:1 against the near-black card, under the 4.5:1 AA floor. Seventeen call
  sites had drifted this way, five of them to 2.3:1. Use `textPrimary` / `textSecondary` /
  `textTertiary` / `textFaint`, which carry their measured ratios in comments. Check contrast by
  sampling the **rendered pixels** — source review is what let this through in the first place.
- **A calendar can't fill an arbitrary rectangle.** Its aspect ratio is fixed by its shape, so square
cells are capped by whichever axis is scarcer — always height here. Two attempts failed before the
right one: square cells in a fixed-fraction column left 84px dead a side, and letting cells go wide
(a 2.6:1 cap) filled the card but stopped reading as a calendar. The cells are square and the **column
is sized from the row height** instead (see `CycleCalendarView.naturalWidth`, capped at 40% of the row
so a short top row can't let the calendar starve its neighbours — at 40% that cap is a backstop that
binds at **no** tested size, measured 339 against 350 at the 900×800 minimum and 270 against 785 at
1990×820; it earns its place only because `naturalWidth` did once ask for 51%. Tune it at 900×800, the
one size where it ever bound, and confirm the others are byte-identical), which is also why the
lower row is wrapped in its own `GeometryReader` — the column split can't be computed until that row's
height is known. Its header stacks onto two lines for the same reason: on one line it needed ~420pt and
*it*, not the grid, set the card's minimum width.

`refHeight` must be **≥ the height the layout needs at scale 1**, and getting it wrong doesn't degrade
gracefully — it breaks at every size. When height binds, scale is `height/refHeight`, so required
height is `need × height/refHeight`, which exceeds the window at *any* height once `refHeight < need`.
Since height binds at every realistic window size, `refHeight` is also the **type-size dial**: text
can only grow if the layout needs less room. That's the whole reason the dashboard's mascot is 122pt
of sky rather than the widget's proportions — and if the text still needs to be bigger, the next
lever is `ProjectBreakdownView.maxRows`, not the scale clamp.

Two traps in the lower-left 2×2 of cards, both of which render happily and are wrong:

- **A width gate must name the view, not the position.** `chartW >= 350 * scale` used to hide "the
  second panel in the HStack". When Subagents/day and This week swapped places, a literal port hid the
  *primary* chart at the minimum window size and kept the subagent one — nothing errors, the layout
  still fills, and only looking at a 900×800 render catches it.
- **`.frame(width:)` does not clip.** The two weekday cards are pinned to an exact half because both
  asking for `maxWidth: .infinity` still lets SwiftUI weigh their *ideal* widths — three `fixedSize`
  runs in one header against two in the other split a column 354/229. But pinning then made the
  oversized header centre and draw the title clean off the left edge of the **window**. Any header
  built from `fixedSize` text in a pinned card needs `ViewThatFits` (see `SubagentShareChart.header`,
  and `CycleCalendarView.legend` before it), dropping a whole element rather than clipping one.

Two more from the `/stats` card's tile ledger, both of which rendered without error:

- **A `fixedSize` child raises its container's minimum width, and the dashboard honours minimums by
  running off the window.** Pinning tiles to their natural width fixed a shrunken label and pushed the
  whole right card past the window edge at 900×800; `ViewThatFits` never fell back, because the width
  it measured against was not yet fixed. `StatsKPIGrid`'s `LedgerLayout` is the pattern that works:
  report the proposed width as your own, then size columns to content *inside* it.
- **`ViewThatFits` uses its LAST child when none fit — so the last child must always fit.** The
  billing card's date fell back to a fixed-size two-liner in a squeezed column and pushed the card into
  its neighbours (their dollar figures clipped at 1990×820). End with an empty option when dropping the
  content is acceptable. The two `fixedSize` traps here are one trap: a fixed size is a minimum width.
- **A "capped" `Spacer` between stack rows is not capped.** It brings a second stack gap with it, so
  `Spacer().frame(maxHeight: 6)` between rows grew them from 53px to 80px apart at 1990 wide.

**Nothing looks tight before it clips**, so "does it still fit?" cannot be answered by looking. Every
gauge and chart in the top row stretches, and the lower row absorbs whatever the top row takes until it
hits its own minimum — at which point the bottom card runs straight off the window edge with no warning
anywhere above it. Measure the bottom-most **card** pixel against the window edge, not the bottom-most
text, and do it at **1990×820**: that is the only tested size where the boosts run at full strength
(they key off width) while height is tight, and it clipped there while every other size still had 10px+
to spare. Adding a row to the *taller* top card is what triggers this, and which card is taller changes
— re-measure rather than trusting a comment that says one of them has slack.

Exactly one row stretches — the cycle chart, whose bars fill the height they're given. The others stay
snug around their content. Stretching every row instead just moved the slack inside the cards (~180pt
of dead air beside the mascot), which reads as unfinished; growing the one panel worth looking at
large is what actually uses a big display. Related: the top row is split ~46/54, not evenly, because
the left card's gauges are full-width bars that reflow into any width while the right card holds
gauges.
