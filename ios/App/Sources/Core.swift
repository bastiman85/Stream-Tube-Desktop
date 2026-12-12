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
    /// how much of it the account has watched, 0 to 100 (YouTube's red bar; 100 also
    /// for its "Watched" label); nil when the core didn't say
    var progress: Int? = nil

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
    /// the player bar's chapters, else the description's (ios/core `chapters::Chapter`)
    let chapters: [Chapter]
    let related: [Video]
}

/// A chapter of the video (Android `Chapter`).
struct Chapter: Decodable, Hashable {
    let title: String
    /// seconds
    let start: Double
    /// empty for chapters from the description
    let thumbnail: String
}

extension [Chapter] {
    /// The chapter playing at `seconds` (Android: the last one starting at or before it).
    func at(_ seconds: Double) -> Chapter? { last { $0.start <= seconds } }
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
    /// the account's reaction: "like", "dislike" or "" (signed in only)
    let reaction: String
    /// the like count with the account's like in it
    let likes_liked: String
    /// `Core.commentReact`'s commands per button (signed in only; empty: no such button)
    let like_actions: [String]
    let unlike_actions: [String]
    let dislike_actions: [String]
    let undislike_actions: [String]
    /// what a reply is posted with (signed in only)
    let reply_params: String?
}

/// A page of comments or replies (ios/core `comments::CommentPage`).
struct CommentPage: Decodable {
    let count: String
    let comments: [Comment]
    let continuation: String?
    /// what a new comment is posted with (signed in, on a video's first page)
    let create_params: String?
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
    /// the video's caption tracks (the player draws them: `Core.captions`)
    let captions: [CaptionTrack]
    /// thumbnail sheets for the seek bar's scrub preview
    let storyboard: Storyboard?
}

/// A video's storyboard (ios/core `Storyboard`): sheets of `cols` x `rows` frames of
/// `width` x `height` pixels, one every `interval_ms` (0: spread over the length).
struct Storyboard: Decodable, Equatable {
    /// a sheet's URL, `$M` standing for the sheet's number
    let url: String
    let width: Int
    let height: Int
    let count: Int
    let cols: Int
    let rows: Int
    let interval_ms: Int

    /// The sheet and the frame's pixel rectangle in it for a time.
    func frame(at seconds: Double, length: Double) -> (url: URL, rect: CGRect)? {
        let i = interval_ms > 0 ? Int(seconds * 1000) / interval_ms : length > 0 ? Int(seconds / length * Double(count)) : 0
        let index = min(max(i, 0), count - 1)
        let perSheet = cols * rows
        let within = index % perSheet
        guard let url = URL(string: url.replacingOccurrences(of: "$M", with: String(index / perSheet))) else { return nil }
        return (url, CGRect(x: within % cols * width, y: within / cols * height, width: width, height: height))
    }
}

/// A caption track of a video (ios/core `captions::CaptionTrack`).
struct CaptionTrack: Decodable, Hashable {
    /// BCP-47 code: "en", "pt-BR"
    let lang: String
    /// as YouTube names it: "English", "English (auto-generated)"
    let name: String
    /// its json3 file, for `Core.captions`
    let url: String
    /// made by speech recognition
    let auto: Bool
}

/// One caption on screen from `start` to `end`, in seconds (ios/core `captions::Cue`).
struct Cue: Decodable {
    let start: Double
    let end: Double
    let text: String
}

/// An audio rendition of the HLS manifest (ios/core `captions::AudioTrack`).
struct AudioTrack: Decodable {
    /// the rendition's NAME, which is the media selection option's `m3u8/NAME` metadata
    let name: String
    /// NAME without YouTube's " - original" / " - dubbed" ending
    let label: String
    /// LANGUAGE, the option's `extendedLanguageTag`
    let lang: String
    let id: String
    /// "original", "dubbed", "dubbed-auto", "descriptive", "secondary" or ""
    let role: String
}

