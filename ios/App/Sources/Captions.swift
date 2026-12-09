import AVFoundation
import SwiftUI

/// A caption track's cues, sorted by start, and the lines on screen at a time.
struct CueTimeline {
    private var cues: [Cue] = []

    init(_ cues: [Cue] = []) {
        self.cues = cues.sorted { $0.start < $1.start }
    }

    /// The cues on screen at `t` (auto-generated tracks roll up, so up to two overlap),
    /// one per line, oldest first; nil when none is.
    func text(at t: Double) -> String? {
        guard t.isFinite else { return nil }
        // the last cue that has started, then back over the ones that may still show
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        var lines: [String] = []
        var i = lo - 1
        while i >= 0, lo - i <= 20, lines.count < 3 {
            if cues[i].end > t { lines.insert(cues[i].text, at: 0) }
            i -= 1
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

extension CaptionTrack {
    /// The track captions turn on in: Settings > Captions > Preferred language's, else
    /// ("Same as the app") the content language's, else the device language's, else the
    /// first. In a language an uploaded track comes before an auto-generated one, so
    /// auto-generated captions are used only when no others exist (Android prefers the
    /// subtitle role the same way).
    static func preferred(in tracks: [CaptionTrack]) -> CaptionTrack? {
        let primary = { (code: String) in code.split(separator: "-").first.map { $0.lowercased() } ?? "" }
        let app = [ContentLocale.resolved.hl, Locale.current.language.languageCode?.identifier ?? "en"]
        let languages = ([CaptionPrefs.preferredLanguage].compactMap { $0 } + app).map(primary)
        for lang in languages {
            let matching = tracks.filter { primary($0.lang) == lang }
            if let t = matching.first(where: { !$0.auto }) ?? matching.first { return t }
        }
        return tracks.first
    }
}

/// An audio track of the playing video: an option of the HLS `.audible` group, named
/// the way YouTube names it, with the original marked.
struct AudioChoice: Identifiable, Equatable {
    let option: AVMediaSelectionOption
    /// "American English (original)", "Deutsch (dubbed)"
    let label: String
    let original: Bool

    var id: ObjectIdentifier { ObjectIdentifier(option) }

    static func == (a: AudioChoice, b: AudioChoice) -> Bool { a.option == b.option }

    /// The group's options with what the core read from the manifest (AVFoundation
    /// doesn't expose YouTube's attributes), the original first, each name once. An option
    /// is matched by its NAME (in its `m3u8/NAME` metadata; `displayName` is the language
    /// in the device's words), else by its language. Without the core's list a NAME ending
    /// in "original" marks it.
    static func list(_ options: [AVMediaSelectionOption], tracks: [AudioTrack]) async -> [AudioChoice] {
        var out: [AudioChoice] = []
        for option in options {
            let lang = option.extendedLanguageTag ?? ""
            let item = AVMetadataItem.metadataItems(from: option.commonMetadata, filteredByIdentifier: AVMetadataIdentifier(rawValue: "m3u8/NAME")).first
            let hlsName = (try? await item?.load(.stringValue)) ?? nil
            let track = tracks.first { $0.name == hlsName && $0.lang == lang } ?? tracks.first { $0.lang == lang && !lang.isEmpty }
            let role = track?.role ?? ((hlsName ?? "").lowercased().hasSuffix("original") ? "original" : "")
            var name = track?.label ?? hlsName ?? option.displayName
            // YouTube names a few languages by their code ("bn - dubbed")
            if name == lang, let full = Locale.current.localizedString(forIdentifier: lang) { name = full }
            // isolated, so a right-to-left name ("العربية") doesn't turn the line around
            name = "\u{2068}\(name)\u{2069}"
            let label = switch role {
            case "original": "\(name) (original)"
            case "dubbed", "dubbed-auto": "\(name) (dubbed)"
            case "descriptive": "\(name) (descriptive)"
            default: name
            }
            if !out.contains(where: { $0.label == label }) {
                out.append(AudioChoice(option: option, label: label, original: role == "original"))
            }
        }
        return out.filter(\.original) + out.filter { !$0.original }
    }

    /// Selects the original audio track on an item before it plays: every rendition of a
    /// dubbed video is `DEFAULT=NO`, so AVPlayer would play the first one (Arabic) or the
    /// device language's dub. Also turns the manifest's own subtitles off. Returns the
    /// audio group and its choices (nil without an audio group).
    @MainActor
    static func selectOriginal(_ asset: AVURLAsset, item: AVPlayerItem, hls: String) async -> (group: AVMediaSelectionGroup, choices: [AudioChoice])? {
        async let tracks = try? Core.audioTracks(hls)
        let group = try? await asset.loadMediaSelectionGroup(for: .audible)
        let known = await tracks ?? []
        if let legible = try? await asset.loadMediaSelectionGroup(for: .legible) { item.select(nil, in: legible) }
        guard let group else { return nil }
        let choices = await list(group.options, tracks: known)
        if let original = choices.first(where: \.original) { item.select(original.option, in: group) }
        return (group, choices)
    }
}

/// The captions over the video (YouTube's style): white text centred at the bottom, above
/// the controls while they show, in the size and background set in Settings > Captions.
struct CaptionOverlay: View {
    let text: String
    let fullscreen: Bool
    @AppStorage(CaptionPrefs.scale) private var scale = 1.0
    @AppStorage(CaptionPrefs.background) private var background = true

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(text.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                CaptionLine(text: String(line), size: (fullscreen ? 20 : 14) * scale, background: background)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One caption line (Android `CaptionStyleCompat`): white medium text on a see-through
/// black box, or with a black outline and no box.
struct CaptionLine: View {
    let text: String
    /// points
    let size: Double
    let background: Bool

    var body: some View {
        let label = Text(text)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
        if background {
            label
                .padding(.horizontal, size * 0.4).padding(.vertical, size * 0.15)
                .background(.black.opacity(0.75))
        } else {
            // an outline: the text's shape in black, a hair out on every side
            let w = max(1, size / 14)
            label
                .shadow(color: .black, radius: 0, x: w, y: 0)
                .shadow(color: .black, radius: 0, x: -w, y: 0)
                .shadow(color: .black, radius: 0, x: 0, y: w)
                .shadow(color: .black, radius: 0, x: 0, y: -w)
                .padding(.horizontal, size * 0.4).padding(.vertical, size * 0.15)
        }
    }
}
