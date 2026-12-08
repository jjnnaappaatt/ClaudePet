import SwiftUI
import ClaudePetCore

/// The "live" pill beside a limit gauge's title. Fresh, it is a plain label. Once the statusline
/// cache is old enough to lag (or past the cutoff, where the gauge has fallen back to its estimate)
/// it shows the age and becomes a button that re-reads the cache. ClaudePet can't make the cache
/// fresher itself (local files only), so the tooltip says what can.
struct LiveBadgeView: View {
    @Environment(MetricsStore.self) private var metrics
    let serverDriven: Bool
    let tint: Color

    /// Set for a few seconds after a click that found nothing newer, so the click visibly did something.
    @State private var stillStale = false

    var body: some View {
        switch metrics.liveBadge(serverDriven: serverDriven) {
        case .none:
            EmptyView()
        case .live:
            pill("live", color: tint)
        // Short labels: "live · 26m ago" wrapped "Weekly (all models)" onto two lines in the widget.
        // The tint still says live; the tooltip carries the long form.
        case .aging(let age):
            reconnectButton(label: compact(age), color: tint)
        case .stale(let age):
            reconnectButton(label: "stale \(compact(age))", color: Theme.textSecondary)
        }
    }

    private func compact(_ age: String) -> String {
        age.hasSuffix(" ago") ? String(age.dropLast(4)) : age
    }

    private func pill(_ text: String, color: Color, icon: Bool = false) -> some View {
        HStack(spacing: 2) {
            Text(text).scaledFont(7.5, weight: .bold)
            if icon { Image(systemName: "arrow.clockwise").scaledFont(6.5, weight: .bold) }
        }
        .padding(.horizontal, 3).padding(.vertical, 0.5)
        .background(color.opacity(0.22), in: Capsule())
        .foregroundStyle(color)
        .fixedSize()
    }

    private func reconnectButton(label: String, color: Color) -> some View {
        Button {
            if !metrics.reconnectLiveUsage() || metrics.liveBadge(serverDriven: serverDriven) != .live {
                stillStale = true
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    stillStale = false
                }
            }
        } label: {
            pill(stillStale ? "no newer" : label, color: color, icon: !stillStale)
        }
        .buttonStyle(.plain)
        .help("""
            Claude's usage as of the statusline's last write. Click to re-read it now. \
            ClaudePet only reads that local file; the statusline refreshes it while a Claude Code \
            session runs in a terminal, so send a message there if this stays old.
            """)
    }
}