/// A page of videos and where the next one starts (ios/core `Feed`).
struct Feed: Decodable {
    let videos: [Video]
    let continuation: String?
    /// the subscriptions feed's first page: YouTube's "Most relevant" picks and the Shorts,
    /// apart from the latest videos in `videos`
    var relevant: [Video]? = nil
    var shorts: [Video]? = nil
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

/// A playlist in "Save video to..." (ios/core `account::SaveOption`): whether it holds the video.
struct SaveOption: Decodable, Hashable {
    let id: String
    let title: String
    let contains: Bool
}

/// A playlist's videos (ios/core `account::PlaylistPage`).
struct PlaylistPage: Decodable {
    let title: String
    let count: String
    let owner: String
    let videos: [Video]
    let continuation: String?
}

/// A channel's page (ios/core `channel::Channel`): the header, the tabs and the Home tab.
struct ChannelPage: Decodable {
    let id: String
    let name: String
    /// "@mkbhd"
    let handle: String
    let avatar: String
    let banner: String
    /// "21.5M subscribers", as YouTube words it; empty when hidden
    let subscribers: String
    /// "1.8K videos"
    let video_count: String
    let description: String
    let tabs: [ChannelTab]
    /// the Home tab: the featured video, then the channel's shelves
    let featured: Video?
    let shelves: [ChannelShelf]
}

/// One of a channel's tabs (ios/core `channel::ChannelTab`).
struct ChannelTab: Decodable, Hashable {
    /// in the content language
    let title: String
    /// what the tab is in any language: "featured", "videos", "shorts", "streams", "playlists", ...
    let kind: String
    /// what `Core.channelTab` loads it with
    let params: String?
}

/// A Home tab shelf (ios/core `channel::Shelf`).
struct ChannelShelf: Decodable {
    let title: String
    /// a row of Shorts
    let shorts: Bool
    let videos: [Video]
    let playlists: [Playlist]
    let channels: [ChannelRef]
}

/// A channel a page links to (ios/core `channel::ChannelRef`).
struct ChannelRef: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let avatar: String
    let subscribers: String
}

/// A page of a channel's tab (ios/core `channel::ChannelItems`).
struct ChannelItems: Decodable {
    var videos: [Video]
    var playlists: [Playlist]
    var channels: [ChannelRef]
    var continuation: String?
}

/// A quality a video can be downloaded in: H.264 at that height (ios/core `downloads::Quality`).
struct DownloadQuality: Decodable, Hashable {
    let height: Int
    let fps: Int
    /// bytes of the video and the audio together
    let size: Int64

    /// "1080p60", "720p"
    var label: String { fps > 30 ? "\(height)p\(fps)" : "\(height)p" }
}

/// What a video can be downloaded as (ios/core `downloads::DownloadInfo`).
struct DownloadInfo: Decodable {
    let id: String
    let title: String
    let channel: String
    let seconds: UInt64
    let thumbnail: String
    /// highest first
    let qualities: [DownloadQuality]
    /// bytes of the M4A; 0 when there is none
    let audio_size: Int64
}

/// Where a download job stands (ios/core `downloads::Progress`).
struct DownloadProgress: Decodable {
    /// "running", "done", "failed" or "cancelled"
    let state: String
    let received: Int64
    /// 0 until the formats are known
    let total: Int64
    /// the video's height and frame rate; 0 for audio only
    let height: Int
    let fps: Int
    let video_file: String?
    let audio_file: String?
    /// the streams' real lengths in ms (0 when unknown): AVFoundation reads YouTube's DASH
    /// files as about twice as long
    let video_ms: Int64
    let audio_ms: Int64
    let error: String?
}

/// IPv4 only and the proxy of the core's requests (ios/core `network`), Android's keys.
struct NetworkConfig: Encodable, Equatable {
    let ipv4_only: Bool
    /// "none", "http" or "socks"
    let proxy_type: String
    let proxy_host: String
    let proxy_port: Int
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

    /// The cues of a caption track (a `Playback` caption's `url`).
    static func captions(_ url: String) async throws -> [Cue] {
        try await Task.detached(priority: .userInitiated) { try decode(url.withCString { st_captions($0) }) }.value
    }

