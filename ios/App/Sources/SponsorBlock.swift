import CryptoKit
import SwiftUI

/// What to do with a SponsorBlock category (Android `SegmentAction`).
enum SegmentAction: String, CaseIterable {
    case skip, ask, show, off

    var label: String {
        switch self {
        case .skip: "Skip automatically"
        case .ask: "Show a skip button"
        case .show: "Show in seek bar"
        case .off: "Disable"
        }
    }
}

/// SponsorBlock's categories, their colours and default actions (Android `SbCategory`).
enum SbCategory: String, CaseIterable, Identifiable {
    case sponsor, selfpromo, interaction, intro, outro, preview, filler
    case musicOfftopic = "music_offtopic"
    case highlight = "poi_highlight"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sponsor: "Sponsor"
        case .selfpromo: "Unpaid / self promotion"
        case .interaction: "Interaction reminder"
        case .intro: "Intermission / intro animation"
        case .outro: "Endcards / credits"
        case .preview: "Preview / recap"
        case .filler: "Filler tangent / jokes"
        case .musicOfftopic: "Music: non-music section"
        case .highlight: "Highlight"
        }
    }

    var description: String {
        switch self {
        case .sponsor: "Paid promotion, paid referrals and direct advertisements"
        case .selfpromo: "Merchandise, donations, or information about who they collaborated with"
        case .interaction: "Reminders to like, subscribe or follow them in the middle of content"
        case .intro: "An interval without actual content: a pause, a static frame, a repeating animation"
        case .outro: "Credits or when the YouTube endcards appear"
        case .preview: "A quick recap of previous episodes, or a preview of what's coming up"
        case .filler: "Tangential scenes added only for filler or humor"
        case .musicOfftopic: "Only for use in music videos: parts not covered by another category"
        case .highlight: "The part of the video most people are looking for"
        }
    }

    var color: Color {
        let hex: UInt32 = switch self {
        case .sponsor: 0x00D400
        case .selfpromo: 0xFFFF00
        case .interaction: 0xCC00FF
        case .intro: 0x00FFFF
        case .outro: 0x0202ED
        case .preview: 0x008FD6
        case .filler: 0x7300FF
        case .musicOfftopic: 0xFF9900
        case .highlight: 0xFF1684
        }
        return Color(hex: hex)
    }

    var defaultAction: SegmentAction {
        switch self {
        case .sponsor, .selfpromo, .interaction, .musicOfftopic: .skip
        case .intro, .outro, .highlight: .ask
        case .preview, .filler: .show
        }
    }

    /// The action chosen in Settings (`sb_<key>`), else the default.
    var action: SegmentAction {
        UserDefaults.standard.string(forKey: "sb_\(rawValue)").flatMap(SegmentAction.init) ?? defaultAction
    }
}

/// A skippable part of a video (Android `Segment`), in seconds.
struct Segment: Identifiable, Equatable {
    let id: String
    let category: SbCategory
    let start: Double
    let end: Double
    let actionType: String

    var isHighlight: Bool { category == .highlight || actionType == "poi" }
}

/// The SponsorBlock settings (Android's `sb*` keys).
enum SBPrefs {
    static let enabled = "sbEnabled"
    static let showToast = "sbShowToast"
    static let minDuration = "sbMinDuration"
    static let server = "sbServer"
    static let userId = "sbUserId"
    static let defaultServer = "https://sponsor.ajay.app"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabled) as? Bool ?? true }
    static var serverURL: String {
        let s = UserDefaults.standard.string(forKey: server) ?? ""
        return (s.isEmpty ? defaultServer : s).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

/// The SponsorBlock API (Android `data/services/Services.kt`): segments by hash prefix,
/// so the server never learns which video is watched, skip reports and user stats.
enum SponsorBlock {
    private static let cache = NSCache<NSString, Box>()
    private final class Box { let segments: [Segment]; init(_ s: [Segment]) { segments = s } }

    private struct SbVideo: Decodable { let videoID: String; let segments: [SbSegment]? }
    private struct SbSegment: Decodable { let category: String; let actionType: String?; let segment: [Double]; let UUID: String }

    struct UserInfo: Decodable {
        var minutesSaved: Double = 0
        var segmentCount: Int = 0
        var viewCount: Int = 0
    }

    private static func get(_ url: URL) async throws -> Data? {
        var req = URLRequest(url: url)
        req.setValue("StreamTube-iOS", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200..<300).contains(code) else { throw CoreError(message: "SponsorBlock: HTTP \(code)") }
        return data
    }

    /// The video's segments, sorted by start.
    static func segments(_ videoId: String) async throws -> [Segment] {
        if let hit = cache.object(forKey: videoId as NSString) { return hit.segments }
        let hash = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        var c = URLComponents(string: "\(SBPrefs.serverURL)/api/skipSegments/\(hash.prefix(4))")!
        c.queryItems = [
            URLQueryItem(name: "categories", value: "[" + SbCategory.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",") + "]"),
            URLQueryItem(name: "actionTypes", value: "[\"skip\",\"poi\",\"mute\"]"),
        ]
        guard let url = c.url else { return [] }
        let list: [Segment]
        if let data = try await get(url) {
            let videos = try JSONDecoder().decode([SbVideo].self, from: data)
            list = (videos.first { $0.videoID == videoId }?.segments ?? []).compactMap { s in
                guard let cat = SbCategory(rawValue: s.category), let start = s.segment.first else { return nil }
                return Segment(id: s.UUID, category: cat, start: start, end: s.segment.count > 1 ? s.segment[1] : start, actionType: s.actionType ?? "skip")
            }
            .sorted { $0.start < $1.start }
        } else {
            list = []
        }
        cache.setObject(Box(list), forKey: videoId as NSString)
        return list
    }

    /// Tells the server a segment was skipped (it counts for whoever submitted it).
    static func reportSkip(_ uuid: String) {
        var c = URLComponents(string: "\(SBPrefs.serverURL)/api/viewedVideoSponsorTime")!
        c.queryItems = [URLQueryItem(name: "UUID", value: uuid)]
        guard let url = c.url else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        URLSession.shared.dataTask(with: req).resume()
    }

    static func userInfo(_ privateId: String) async throws -> UserInfo {
        var c = URLComponents(string: "\(SBPrefs.serverURL)/api/userInfo")!
        c.queryItems = [URLQueryItem(name: "userID", value: privateId)]
        guard let url = c.url, let data = try await get(url) else { return UserInfo() }
        return try JSONDecoder().decode(UserInfo.self, from: data)
    }

    /// A new private user ID: 36 random letters and digits.
    static func newUserId() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<36).map { _ in chars.randomElement()! })
    }
}
