import SwiftUI

/// The Android app's palette (`ui/theme/Theme.kt`), dark and light; the app follows the system setting.
enum Theme {
    static let bg = dynamic(0x0f0f0f, 0xffffff)
    static let text = dynamic(0xf1f1f1, 0x0f0f0f)
    /// onSurfaceVariant: secondary text
    static let text2 = dynamic(0xaaaaaa, 0x606060)
    /// secondary: links
    static let link = dynamic(0x3ea6ff, 0x065fd4)
    /// surfaceContainer (mini player)
    static let container = dynamic(0x212121, 0xf2f2f2)
    static let containerHigh = dynamic(0x282828, 0xebebeb)
    /// chips and pills: white 10% / black 5%
    static let chip = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.05) })
    static let chipSelected = dynamic(0xf1f1f1, 0x0f0f0f)
    static let chipSelectedText = dynamic(0x0f0f0f, 0xffffff)
    static let divider = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.10) })
    static let skeleton = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.07) })
    /// primary: the accent (default `#FF0033`)
    static let accent = Color(hex: 0xff0033)
    static let live = Color(hex: 0xcc0000)

    private static func dynamic(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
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