    /// The audio renditions of a `Playback`'s HLS manifest, with the original marked.
    static func audioTracks(_ hlsURL: String) async throws -> [AudioTrack] {
        try await Task.detached(priority: .userInitiated) { try decode(hlsURL.withCString { st_audio_tracks($0) }) }.value
    }

    /// The Shorts feed; `nil` for the first page, then the returned continuation.
    static func shorts(_ token: String?) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) {
            if let token { return try decode(token.withCString { st_shorts($0) }) }
            return try decode(st_shorts(nil))
        }.value
    }

    /// The content language and region of every later call.
    static func setLocale(_ hl: String, _ gl: String) {
        hl.withCString { h in gl.withCString { st_set_locale(h, $0) } }
    }

    /// IPv4 only and the proxy of every later core request (not AVPlayer's or URLSession's).
    static func setNetwork(_ config: NetworkConfig) throws {
        let json = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        try checkEmpty(json.withCString { st_set_network($0) })
    }

    /// A page of comments or replies: a watch page's `comments_token`, a page's
    /// `continuation` or a comment's `replies_token`.
    /// With the account's access token they carry its reactions and the commands to
    /// react, reply and post.
    static func comments(_ token: String, as accessToken: String? = nil) async throws -> CommentPage {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in (accessToken ?? "").withCString { st_comments(t, $0) } })
        }.value
    }

    /// Likes, dislikes or takes back a reaction to a comment (one of its `*_actions`).
    static func commentReact(_ accessToken: String, actions: [String]) async throws {
        let json = String(decoding: try JSONEncoder().encode(actions), as: UTF8.self)
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(accessToken.withCString { a in json.withCString { st_comment_react(a, $0) } })
        }.value
    }

    /// Posts a comment (a page's `create_params`) or a reply (a comment's `reply_params`):
    /// the new comment, when YouTube's answer has it.
    static func commentPost(_ accessToken: String, params: String, text: String, reply: Bool) async throws -> [Comment] {
        try await Task.detached(priority: .userInitiated) {
            let page: CommentPage = try decode(accessToken.withCString { a in
                params.withCString { p in text.withCString { st_comment_post(a, p, $0, reply ? 1 : 0) } }
            })
            return page.comments
        }.value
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

    /// The next page of the watch history (its videos stay removable).
    static func historyMore(_ token: String, continuation: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in continuation.withCString { st_history_continue(t, $0) } })
        }.value
    }

    /// Removes a video from the account's watch history (it must be on a history page
    /// loaded since launch).
    static func removeFromHistory(_ token: String, id: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(token.withCString { t in id.withCString { st_history_remove(t, $0) } })
        }.value
    }

    /// Removes videos from one of the account's playlists ("WL" for Watch later).
    static func removeFromPlaylist(_ token: String, playlist: String, ids: [String]) async throws {
        let json = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(token.withCString { t in playlist.withCString { p in json.withCString { st_playlist_remove(t, p, $0) } } })
        }.value
    }

    /// Adds a video to one of the account's playlists ("WL" for Watch later);
    /// `removeFromPlaylist` takes it out.
    static func addToPlaylist(_ token: String, playlist: String, id: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(token.withCString { t in playlist.withCString { p in id.withCString { st_playlist_add(t, p, $0) } } })
        }.value
    }

    /// The account's playlists for "Save video to...", each with whether it holds the
    /// video; empty when YouTube sends none.
    static func saveOptions(_ token: String, id: String) async throws -> [SaveOption] {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in id.withCString { st_save_options(t, $0) } })
        }.value
    }

    /// Saves a video to Watch later, or takes it out when it is there: true when saved.
    static func toggleWatchLater(_ token: String, id: String) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in id.withCString { st_watch_later(t, $0) } })
        }.value
    }

    /// A new private playlist with the video in it: its id.
    static func createPlaylist(_ token: String, title: String, id: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in title.withCString { n in id.withCString { st_playlist_create(t, n, $0) } } })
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

    // ---- channels ----

    /// A channel's header, tabs and Home tab.
    static func channel(_ id: String) async throws -> ChannelPage {
        try await Task.detached(priority: .userInitiated) { try decode(id.withCString { st_channel($0) }) }.value
    }

    /// A channel tab's first page (its `params`).
    static func channelTab(_ id: String, params: String) async throws -> ChannelItems {
        try await Task.detached(priority: .userInitiated) {
            try decode(id.withCString { i in params.withCString { st_channel_tab(i, $0) } })
        }.value
    }

    /// A channel tab's next page; the cards that don't name their channel get this one's.
    static func channelMore(_ token: String, channel: ChannelPage) async throws -> ChannelItems {
        let (id, name, avatar) = (channel.id, channel.name, channel.avatar)
        return try await Task.detached(priority: .userInitiated) {
            try decode(token.withCString { t in id.withCString { i in name.withCString { n in avatar.withCString { st_channel_continue(t, i, n, $0) } } } })
        }.value
    }

    /// A channel found by its exact name (a Short's player has only the name); nil when none is.
    static func channelLookup(_ name: String) async throws -> ChannelRef? {
        try await Task.detached(priority: .userInitiated) { try decodeOptional(name.withCString { st_channel_lookup($0) }) }.value
    }

    /// A public playlist signed out (a channel's).
    static func publicPlaylist(_ id: String) async throws -> PlaylistPage {
        try await Task.detached(priority: .userInitiated) { try decode(id.withCString { st_public_playlist($0) }) }.value
    }

    /// The next page of a public playlist.
    static func publicPlaylistMore(_ continuation: String) async throws -> Feed {
        try await Task.detached(priority: .userInitiated) { try decode(continuation.withCString { st_public_playlist_continue($0) }) }.value
    }

    /// Whether the account is subscribed to a channel; nil when YouTube didn't say.
    static func subscribed(_ token: String, channelId: String) async throws -> Bool? {
        try await Task.detached(priority: .userInitiated) {
            try decodeOptional(token.withCString { t in channelId.withCString { st_subscribed(t, $0) } })
        }.value
    }

    /// Subscribes the account to a channel, or unsubscribes it.
    static func subscribe(_ token: String, channelId: String, _ on: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            try checkEmpty(token.withCString { t in channelId.withCString { st_subscribe(t, $0, on ? 1 : 0) } })
        }.value
    }

    /// A reply whose `ok` may be null: nil then, or its error.
    private static func decodeOptional<T: Decodable>(_ raw: UnsafeMutablePointer<CChar>?) throws -> T? {
        guard let raw else { throw CoreError(message: "No reply from the core") }
        defer { st_free(raw) }
        let reply = try JSONDecoder().decode(Reply<T>.self, from: Data(String(cString: raw).utf8))
        if let error = reply.error { throw CoreError(message: error) }
        return reply.ok
    }

    // ---- downloads ----

    /// What a video can be downloaded as (asks YouTube; the download that follows reuses it).
    static func downloadInfo(_ id: String) async throws -> DownloadInfo {
        try await Task.detached(priority: .userInitiated) { try decode(id.withCString { st_download_info($0) }) }.value
    }

    /// Starts downloading a video's streams into `dir` on a core thread; returns at once
    /// with the job to poll. `height`: the wanted quality, the closest lower one is used.
    static func downloadStart(_ id: String, height: Int, audioOnly: Bool, dir: URL) throws -> UInt64 {
        try decode(id.withCString { i in dir.path.withCString { st_download_start(i, Int32(height), audioOnly ? 1 : 0, $0) } })
    }

    /// A job's progress (no network: what the core's thread has counted).
    static func downloadProgress(_ job: UInt64) throws -> DownloadProgress {
        try decode(st_download_progress(job))
    }

    /// Stops a running job (the core deletes its files) or forgets a finished one.
    static func downloadCancel(_ job: UInt64) {
        try? checkEmpty(st_download_cancel(job))
    }
}
