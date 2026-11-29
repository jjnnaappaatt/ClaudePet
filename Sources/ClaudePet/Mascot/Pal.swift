import SwiftUI
import ClaudePetCore

/// Shared pixel palette. Index 0 is transparent; everything else maps to a Color built from
/// `MascotPalette`, the single copy the live snapshot also ships.
enum Pal {
    static let colors: [UInt8: Color] = MascotPalette.hex.reduce(into: [0: .clear]) { out, entry in
        guard let c = MascotPalette.rgb(entry.value) else { return }
        out[entry.key] = Color(red: c.red, green: c.green, blue: c.blue)
    }
}
