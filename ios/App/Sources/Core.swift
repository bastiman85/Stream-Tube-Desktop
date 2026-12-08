import Foundation

/// A video card (ios/core `Video`).
struct Video: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let channel: String
    let channel_id: String
    let avatar: String
    let length: String
    let views: String
    let published: String
    let thumbnail: String
    let is_live: Bool

    /// The card's meta line, `channel • 1.2M views • 3 days ago` (Android `util/Format.kt`).
    var meta: String { [channel, views, published].filter { !$0.isEmpty }.joined(separator: " • ") }
}

/// The watch page around the player (ios/core `Watch`).
struct Watch: Decodable {
    let title: String
    let views: String
    let date: String
    let likes: String
    let channel: String
    let channel_id: String
    let avatar: String
    let subscribers: String
    let description: String
    let comment_count: String
    /// the first page of comments, for `Core.comments`
    let comments_token: String?
    let related: [Video]
}

/// A comment or reply (ios/core `comments::Comment`).
struct Comment: Decodable, Identifiable, Hashable {
    let id: String
    let author: String
    let author_avatar: String
    let text: String
    let published: String
    let likes: String
    let reply_count: String
    let replies_token: String?
    let is_creator: Bool
    let is_pinned: Bool
    let hearted: Bool
}

/// A page of comments or replies (ios/core `comments::CommentPage`).
struct CommentPage: Decodable {
    let count: String
    let comments: [Comment]
    let continuation: String?
}

/// A playback reported to the watch history (ios/core `tracking::Tracker`), handed back
/// with each report.
struct Tracker: Codable {
    let video_id: String
    let playback: String
    let watchtime: String
    let cpn: String
    let len: Double
}

/// One watchtime report (ios/core `tracking::Report`).
struct TrackReport: Encodable {
    let cmt: Double
    let st: Double
    let playing: Bool
    let rt: Double
    let last: Bool
}

/// The account's rating of a video, as it is sent to YouTube.
enum Rating: String {
    case like, dislike, removelike
}

/// What to play (ios/core `Playback`).
struct Playback: Decodable {
    let id: String
    let title: String
    let channel: String
    let seconds: UInt64
    let is_live: Bool
    let hls_url: String
}

/// A page of videos and where the next one starts (ios/core `Feed`).
struct Feed: Decodable {
    let videos: [Video]
    let continuation: String?
}

/// A sign-in code to approve at youtube.com/activate (ios/core `account::DeviceCode`).
struct DeviceCode: Decodable, Equatable {
    let user_code: String
    let verification_url: String
    let device_code: String
    let interval: UInt64
    let expires_in: UInt64
}

/// Where a sign-in stands (ios/core `account::LoginPoll`).
struct LoginPoll: Decodable {
    let status: String
    let refresh_token: String?
    let access_token: String?
    let expires_in: UInt64?
}

struct AccessToken: Decodable {
    let access_token: String
    let expires_in: UInt64
}

/// The signed-in account (ios/core `account::Account`).
struct AccountInfo: Codable, Equatable {
    let name: String
    let handle: String?
    let avatar: String?
}

/// One of the account's playlists (ios/core `account::Playlist`).
struct Playlist: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let thumbnail: String
    /// "12 videos", as YouTube words it
    let count: String
}

/// A playlist's videos (ios/core `account::PlaylistPage`).
struct PlaylistPage: Decodable {
    let title: String
    let count: String
    let owner: String
    let videos: [Video]
    let continuation: String?
}

struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The Rust core. Its calls block on the network, so they run off the main thread.
enum Core {
    private struct Reply<T: Decodable>: Decodable {
        let ok: T?
        let error: String?
    }

    private static func decode<T: Decodable>(_ raw: UnsafeMutablePointer<CChar>?) throws -> T {
        guard let raw else { throw CoreError(message: "No reply from the core") }
        defer { st_free(raw) }
        let reply = try JSONDecoder().decode(Reply<T>.self, from: Data(String(cString: raw).utf8))
        if let ok = reply.ok { return ok }
        throw CoreError(message: reply.error ?? "Unknown error")
    }

