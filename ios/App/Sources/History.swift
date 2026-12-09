import Foundation

/// Reports what the signed-in account watches to its YouTube watch history, as the
/// desktop app does with its TV sign-in (`api/web/reporting.rs`): a playback ping when
/// a video starts, then watchtime pings at 10, 20 and 30 seconds and every 40 seconds
/// after, at once on pause, and a last one when the video is left. Off with "Save watch
/// history" in Settings, and signed out.
@MainActor
final class HistoryReporter {
    static let settingKey = "saveWatchHistory"

    private weak var account: Account?
    private var tracker: Tracker?
    private var videoId: String?
    private var started = Date()
    private var lastPing = Date()
    /// where the stretch since the last report began
    private var from: Double = 0
    private var pings = 0
    private var wasPlaying = false
    /// one ping after another, in order
    private var queue: Task<Void, Never>?

    init(account: Account?) { self.account = account }

    private var enabled: Bool {
        (UserDefaults.standard.object(forKey: Self.settingKey) as? Bool ?? true) && account?.signedIn == true
    }

    /// A video started playing at `position`.
    func begin(_ id: String, position: Double, length: Double) {
        guard videoId != id else { return }
        finish(at: nil)
        videoId = id
        if UserDefaults.standard.object(forKey: Self.settingKey) as? Bool ?? true { WatchedVideos.record(id) }
        guard enabled, let account else { return }
        started = Date()
        lastPing = Date()
        from = position
        pings = 0
        wasPlaying = true
        enqueue {
            do {
                let t = try await Core.trackStart(try await account.token(), id: id, position: position, length: length)
                if self.videoId == id { self.tracker = t }
            } catch {
                print("[st] history start failed: \(error.localizedDescription)")
            }
        }
    }

    /// The player's position, twice a second: reports when one is due or playback paused.
    func tick(_ position: Double, playing: Bool) {
        guard tracker != nil, position.isFinite else { return }
        let paused = wasPlaying && !playing
        wasPlaying = playing
        let every: TimeInterval = pings < 3 ? 10 : 40
        if paused || (playing && Date().timeIntervalSince(lastPing) >= every) {
            report(position, playing: playing, last: false)
        }
    }

    /// A seek: the next stretch starts at the new spot.
    func seeked(to position: Double) {
        from = position
    }

    /// The video is left (another one, or the player closed): the last report.
    func finish(at position: Double?) {
        if let position, tracker != nil, position.isFinite {
            report(position, playing: false, last: true)
        }
        tracker = nil
        videoId = nil
    }

    private func report(_ cmt: Double, playing: Bool, last: Bool) {
        guard let tracker, let account else { return }
        let r = TrackReport(cmt: cmt, st: from, playing: playing, rt: Date().timeIntervalSince(started), last: last)
        from = cmt
        lastPing = Date()
        pings += 1
        enqueue {
            do {
                try await Core.trackReport(try await account.token(), tracker: tracker, report: r)
            } catch {
                print("[st] history report failed: \(error.localizedDescription)")
            }
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await work()
        }
    }
}

/// The ids of the videos watched on this device, newest last, for "Hide watched videos"
/// (Android keeps its own history; the account's is only on YouTube). Kept while "Save
/// watch history" is on, signed in or not.
enum WatchedVideos {
    static let key = "watchedVideos"
    private static let limit = 2000

    static func ids(_ raw: String) -> Set<String> {
        Set(raw.split(separator: "\n").map(String.init))
    }

    static func record(_ id: String) {
        let d = UserDefaults.standard
        var list = (d.string(forKey: key) ?? "").split(separator: "\n").map(String.init).filter { $0 != id }
        list.append(id)
        d.set(list.suffix(limit).joined(separator: "\n"), forKey: key)
    }

    /// Settings > History & privacy > "Clear watch history": the watched videos and the
    /// resume positions kept on this device (the account's history stays on YouTube).
    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: PlayerPrefs.resumePositions)
    }
}
