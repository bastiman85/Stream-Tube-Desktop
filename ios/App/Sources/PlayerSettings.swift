import SwiftUI

/// The player settings' keys and Android's defaults (`AppSettings`: `qualityWifi`,
/// `qualityMobile`, `rememberQuality`, `defaultSpeed`, `rememberSpeedPerChannel`,
/// `autoplayNext`, `loop`, `resumePlayback`, `audioOnly`, `forceOriginalAudio`,
/// `backgroundPlay`, `autoPip`, `rotateToFullscreen`, `controlsTimeoutSec`,
/// `showTitleInPlayer`, `seekbarThumbnails`, `seekbarChapters`).
enum PlayerPrefs {
    static let qualityWifi = "qualityWifi"
    static let qualityMobile = "qualityMobile"
    static let rememberQuality = "rememberQuality"
    /// the height last picked in the player (0: Auto), for "Remember last quality"
    static let lastQuality = "lastQuality"
    static let defaultSpeed = "defaultSpeed"
    static let rememberSpeedPerChannel = "rememberSpeedPerChannel"
    /// `[channel id: speed]`
    static let channelSpeeds = "channelSpeeds"
    static let autoplayNext = "autoplayNext"
    static let loop = "loop"
    static let resumePlayback = "resumePlayback"
    /// `["<video id> <seconds>"]`, the latest last
    static let resumePositions = "resumePositions"
    static let audioOnly = "audioOnly"
    static let forceOriginalAudio = "forceOriginalAudio"
    static let backgroundPlay = "backgroundPlay"
    static let autoPip = "autoPip"
    static let rotateToFullscreen = "rotateToFullscreen"
    static let controlsTimeout = "controlsTimeoutSec"
    static let showTitleInPlayer = "showTitleInPlayer"
    static let seekbarThumbnails = "seekbarThumbnails"
    static let seekbarChapters = "seekbarChapters"

    static let defaultQualityMobile = 480
    static let defaultControlsTimeout = 3
    /// Android's `QUALITIES`, `SPEEDS` and the controls' timeouts
    static let qualities = [(0, "Auto"), (2160, "2160p (4K)"), (1440, "1440p"), (1080, "1080p"), (720, "720p"),
                            (480, "480p"), (360, "360p"), (240, "240p"), (144, "144p")]
    static let speeds: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    static let timeouts = [2, 3, 4, 5, 8]

    // ---- for code outside a view ----

    private static var d: UserDefaults { .standard }
    private static func flag(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: key) as? Bool ?? fallback }

    static var autoplayEnabled: Bool { flag(autoplayNext, true) }
    static var loopByDefault: Bool { flag(loop, false) }
    static var audioOnlyByDefault: Bool { flag(audioOnly, false) }
    static var forceOriginal: Bool { flag(forceOriginalAudio, true) }
    static var backgroundPlayEnabled: Bool { flag(backgroundPlay, true) }

    /// The height a video starts at (Android `defaultQuality`): the one last picked with
    /// "Remember last quality", else the setting for the network (0: Auto).
    static func startQuality(metered: Bool) -> Int {
        if flag(rememberQuality, false), d.integer(forKey: lastQuality) > 0 { return d.integer(forKey: lastQuality) }
        return metered ? d.object(forKey: qualityMobile) as? Int ?? defaultQualityMobile : d.integer(forKey: qualityWifi)
    }

    /// A height picked in the player, kept with "Remember last quality".
    static func picked(quality: Int) {
        if flag(rememberQuality, false) { d.set(quality, forKey: lastQuality) }
    }

    /// The speed a video starts at (Android `applySpeed`): the channel's own with
    /// "Remember speed per channel", else the default.
    static func startSpeed(channel: String) -> Float {
        if flag(rememberSpeedPerChannel, false), !channel.isEmpty,
           let s = (d.dictionary(forKey: channelSpeeds) as? [String: Double])?[channel] {
            return Float(s)
        }
        return Float(d.object(forKey: defaultSpeed) as? Double ?? 1)
    }

    /// A speed picked in the player, kept for the channel with "Remember speed per channel".
    static func picked(speed: Float, channel: String) {
        guard flag(rememberSpeedPerChannel, false), !channel.isEmpty else { return }
        var all = d.dictionary(forKey: channelSpeeds) as? [String: Double] ?? [:]
        all[channel] = Double(speed)
        d.set(all, forKey: channelSpeeds)
    }
}

/// Where each video was left, kept on this device for "Resume where you left off" (Android
/// keeps it in its history database, and only while "Save watch history" is on).
enum ResumePositions {
    private static let limit = 500

    private static var list: [String] { UserDefaults.standard.stringArray(forKey: PlayerPrefs.resumePositions) ?? [] }

    /// Where to start `id`: the spot it was left at, unless that is in the first 5 s or
    /// the last 15 s (Android's bounds).
    static func start(_ id: String, length: Double) -> Double? {
        guard UserDefaults.standard.object(forKey: PlayerPrefs.resumePlayback) as? Bool ?? true,
              let entry = list.last(where: { $0.hasPrefix(id + " ") }),
              let t = Double(entry.dropFirst(id.count + 1)) else { return nil }
        guard t > 5, length <= 0 || t < length - 15 else { return nil }
        return t
    }

