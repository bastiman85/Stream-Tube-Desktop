import SwiftUI

/// The caption settings' keys and values (Android `K.captionsByDefault`, `captionLanguage`,
/// `captionScale`, `captionBackground`).
enum CaptionPrefs {
    /// captions turn on by themselves when a video has them (default off)
    static let byDefault = "captionsByDefault"
    /// a language code from `ContentLocale.languages`; empty is the app's language
    static let language = "captionLanguage"
    /// the text size, 1 = 100% (default)
    static let scale = "captionScale"
    /// true: a dark box behind each line (default); false: an outline and no box
    static let background = "captionBackground"

    /// Android's `CAPTION_SIZES`.
    static let sizes: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]

    static var onByDefault: Bool { UserDefaults.standard.bool(forKey: byDefault) }
    /// the chosen language, nil for "Same as the app"
    static var preferredLanguage: String? {
        let code = UserDefaults.standard.string(forKey: language) ?? ""
        return code.isEmpty ? nil : code
    }
}

/// Captions (Android `captionItems`): on by default, the language, size and background,
/// and a preview.
struct CaptionSettings: View {
    @AppStorage(CaptionPrefs.byDefault) private var byDefault = false
    @AppStorage(CaptionPrefs.language) private var language = ""
    @AppStorage(CaptionPrefs.scale) private var scale = 1.0
    @AppStorage(CaptionPrefs.background) private var background = true

    var body: some View {
        PrefToggle(title: "Captions on by default", on: "Captions turn on when a video has them", off: "Turn captions on from the player", value: $byDefault)
        PrefChoice(title: "Preferred language", options: ContentLocale.languages.map { ($0.0, $0.0.isEmpty ? "Same as the app" : $0.1) }, value: $language,
                   description: "Used when captions turn on automatically. Auto-generated captions are used if no others exist.")
        PrefChoice(title: "Caption size", options: CaptionPrefs.sizes.map { ($0, $0 == 1 ? "100% (default)" : "\(Int($0 * 100))%") }, value: sizeBinding)
        PrefToggle(title: "Caption background", on: "Captions sit on a dark box", off: "Captions have an outline and no box", value: $background)
        CaptionPreview(scale: scale, background: background)
    }

    /// A stored size between two steps selects the nearest (Android `floatChoice`).
    private var sizeBinding: Binding<Double> {
        Binding {
            CaptionPrefs.sizes.min { abs($0 - scale) < abs($1 - scale) } ?? 1
        } set: { scale = $0 }
    }
}

/// Android `CaptionPreview`: a sample line in the current style over a video-like panel.
private struct CaptionPreview: View {
    let scale: Double
    let background: Bool

    var body: some View {
        // Android's fixed stand-in for a video frame
        LinearGradient(colors: [Color(hex: 0x3A4A5A), Color(hex: 0x1B2530)], startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(height: 120)
            .overlay(alignment: .bottom) {
                CaptionLine(text: "Captions look like this", size: 16 * scale, background: background)
                    .padding(.bottom, 14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 20).padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Preview: Captions look like this")
    }
}