    static func search(_ query: String) async throws -> [Video] {
        try await Task.detached(priority: .userInitiated) { try decode(query.withCString { st_search($0) }) }.value
    }

    static func watch(_ id: String) async throws -> Watch {
        try await Task.detached(priority: .userInitiated) { try decode(id.withCString { st_watch($0) }) }.value
    }

    static func playback(_ id: String) async throws -> Playback {
        try await Task.detached(priority: .userInitiated) { try decode(id.withCString { st_playback($0) }) }.value
    }

    /// The Shorts feed; `nil` for the first page, then the returned continuation.
    static func shorts(_ token: String?) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) {
            if let token { return try decode(token.withCString { st_shorts($0) }) }
            return try decode(st_shorts(nil))
        }.value
    }

    /// A page of comments or replies: a watch page's `comments_token`, a page's
    /// `continuation` or a comment's `replies_token`.
    static func comments(_ token: String) async throws -> CommentPage {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_comments($0) }) }.value
    }

    // ---- sign-in and the signed-in account ----

    /// The account's watch history, most recent first.
    static func history(_ token: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_history($0) }) }.value
    }

    /// Starts reporting a playback to the watch history (sends the playback ping).
    static func trackStart(_ token: String, id: String, position: Double, length: Double) async throws -> Tracker {
        try await Task.detached(priority: .utility) {
            try decode(token.withCString { t in id.withCString { st_track_start(t, $0, position, length) } })
        }.value
    }

    /// Reports watched time for a playback `trackStart` began.
    static func trackReport(_ token: String, tracker: Tracker, report: TrackReport) async throws {
        let t = String(decoding: try JSONEncoder().encode(tracker), as: UTF8.self)
        let r = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        try await Task.detached(priority: .utility) {
            let raw = token.withCString { a in t.withCString { tt in r.withCString { st_track_report(a, tt, $0) } } }
            try checkEmpty(raw)
        }.value
    }

    /// A `{"ok": null}` reply, or its error.
    private static func checkEmpty(_ raw: UnsafeMutablePointer<CChar>?) throws {
        guard let raw else { throw CoreError(message: "No reply from the core") }
        defer { st_free(raw) }
        let reply = try JSONSerialization.jsonObject(with: Data(String(cString: raw).utf8)) as? [String: Any]
        if let error = reply?["error"] as? String { throw CoreError(message: error) }
    }

    /// Likes, dislikes or clears the account's rating of a video.
    static func rate(_ token: String, id: String, _ rating: Rating) async throws {
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(token.withCString { t in id.withCString { i in rating.rawValue.withCString { st_rate(t, i, $0) } } })
        }.value
    }

    static func loginStart() async throws -> DeviceCode {
        try await Task.detached(priority: .userInitiated) { try decode(st_login_start()) }.value
    }

    static func loginPoll(_ deviceCode: String) async throws -> LoginPoll {
        try await Task.detached(priority: .userInitiated) { try decode(deviceCode.withCString { st_login_poll($0) }) }.value
    }

    /// A new access token; throws `CoreError("revoked")` once the grant is gone.
    static func refresh(_ refreshToken: String) async throws -> AccessToken {
        try await Task.detached(priority: .userInitiated) { try decode(refreshToken.withCString { st_refresh($0) }) }.value
    }

    static func account(_ token: String) async throws -> AccountInfo {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_account($0) }) }.value
    }

    static func home(_ token: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_home($0) }) }.value
    }

    static func subscriptions(_ token: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_subscriptions($0) }) }.value
    }

    /// The next page of a signed-in feed or playlist.
    static func more(_ token: String, continuation: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in continuation.withCString { st_continue(t, $0) } })
        }.value
    }

    static func playlists(_ token: String) async throws -> [Playlist] {
        try await Task.detached(priority: .userInitiated) { try decode(token.withCString { st_playlists($0) }) }.value
    }

    static func playlist(_ token: String, id: String) async throws -> PlaylistPage {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in id.withCString { st_playlist(t, $0) } })
        }.value
    }
}