    /// Keeps where `id` was left (nothing at the very start); `nil` forgets it (watched to the end).
    static func save(_ id: String, at t: Double?) {
        guard UserDefaults.standard.object(forKey: HistoryReporter.settingKey) as? Bool ?? true else { return }
        if let t, !(t.isFinite && t > 0) { return }
        var all = list.filter { !$0.hasPrefix(id + " ") }
        if let t { all.append("\(id) \(Int(t))") }
        UserDefaults.standard.set(Array(all.suffix(limit)), forKey: PlayerPrefs.resumePositions)
    }
}

/// Player settings (Android `playerItems`). Left out: "Preferred codec" (AVPlayer picks the
/// codec of an HLS variant itself), "End screen cards" (the app has no end screens) and "Mini
/// player style" (only the docked bar).
struct PlayerSettings: View {
    @AppStorage(PlayerPrefs.qualityWifi) private var qualityWifi = 0
    @AppStorage(PlayerPrefs.qualityMobile) private var qualityMobile = PlayerPrefs.defaultQualityMobile
    @AppStorage(PlayerPrefs.rememberQuality) private var rememberQuality = false
    @AppStorage(PlayerPrefs.defaultSpeed) private var defaultSpeed = 1.0
    @AppStorage(PlayerPrefs.rememberSpeedPerChannel) private var rememberSpeed = false
    @AppStorage(PlayerPrefs.autoplayNext) private var autoplay = true
    @AppStorage(PlayerPrefs.loop) private var loop = false
    @AppStorage(PlayerPrefs.resumePlayback) private var resume = true
    @AppStorage(PlayerPrefs.audioOnly) private var audioOnly = false
    @AppStorage(PlayerPrefs.forceOriginalAudio) private var forceOriginal = true
    @AppStorage(PlayerPrefs.backgroundPlay) private var backgroundPlay = true
    @AppStorage(PlayerPrefs.autoPip) private var autoPip = true
    @AppStorage(PlayerPrefs.rotateToFullscreen) private var rotate = true
    @AppStorage(PlayerPrefs.controlsTimeout) private var timeout = PlayerPrefs.defaultControlsTimeout
    @AppStorage(PlayerPrefs.showTitleInPlayer) private var showTitle = true
    @AppStorage(PlayerPrefs.seekbarThumbnails) private var thumbnails = true
    @AppStorage(PlayerPrefs.seekbarChapters) private var seekbarChapters = true

    var body: some View {
        PrefGroup(title: "Quality")
        PrefChoice(title: "Default quality on Wi-Fi", options: PlayerPrefs.qualities, value: $qualityWifi,
                   description: "Maximum resolution to start videos at.")
        PrefChoice(title: "Default quality on mobile data", options: PlayerPrefs.qualities, value: $qualityMobile)
        PrefToggle(title: "Remember last quality", on: "The quality you pick becomes the default", off: "Each video starts at the default quality", value: $rememberQuality)
        PrefGroup(title: "Playback")
        PrefChoice(title: "Default speed", options: PlayerPrefs.speeds.map { ($0, PlayerSettingsSheet.speed(Float($0))) }, value: speedBinding)
        PrefToggle(title: "Remember speed per channel", on: "Each channel keeps the speed you last used", off: "Every video starts at the default speed", value: $rememberSpeed)
        PrefToggle(title: "Autoplay next video", on: "The next video in the queue or Up next plays", off: "Playback stops at the end", value: $autoplay)
        PrefToggle(title: "Loop videos by default", on: "Videos repeat", off: "Videos play once", value: $loop)
        PrefToggle(title: "Resume where you left off", on: "Videos continue from where you stopped", off: "Videos start from the beginning", value: $resume)
        PrefToggle(title: "Audio only by default", on: "Videos start as audio, saving data", off: "Videos start with picture", value: $audioOnly)
        PrefToggle(title: "Force original audio", on: "Plays the original language instead of auto-dubbed tracks", off: "Uses YouTube's default audio track", value: $forceOriginal)
        PrefGroup(title: "Background & picture-in-picture")
        PrefToggle(title: "Background play", on: "Keeps playing with the screen off or in other apps", off: "Pauses when you leave the app", value: $backgroundPlay)
        PrefToggle(title: "Picture-in-picture", on: "Leaving the app during playback opens a small window", off: "Leaving the app doesn't open a window", value: $autoPip)
        PrefGroup(title: "Player layout")
        PrefToggle(title: "Rotate to fullscreen", on: "Turning the phone sideways opens fullscreen", off: "Fullscreen opens only from its button", value: $rotate)
        PrefChoice(title: "Hide controls after", options: PlayerPrefs.timeouts.map { ($0, "\($0) seconds") }, value: $timeout)
        PrefToggle(title: "Show video title in player", on: "The title shows in the top corner of the player", off: "The player shows no title", value: $showTitle)
        PrefToggle(title: "Seek bar preview thumbnails", on: "Dragging the seek bar shows a preview frame", off: "Dragging shows only the time", value: $thumbnails)
        PrefToggle(title: "Chapters on the seek bar", on: "The seek bar is split at chapters", off: "The seek bar is one line", value: $seekbarChapters)
    }

    /// Android's `floatChoice`: a speed off the list shows as the nearest one.
    private var speedBinding: Binding<Double> {
        Binding(get: { PlayerPrefs.speeds.min { abs($0 - defaultSpeed) < abs($1 - defaultSpeed) } ?? 1 },
                set: { defaultSpeed = $0 })
    }
}
