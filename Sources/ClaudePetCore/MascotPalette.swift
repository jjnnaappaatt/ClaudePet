import Foundation

/// The one copy of the pixel palette's colours, as `#RRGGBB`. Index 0 is transparent and has no
/// entry. The widget builds `Pal.colors` from this and the live snapshot ships it to the Desktop
/// pane, so a recolour here reaches both pets — two hand-kept copies would drift apart silently.
///
/// Indices 1–8 are the mascot (Claude-orange forward), 7 and 9–13 the weather, 14–18 the ground.
public enum MascotPalette {
    public static let hex: [UInt8: String] = [
        // Mascot (1–6, 8)
        1: "#D97757",   // body (Claude coral)
        2: "#F4AA8D",   // belly highlight
        3: "#5A2618",   // dark outline
        4: "#FFFFFF",   // eye white / sparkle / zzz
        5: "#1B1B1E",   // pupil
        6: "#66B8F2",   // sweat drop (worried)
        8: "#ED4C45",   // alarm mark (alarmed)
        // Weather (7, 9–13)
        7: "#6B9EDB",   // rain
        9: "#C7CCD9",   // cloud (light)
        10: "#666B7A",  // cloud (dark / storm)
        11: "#FCD15C",  // sun
        12: "#FFF59E",  // lightning bolt
        13: "#5CCCBD",  // confetti accent (teal)
        // Ground (14–18) — muted on purpose: this layer sits directly under a coral pet and must
        // not compete with it for attention.
        14: "#6B9E4F",  // fresh grass
        15: "#7A8C4A",  // dulled grass
        16: "#4A3624",  // rich soil
        17: "#6B5738",  // dry soil
        18: "#291F17",  // deep crack
    ]

    /// `#RRGGBB` as 0…1 channels, for the widget's `Color`.
    public static func rgb(_ hex: String) -> (red: Double, green: Double, blue: Double)? {
        guard hex.count == 7, hex.first == "#", let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return (Double(v >> 16 & 0xFF) / 255, Double(v >> 8 & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}
