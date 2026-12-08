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
}
