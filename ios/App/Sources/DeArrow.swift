import CryptoKit
import SwiftUI

/// The DeArrow settings (Android's `da*` keys).
enum DeArrowPrefs {
    static let titles = "daTitles"
    static let thumbnails = "daThumbnails"
    static let server = "daServer"
    static let thumbServer = "daThumbServer"
    static let defaultServer = "https://sponsor.ajay.app"
    static let defaultThumbServer = "https://dearrow-thumb.ajay.app"

    static var serverURL: String { stored(server, defaultServer) }
    static var thumbServerURL: String { stored(thumbServer, defaultThumbServer) }

    /// As Android saves a server: trimmed, blank means the default, no trailing `/`.
    static func normalized(_ text: String, default fallback: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = Substring(t.isEmpty ? fallback : t)
        while s.hasSuffix("/") { s = s.dropLast() }
        return String(s)
    }

    private static func stored(_ key: String, _ fallback: String) -> String {
        normalized(UserDefaults.standard.string(forKey: key) ?? "", default: fallback)
    }
}

/// DeArrow's community title and thumbnail for a video (Android `Branding`); nil = original.
struct Branding: Equatable {
    var title: String?
    var thumbnail: String?
    static let none = Branding()
}

/// The DeArrow API (Android `DeArrow` in `data/services/Services.kt`): branding looked up by
/// a 4-character hash prefix, so the server never learns the video, kept in memory per
/// video. Failures are silent (the original title and thumbnail stay).
enum DeArrow {
    private static let cache = NSCache<NSString, Box>()
    private final class Box { let branding: Branding; init(_ b: Branding) { branding = b } }

    private struct DaTitle: Decodable { let title: String; let original: Bool?; let votes: Int?; let locked: Bool? }
    private struct DaThumb: Decodable { let timestamp: Double?; let original: Bool?; let votes: Int?; let locked: Bool? }
    private struct DaBranding: Decodable { let titles: [DaTitle]?; let thumbnails: [DaThumb]? }

    static func cached(_ videoId: String) -> Branding? { cache.object(forKey: videoId as NSString)?.branding }

    static func branding(_ videoId: String) async -> Branding {
        if let hit = cached(videoId) { return hit }
        let prefix = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined().prefix(4)
        guard let url = URL(string: "\(DeArrowPrefs.serverURL)/api/branding/\(prefix)") else { return .none }
        var req = URLRequest(url: url)
        req.setValue("StreamTube-iOS", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return .none }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let result: Branding
        if code == 404 {
            // nothing submitted for this prefix: remembered, as on Android
            result = .none
        } else if (200..<300).contains(code), let map = try? JSONDecoder().decode([String: DaBranding].self, from: data) {
            let b = map[videoId]
            // the first community entry that isn't the original and isn't voted down (or is locked)
            func usable(_ original: Bool?, _ locked: Bool?, _ votes: Int?) -> Bool { original != true && (locked == true || (votes ?? 0) >= 0) }
            let title = b?.titles?.first { usable($0.original, $0.locked, $0.votes) }.map { cleanTitle($0.title) }
            let thumb = b?.thumbnails?.first { usable($0.original, $0.locked, $0.votes) && $0.timestamp != nil }.map {
                "\(DeArrowPrefs.thumbServerURL)/api/v1/getThumbnail?videoID=\(videoId)&time=\($0.timestamp!)"
            }
            result = Branding(title: title, thumbnail: thumb)
        } else {
            return .none // an error is not remembered, so it's tried again later
        }
        cache.setObject(Box(result), forKey: videoId as NSString)
        return result
    }

    /// DeArrow marks titles that must not be auto-formatted with a leading '>'.
    private static func cleanTitle(_ t: String) -> String {
        (t.hasPrefix(">") ? String(t.dropFirst()) : t).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Android `rememberBranding`: shows `content` with the video's DeArrow title and thumbnail
/// (each nil when its setting is off or there is none), loaded once per video while shown.
struct WithBranding<Content: View>: View {
    let video: Video
    @ViewBuilder let content: (Branding) -> Content
    @AppStorage(DeArrowPrefs.titles) private var titles = false
    @AppStorage(DeArrowPrefs.thumbnails) private var thumbnails = false
    @State private var loaded: (id: String, branding: Branding)?

    var body: some View {
        let on = titles || thumbnails
        let b = on ? (loaded?.id == video.id ? loaded?.branding : nil) ?? DeArrow.cached(video.id) ?? .none : .none
        content(Branding(title: titles ? b.title : nil, thumbnail: thumbnails ? b.thumbnail : nil))
            .task(id: on ? video.id : "") {
                guard on, DeArrow.cached(video.id) == nil else { return }
                let id = video.id
                let result = await DeArrow.branding(id)
                if result != .none { loaded = (id, result) }
            }
    }
}

/// A video's title, or its DeArrow title when "DeArrow titles" is on (the watch page's title).
struct DeArrowTitle: View {
    let video: Video
    let original: String
    var body: some View {
        WithBranding(video: video) { Text($0.title ?? original) }
    }
}
