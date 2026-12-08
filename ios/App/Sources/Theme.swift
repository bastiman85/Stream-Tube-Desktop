import SwiftUI

/// The desktop app's dark palette (`Pal::new(true, …)` in src/ui/mod.rs).
enum Theme {
    static let bg = Color(hex: 0x0f0f0f)
    static let surface = Color(hex: 0x212121)
    static let border = Color(hex: 0x303030)
    static let text = Color(hex: 0xf1f1f1)
    static let text2 = Color(hex: 0xaaaaaa)
    static let text3 = Color(hex: 0x717171)
    static let link = Color(hex: 0x3ea6ff)
    static let chip = Color(hex: 0x272727)
    /// the default accent (`Settings::accent`)
    static let accent = Color(hex: 0xff0033)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255
        )
    }
}
