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
    let related: [Video]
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

    // ---- sign-in and the signed-in account ----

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
