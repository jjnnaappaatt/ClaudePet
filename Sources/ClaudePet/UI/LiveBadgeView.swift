import SwiftUI
import ClaudePetCore

/// The "live" pill beside a limit gauge's title. Fresh it reads "live"; once the statusline cache is
/// old enough to lag (or past the cutoff, where the gauge has fallen back to its estimate) it shows
/// the age instead. A label only: the one re-read button is the footer's ↻ (`RefreshButton`), so
/// the widget doesn't carry a refresh per gauge.
struct LiveBadgeView: View {
    @Environment(MetricsStore.self) private var metrics
    let serverDriven: Bool
    let tint: Color

    var body: some View {
        switch metrics.liveBadge(serverDriven: serverDriven) {
        case .none:
            EmptyView()
        case .live:
            pill("live", color: tint)
        // Short labels: "live · 26m ago" wrapped "Weekly (all models)" onto two lines in the widget.
        // The tint still says live; the tooltip carries the long form.
        case .aging(let age):
            pill(compact(age), color: tint).help(Self.agingHelp)
        case .stale(let age):
            pill("stale \(compact(age))", color: Theme.textSecondary).help(Self.agingHelp)
        }
    }

    private static let agingHelp = """
        Claude's usage as of the statusline's last write. ClaudePet only reads that local file; the \
        statusline refreshes it while a Claude Code session runs in a terminal, so send a message \
        there if this stays old. ↻ at the bottom re-reads it now.
        """

    private func compact(_ age: String) -> String {
        age.hasSuffix(" ago") ? String(age.dropLast(4)) : age
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text).scaledFont(7.5, weight: .bold)
            .padding(.horizontal, 3).padding(.vertical, 0.5)
            .background(color.opacity(0.22), in: Capsule())
            .foregroundStyle(color)
            .fixedSize()
    }
}

/// The widget's one refresh: a full scan (the per-file cache keeps it cheap) and with it a fresh read
/// of the statusline and Codex caches, instead of waiting for FSEvents or the 30 s tick. Still local
/// only: nothing here can make those files fresher, so a check mark only says the re-read finished.
struct RefreshButton: View {
    @Environment(MetricsStore.self) private var metrics
    @State private var state: Phase = .idle
    private enum Phase { case idle, running, done }

    var body: some View {
        Button {
            guard state != .running else { return }
            state = .running
            Task { @MainActor in
                await metrics.refresh()
                state = .done
                try? await Task.sleep(for: .seconds(1.5))
                if state == .done { state = .idle }
            }
        } label: {
            Image(systemName: state == .done ? "checkmark" : "arrow.clockwise")
                .scaledFont(10.5)
                // A dimmer Theme tier while it runs, never `.opacity` on a Theme colour (app-layer.md).
                .foregroundStyle(state == .running ? Theme.textTertiary : Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .help("Re-read everything now: your Claude Code logs, Claude's live usage from the statusline "
              + "cache, and Codex. ClaudePet only reads local files, so a reading the statusline hasn't "
              + "rewritten stays as old as it is.")
    }
}
