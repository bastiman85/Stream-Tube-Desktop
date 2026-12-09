import SwiftUI

/// The Android app's palette (`ui/theme/Theme.kt`), dark and light, following Settings >
/// General > Theme (the system's by default), "Pure black dark theme" and the accent colour.
/// The colours read the settings each time they are resolved; `Appearance.apply()` makes
/// the windows resolve them again after a change.
enum Theme {
    static let bg = dynamic(0x0f0f0f, 0xffffff, black: 0x000000)
    static let text = dynamic(0xf1f1f1, 0x0f0f0f)
    /// onSurfaceVariant: secondary text
    static let text2 = dynamic(0xaaaaaa, 0x606060)
    /// secondary: links
    static let link = dynamic(0x3ea6ff, 0x065fd4)
    /// surfaceContainer (mini player)
    static let container = dynamic(0x212121, 0xf2f2f2, black: 0x121212)
    static let containerHigh = dynamic(0x282828, 0xebebeb, black: 0x1a1a1a)
    /// chips and pills: white 10% / black 5%
    static let chip = Color(UIColor { Appearance.isDark($0) ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.05) })
    static let chipSelected = dynamic(0xf1f1f1, 0x0f0f0f)
    static let chipSelectedText = dynamic(0x0f0f0f, 0xffffff)
    static let divider = Color(UIColor { Appearance.isDark($0) ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.10) })
    static let skeleton = Color(UIColor { Appearance.isDark($0) ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.07) })
    /// primary: the accent (Settings > General > Accent color, default `#FF0033`)
    static let accent = Color(UIColor { _ in UIColor(hex: Appearance.accent) })
    static let live = Color(hex: 0xcc0000)
    /// error: destructive actions
    static let error = dynamic(0xff6b6b, 0xcc0000)
    /// the check on the chosen accent swatch: dark on a light colour, white on a dark one
    static func onAccent(_ hex: UInt32) -> Color {
        let c = UIColor(hex: hex)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: nil)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6 ? Color(hex: 0x000000) : Color(hex: 0xffffff)
    }

    /// `black`: the dark colour under "Pure black dark theme" (Android's AMOLED scheme)
    private static func dynamic(_ dark: UInt32, _ light: UInt32, black: UInt32? = nil) -> Color {
        Color(UIColor { tc in
            guard Appearance.isDark(tc) else { return UIColor(hex: light) }
            if let black, Appearance.pureBlack { return UIColor(hex: black) }
            return UIColor(hex: dark)
        })
    }
}

/// Settings > General > Appearance (Android `generalItems`): the theme, pure black and the
/// accent. Material You colours are Android's only (they come from the wallpaper).
enum Appearance {
    /// "system", "light" or "dark"
    static let themeKey = "theme"
    static let pureBlackKey = "amoled"
    /// the accent as 0xRRGGBB
    static let accentKey = "accent"
    static let roundedThumbnailsKey = "roundedThumbnails"

    static let themes = [("system", "Follow system"), ("light", "Light"), ("dark", "Dark")]
    /// Android's `ACCENTS`.
    static let accents: [(UInt32, String)] = [
        (0xff0033, "Red"), (0x3ea6ff, "Blue"), (0x2ba640, "Green"), (0xffa000, "Amber"),
        (0xab47bc, "Purple"), (0x00bfa5, "Teal"), (0xf0307e, "Pink"),
    ]
    static let defaultAccent: UInt32 = 0xff0033

    static var theme: String { UserDefaults.standard.string(forKey: themeKey) ?? "system" }
    static var pureBlack: Bool { UserDefaults.standard.bool(forKey: pureBlackKey) }
    static var accent: UInt32 {
        (UserDefaults.standard.object(forKey: accentKey) as? Int).map { UInt32(truncatingIfNeeded: $0) & 0xffffff } ?? defaultAccent
    }

    /// Dark under these traits: the chosen theme, else the system's.
    static func isDark(_ traits: UITraitCollection) -> Bool {
        switch theme {
        case "dark": true
        case "light": false
        default: traits.userInterfaceStyle == .dark
        }
    }

    private static var stamp = 0

    /// Puts the windows in the chosen theme and has them draw their colours again (after a
    /// change of pure black or the accent too). At launch and on every change.
    @MainActor static func apply() {
        let style: UIUserInterfaceStyle = switch theme {
        case "dark": .dark
        case "light": .light
        default: .unspecified
        }
        stamp += 1
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows {
                w.overrideUserInterfaceStyle = style
                w.traitOverrides[AppearanceTrait.self] = stamp
            }
        }
    }
}

/// A trait that changes with the appearance settings, so the dynamic colours above are
/// resolved again (`affectsColorAppearance`).
struct AppearanceTrait: UITraitDefinition {
    static let defaultValue = 0
    static let affectsColorAppearance = true
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

/// The Android app's type scale (Theme.kt), in points.
extension Font {
    static let titleLarge = Font.system(size: 20, weight: .semibold)
    static let titleSmall = Font.system(size: 14, weight: .medium)
    static let bodySmall = Font.system(size: 12)
    static let labelLarge = Font.system(size: 14, weight: .medium)
    static let labelSmall = Font.system(size: 10, weight: .medium)
}

/// The logo mark (`res/drawable/ic_logo_mark.xml`, a 64×64 viewport).
struct LogoMark: View {
    var body: some View {
        Canvas { ctx, size in
            let s = size.width / 64
            var lines = Path()
            for (x0, x1, y) in [(11.0, 21.0, 24.0), (6, 22, 32), (11, 21, 40)] {
                lines.move(to: CGPoint(x: x0 * s, y: y * s))
                lines.addLine(to: CGPoint(x: x1 * s, y: y * s))
            }
            ctx.stroke(lines, with: .color(.white), style: StrokeStyle(lineWidth: 4.5 * s, lineCap: .round))
            var play = Path()
            play.move(to: CGPoint(x: 29 * s, y: 17 * s))
            play.addLine(to: CGPoint(x: 52 * s, y: 32 * s))
            play.addLine(to: CGPoint(x: 29 * s, y: 47 * s))
            play.closeSubpath()
            ctx.fill(play, with: .color(.white))
            ctx.stroke(play, with: .color(.white), style: StrokeStyle(lineWidth: 5 * s, lineJoin: .round))
        }
    }
}

/// `AppLogo`: the gradient square with the mark, then "Stream " + "Tube" in the accent.
struct AppLogo: View {
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Color(hex: 0xff5a5f), Color(hex: 0xf0307e), Color(hex: 0x7a3cf5)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 28, height: 28)
                .overlay(LogoMark().frame(width: 20, height: 20))
            (Text("Stream ").foregroundColor(Theme.text) + Text("Tube").foregroundColor(Theme.accent))
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.4)
        }
    }
}

/// `Chip`: 8pt corners, 12×7 padding.
struct ChipView: View {
    let title: String
    let selected: Bool
    var body: some View {
        Text(title)
            .font(.labelLarge)
            .foregroundStyle(selected ? Theme.chipSelectedText : Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? Theme.chipSelected : Theme.chip, in: RoundedRectangle(cornerRadius: 8))
            .animation(.easeOut(duration: 0.18), value: selected)
    }
}

/// A round image from a URL, the chip colour while it loads.
struct Avatar: View {
    let url: String
    let size: CGFloat
    var body: some View {
        AsyncImage(url: URL(string: url)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton }
            .frame(width: size, height: size)
            .clipShape(Circle())
    }
}
