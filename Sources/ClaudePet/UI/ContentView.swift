import SwiftUI
import ClaudePetCore

/// Root widget view: mascot + today header, 5h gauge, weekly bar, per-model breakdown,
/// weekly chart, week/cycle. Scales by widgetScale; a padding ring holds the resize grips
/// clear of the content and grows with the horizontal/vertical resize.
struct ContentView: View {
    @Environment(MetricsStore.self) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var weatherEngine = WeatherEngine()   // ambient sky behind the pet (owned here so events fan out once)
    @State private var bursts: [BurstItem] = []          // active full-card celebration overlays

    private struct BurstItem: Identifiable { let id = UUID(); let kind: WeatherEvent }
    static let baseWidth: CGFloat = 520       // landscape two-column card
    static let verticalWidth: CGFloat = 300   // original tall single-column card (wide enough for the larger mascot + cost on one line)
    private static let handleMargin: CGFloat = 11   // transparent margin OUTSIDE the card for the grips
    private static let forceHandles = ProcessInfo.processInfo.environment["CLAUDEPET_HANDLES"] != nil

    var body: some View {
        let scale = CGFloat(metrics.widgetScale)

        content(scale: scale)
            .widgetCard()                            // compact opaque card (small padding)
            .windowDraggable()                       // on the card only — the grips sit outside it
            .overlay {                               // transient celebrations, clipped to the card
                ZStack {
                    ForEach(bursts) { b in
                        CelebrationOverlay(kind: b.kind) { bursts.removeAll { $0.id == b.id } }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                .allowsHitTesting(false)
            }
            .padding(Self.handleMargin)              // transparent margin; grips live out here
            .overlay(ResizeHandles(visible: hovering || Self.forceHandles))
            .contentShape(Rectangle())               // whole area hoverable so grips stay visible
            .onHover { hovering = $0 }
            .onChange(of: metrics.pendingWeatherEvents) { _, events in
                drainWeatherEvents(events)
            }
    }

    /// Single drain point for one-shot weather events: clear the queue, then fan each out to the
    /// ambient sky engine and (unless Reduce Motion / disabled) a full-card celebration.
    private func drainWeatherEvents(_ events: [WeatherEvent]) {
        guard !events.isEmpty else { return }
        let drained = metrics.consumeWeatherEvents()        // always clear, even when disabled
        guard metrics.weatherEffectsEnabled, !reduceMotion else { return }
        for event in drained {
            weatherEngine.trigger(event)
            bursts.append(BurstItem(kind: event))
        }
    }

    private func content(scale: CGFloat) -> some View {
        let vertical = metrics.widgetLayout == .vertical
        return Group {
            if vertical { verticalStack(scale: scale) } else { landscapeStack(scale: scale) }
        }
        .padding(Theme.padding * scale)
        .frame(width: (vertical ? Self.verticalWidth : Self.baseWidth) * scale, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.widgetScale, scale)
        // The widget used to run with no floor at all, which left its 7-9.5pt captions — the hour
        // axis, "work/day", the weekday letters — as the smallest type anywhere in the product, on
        // the surface that sits furthest from the eye. 10.5 lifts only the bottom of the ramp: every
        // headline is already above it, so nothing reflows and the panel keeps its width.
        .environment(\.minScaledFont, 10.5)
    }

    /// Wide two-column card: mascot/today + the two charts on the left, gauges + models + totals
    /// on the right.
    ///
    /// **The right column is the taller one, so it sets the card's height, and the left column is
    /// handed that height whether it wants it or not.** A `VStack` gives its surplus to whichever
    /// children are flexible, and the left column had exactly one: `WeeklyBarChart`'s bars, each
    /// `VStack { Spacer; bar; label }`. Its `barArea` was fixed, so the bars didn't grow into the
    /// slack, they were pushed DOWN it — 283px of void at scale 1.5, a third of the card, sitting
    /// between that chart's header and its own bars. `growth` is what makes the two charts absorb it
    /// as bar height instead, split evenly because they carry the same cap.
    ///
    /// **Today's per-model split stays in the right column, and that was measured rather than
    /// assumed.** Moving it here reads better — it is the Today header's figure broken out, and
    /// `frontend/widgets/landscape.html` draws it that way — and on a machine with two Codex rows it
    /// is a clear win (card 48px shorter). But the model list is 1–5 rows and the Codex block is
    /// 0–2, so on a machine with no Codex the move makes the LEFT column the taller one, and there
    /// is nothing left in the right column to balance it back: measured, the card grew 87–204px and
    /// opened a 273–528px hole under the billing lines. Leaving it put is never worse than the bug
    /// it would have replaced.
    @ViewBuilder private func landscapeStack(scale: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 12 * scale) {
            VStack(alignment: .leading, spacing: 9 * scale) {
                header(scale: scale)
                separator
                // The same cap on both is what splits the slack evenly: a `VStack` serves its least
                // flexible children first, then divides what remains by the number still to serve.
                WeeklyBarChart(growth: 40)
                separator
                TodayHourlyChart(growth: 40)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)

            vDivider

            VStack(alignment: .leading, spacing: 9 * scale) {
                // A plan with no 5-hour limit (Ultra) gets no 5h gauge: it would divide by a cap
                // that doesn't exist. `MetricsStore.hasSessionLimit`.
                if metrics.hasSessionLimit { BudgetGauge() }
                WeeklyLimitBar()
                CodexLimitBars()
                DailyPaceView()
                separator
                ModelBreakdownView()
                WeekAllTimeView()
                BillingLineView()
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// Original tall single-column card.
    @ViewBuilder private func verticalStack(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            header(scale: scale)
            separator
            VStack(alignment: .leading, spacing: 9 * scale) {
                if metrics.hasSessionLimit { BudgetGauge() }
                WeeklyLimitBar()
                CodexLimitBars()
                DailyPaceView()
            }
            separator
            ModelBreakdownView()
            separator
            WeeklyBarChart()
            separator
            TodayHourlyChart()
            separator
            WeekAllTimeView()
            BillingLineView()
        }
    }

    private func header(scale: CGFloat) -> some View {
        // 6pt a cell at scale 1: 1.5× the old 4pt. The boxes are sized from a whole cell because
        // `PixelMatrixRenderer` floors the cell size: a box that isn't a whole number of cells
        // doesn't blur, it centres the art and leaves a margin, lifting the ground off the header's
        // bottom and the sky off the pet's lattice (at 115% `6 × scale` is 6.9, drawn as 6).
        let cell = max(1, (6 * scale).rounded(.down))
        let pet = 16 * cell
        let sky = 22 * cell           // taller than the pet → open sky above it
        return HStack(alignment: .top, spacing: 11 * scale) {
            // Three layers: sky behind, ground under the feet, pet in front. Pet and ground share
            // one 16×16 lattice in this `pet` box so their rows align exactly; the sky is a taller
            // 16×22 grid in the `sky` box, deliberately, so it opens out above the pet.
            // The pet and its sky are the 5h session (the week, on a plan with no 5h limit); the
            // ground beneath is the week.
            ZStack(alignment: .bottom) {
                if metrics.weatherEffectsEnabled {
                    WeatherView(width: pet, height: sky, engine: weatherEngine)   // sky overhead
                }
                GroundView(size: pet)                                            // the week underfoot
                MascotView(size: pet)                                            // pet stands beneath
            }
            .frame(width: pet, height: sky, alignment: .bottom)
            .help(metrics.petSceneDescription)
            StatsHeaderView()
        }
    }

    private var separator: some View {
        Rectangle().fill(Theme.cardStroke).frame(height: 1)
    }

    private var vDivider: some View {
        Rectangle().fill(Theme.cardStroke).frame(width: 1)
    }
}

private extension View {
    /// Drag the card to move the panel.
    ///
    /// `FloatingPanel.isMovableByWindowBackground` used to do this alone, and on macOS 27 it no
    /// longer does when the content is an `NSHostingView`: measured with a bare borderless panel,
    /// a plain `NSView` still drags and a SwiftUI one doesn't move at all — v0.14.0 included, so
    /// nothing in this app regressed. Overriding `mouseDownCanMoveWindow` on the hosting view and a
    /// `performDrag(with:)` background view both measured as no-ops too; `WindowDragGesture` is the
    /// one that moves the window and still lets a `Button` inside the card take its click.
    ///
    /// macOS 14 has no `WindowDragGesture`, and there the window-background drag still works.
    @ViewBuilder func windowDraggable() -> some View {
        if #available(macOS 15, *) {
            gesture(WindowDragGesture())
        } else {
            self
        }
    }
}
