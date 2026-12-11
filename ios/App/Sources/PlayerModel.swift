import AVKit
import CoreMotion
import Combine
import SwiftUI

/// The one player of the app, shared by the watch page and the mini player
/// (the Android app's `PlayerSheet`: one sheet that is either full or mini).
@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var video: Video?
    @Published private(set) var watch: Watch?
    /// the chapters panel over the watch page (opened from its row or the player's chapter title)
    @Published var chaptersOpen = false
    @Published private(set) var error: String?
    @Published var expanded = false
    @Published private(set) var isPlaying = false
    /// Picture in Picture is showing the video (the inline views then give it up)
    @Published var pipActive = false
    /// the one Picture in Picture controller, on the newest picture on screen
    lazy var pip = PiPHub(model: self)
    /// In the background without PiP: the player is taken off every view, or iOS
    /// pauses it along with the hidden picture; the sound goes on
    @Published private(set) var detached = false

    // ---- what the custom controls show (Android `PlayerState` / `progress`) ----
    /// The time playing and the caption on screen, published apart (`PlayerClock`): the
    /// views that show them observe the clock, so the rest of the app doesn't redraw with them
    let clock = PlayerClock()
    /// seconds
    var position: Double { clock.position }
    var duration: Double { clock.duration }
    var buffered: Double { clock.buffered }
    /// 0...1
    var progress: Double { clock.progress }
    /// waiting for data, or a video is loading
    @Published private(set) var buffering = false
    @Published private(set) var ended = false
    /// the player fills the screen, turned sideways
    @Published var fullscreen = false
    /// fullscreen doesn't turn sideways (the iPhone Duo upright and half open: RootView)
    var stayUpright = false
    @Published private(set) var speed: Float = 1
    @Published var loop = false
    /// "Zoom to fill": crop the picture to the screen instead of letterboxing it
    @Published var zoom = false
    /// Settings > Player > "Autoplay next video", also switched on the player
    @Published var autoplay = PlayerPrefs.autoplayEnabled {
        didSet { if autoplay != PlayerPrefs.autoplayEnabled { UserDefaults.standard.set(autoplay, forKey: PlayerPrefs.autoplayNext) } }
    }
    /// playing the audio rendition alone, the thumbnail where the picture was (Settings >
    /// Player > "Audio only by default", and the settings sheet)
    @Published private(set) var audioOnly = false
    /// the heights the stream comes in, highest first; 0 picks automatically
    @Published private(set) var qualities: [Int] = []
    @Published private(set) var quality = 0
    /// the video's caption tracks (from the player response: the HLS manifest has only
    /// the uploaded ones) and the one on, drawn by `CaptionOverlay`
    @Published private(set) var captions: [CaptionTrack] = []
    /// thumbnails for the scrub preview
    @Published private(set) var storyboard: Storyboard?
    @Published private(set) var caption: CaptionTrack?
    /// the caption lines on screen now
    var captionText: String? { clock.captionText }
    /// the HLS audio renditions (dubs), the original first, and the one playing
    @Published private(set) var audioTracks: [AudioChoice] = []
    @Published private(set) var audioTrack: AudioChoice?
    /// when the sleep timer pauses: a time, or at the end of the video
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAtEnd = false
    /// videos opened before this one, for Previous
    private var back: [Video] = []
    /// the videos queued after this one (the video menu's "Play next in queue" and "Add to
    /// queue"), played before Autoplay's related video
    @Published private(set) var queue = PlayerQueue()
    /// "Play as audio": the video opening now starts in audio only
    private var audioRequested = false

    // ---- SponsorBlock (Android `PlayerManager` checkSegments) ----
    /// the video's segments that aren't turned off or too short
    @Published private(set) var segments: [Segment] = []
    /// a segment whose action is "Show a skip button", while it plays
    @Published private(set) var skipPrompt: Segment?
    /// the last automatic skip, for the "Skipped sponsor · Undo" message
    @Published var lastSkip: (segment: Segment, from: Double)?
    private var skipped = Set<String>()

    let player = AVPlayer()
    private var timeObserver: Any?
    /// a finer clock for the captions (the controls' one ticks every 0.25 s)
    private var captionObserver: Any?
    private var cues = CueTimeline()
    private var captionTask: Task<Void, Never>?
    /// captions were turned on: the next video starts with them too, as on YouTube (with
    /// Settings > Captions > "Captions on by default" every video does)
    private var captionsWanted = false
    private var audibleGroup: AVMediaSelectionGroup?
    /// the video's HLS manifest (nil for a downloaded file), to switch audio only
    private var hls: String?
    private var loading: Task<Void, Never>?
    private var switching: Task<Void, Never>?
    /// where the item just put in the player is to start, once it is ready
    private var pendingStart: (item: AVPlayerItem, seconds: Double, play: Bool)?
    private var sleepTask: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()
    private var nowPlaying: NowPlaying?
    /// the account's watch history (set once the account is known)
    private var history: HistoryReporter?

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                let total = item.duration.seconds
                self.clock.tick(
                    position: time.seconds.isFinite ? time.seconds : 0,
                    duration: total.isFinite ? total : 0,
                    buffered: item.loadedTimeRanges.map(\.timeRangeValue)
                        .first { $0.containsTime(time) || $0.start.seconds > time.seconds - 1 }
                        .map { $0.end.seconds } ?? 0
                )
                self.history?.tick(time.seconds, playing: self.player.timeControlStatus == .playing)
                self.checkSegments(time.seconds)
            }
        }
        // also called when the time jumps (seeks) and when playback starts or stops
        captionObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.updateCaption(time.seconds) }
        }
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.didEnd()
            }
            .store(in: &bag)
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = status != .paused
                self.buffering = status == .waitingToPlayAtSpecifiedRate
                if status == .playing { self.ended = false }
                self.nowPlaying?.update()
                let position = self.player.currentTime().seconds
                if status == .playing, let v = self.video {
                    let length = self.player.currentItem?.duration.seconds ?? 0
                    self.history?.begin(v.id, position: position, length: length.isFinite ? length : 0)
                }
                self.history?.tick(position, playing: status == .playing)
            }
            .store(in: &bag)
        // the duration is known once the item is ready, and the audio track AVPlayer picked
        // itself (without "Force original audio")
        player.publisher(for: \.currentItem?.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.nowPlaying?.update()
                self.startPending()
                if let item = self.player.currentItem, let group = self.audibleGroup {
                    let playing = item.currentMediaSelection.selectedMediaOption(in: group)
                    if let choice = self.audioTracks.first(where: { $0.option == playing }), choice != self.audioTrack { self.audioTrack = choice }
                }
            }
            .store(in: &bag)
        // the autoplay switch follows Settings > Player
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.autoplay != PlayerPrefs.autoplayEnabled else { return }
                self.autoplay = PlayerPrefs.autoplayEnabled
            }
            .store(in: &bag)
        // starts the downloads' network monitor now, so the first video knows whether the
        // network is metered (the default quality on Wi-Fi or on mobile data)
        _ = DownloadStore.shared
        nowPlaying = NowPlaying(model: self)
        #if DEBUG
        // silent test runs: `simctl spawn <device> defaults write <bundle id> STMuted -bool true`
        player.isMuted = UserDefaults.standard.bool(forKey: "STMuted")
        #endif
    }

    /// Reports to this account's watch history from now on.
    func attach(_ account: Account) {
        if history == nil { history = HistoryReporter(account: account) }
    }

    /// Opens a video on the full watch page and starts it. Another video than the one
    /// playing starts over without the queue (Android `play` without a queue).
    func open(_ v: Video) {
        if v.id != video?.id { queue.clear() }
        open(v, remember: true)
    }

    /// "Play as audio" (Android: `playVideo`, then `setAudioOnly(true)`): opens the video
    /// with the player in audio only, the thumbnail where the picture was.
    func open(_ v: Video, audioOnly: Bool) {
        guard audioOnly else { return open(v) }
        if v.id == video?.id {
            // playing already: switch it, or have it start so while it still loads
            audioRequested = true
            if player.currentItem != nil { setAudioOnly(true) }
            withAnimation(.spring(duration: 0.3)) { expanded = true }
            return
        }
        queue.clear()
        open(v, remember: true, audio: true)
    }

    /// Plays a downloaded file (Downloads): no playback lookup, so it plays offline. The
    /// watch page's details, related videos and comments still load when there is a
    /// network, and stay empty when there is none.
    func open(_ v: Video, localFile: URL) {
        queue.clear()
        open(v, remember: true, localFile: localFile)
    }

    // ---- the queue (Android `addToQueue`) ----

    /// "Play next in queue": plays right after the video playing (or now, when none is).
    func playNext(_ v: Video) {
        guard video != nil else { return open(v) }
        queue.playNext(v)
    }

    /// "Add to queue": plays after the videos queued already (or now, when none is).
    func addToQueue(_ v: Video) {
        guard video != nil else { return open(v) }
        queue.add(v)
    }

    /// The video menu's player items (`.environment(\.videoMenuActions, model.menuActions)`):
    /// the queue's while something plays, as on Android, and "Play as audio" always.
    /// Made once: a new value on every redraw (four a second while a video plays) made
    /// every card and open menu redraw too, so menus flickered and lost their taps.
    var menuActions: VideoMenuActions { video != nil ? menuWhilePlaying : menuIdle }
    private lazy var menuIdle: VideoMenuActions = {
        var a = VideoMenuActions()
        a.id = "idle"
        a.playAsAudio = { [weak self] v in self?.open(v, audioOnly: true) }
        return a
    }()
    private lazy var menuWhilePlaying: VideoMenuActions = {
        var a = menuIdle
        a.id = "playing"
        a.playNext = { [weak self] v in
            self?.playNext(v)
            Toast.show("Playing next")
        }
        a.addToQueue = { [weak self] v in
            self?.addToQueue(v)
            Toast.show("Added to queue")
        }
        return a
    }()

    private func open(_ v: Video, remember: Bool, localFile: URL? = nil, audio: Bool = false) {
        withAnimation(.spring(duration: 0.3)) { expanded = true }
        // the same video again: keep playing it, unless its file is asked for
        guard v.id != video?.id || localFile != nil else { return }
        audioRequested = audio
        savePosition()
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
        // Android: the loop switch carries on from video to video; a new session starts
        // with "Loop videos by default"
        if video == nil { loop = PlayerPrefs.loopByDefault }
        if remember, let current = video, current.id != v.id { back.append(current) }
        video = v
        watch = nil
        chaptersOpen = false
        error = nil
        clock.tick(position: 0, duration: 0, buffered: 0)
        ended = false
        buffering = true
        qualities = []
        quality = 0
        captions = []
        storyboard = nil
        caption = nil
        clock.captionText = nil
        cues = CueTimeline()
        captionTask?.cancel()
        audioTracks = []
        audioTrack = nil
        audibleGroup = nil
        hls = nil
        audioOnly = false
        switching?.cancel()
        segments = []
        skipPrompt = nil
        lastSkip = nil
        skipped = []
        player.replaceCurrentItem(with: nil)
        loading?.cancel()
        Task { await loadSegments(v.id) }
        // Android `applySpeed`: the default speed, or the channel's own
        applySpeed(PlayerPrefs.startSpeed(channel: v.channel_id))
        loading = Task {
            async let details = Core.watch(v.id)
            if let localFile {
                let item = AVPlayerItem(url: localFile)
                start(item, from: ResumePositions.start(v.id, length: Double(v.seconds ?? 0)))
            } else {
                do {
                    let p = try await Core.playback(v.id)
                    guard !Task.isCancelled, video?.id == v.id else { return }
                    hls = p.hls_url
                    audioOnly = (audioRequested || PlayerPrefs.audioOnlyByDefault) && !p.is_live
                    // the audio track is chosen before playing, so a dub never starts
                    guard let item = await makeItem(p.hls_url), !Task.isCancelled, video?.id == v.id else { return }
                    captions = p.captions
                    storyboard = p.storyboard
                    // Settings > Player: the default quality for the network, or the last one picked
                    applyQuality(PlayerPrefs.startQuality(metered: !DownloadStore.shared.unmetered), to: item)
                    start(item, from: p.is_live ? nil : ResumePositions.start(v.id, length: Double(p.seconds)))
                    if captionsWanted || CaptionPrefs.onByDefault, let c = CaptionTrack.preferred(in: captions) { setCaption(c) }
                    Task { await loadOptions(item) }
                } catch {
                    if video?.id == v.id {
                        self.error = error.localizedDescription
                        buffering = false
                    }
                }
            }
            if let w = try? await details, !Task.isCancelled, video?.id == v.id {
                watch = w
                nowPlaying?.update()
                // opened from a link, the channel is known only now: its own speed
                if v.channel_id.isEmpty, !w.channel_id.isEmpty { applySpeed(PlayerPrefs.startSpeed(channel: w.channel_id)) }
            }
        }
    }

    /// Opens a video from a YouTube link (`youtu.be/…`, `watch?v=…`, `shorts/…`).
    func open(link: String) -> Bool {
        guard let id = Self.videoId(in: link) else { return false }
        open(Video(id: id, title: "", channel: "", channel_id: "", avatar: "", length: "", views: "", published: "", thumbnail: "", is_live: false))
        return true
    }

    static func videoId(in s: String) -> String? {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)), let host = url.host?.lowercased() else { return nil }
        if host.hasSuffix("youtu.be") { return url.pathComponents.dropFirst().first }
        guard host.hasSuffix("youtube.com") else { return nil }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value { return v }
        let parts = url.pathComponents
        if let i = parts.firstIndex(where: { $0 == "shorts" || $0 == "live" }), i + 1 < parts.count { return parts[i + 1] }
        return nil
    }

    func togglePlay() {
        if ended {
            seek(to: 0)
            player.play()
        } else {
            isPlaying ? player.pause() : player.play()
        }
    }

    // ---- the custom controls' actions ----

    /// Next: the queue's next video, else the first related video (Android's up next).
    var hasNext: Bool { !queue.isEmpty || watch?.related.first != nil }
    var hasPrevious: Bool { !back.isEmpty || position > 3 }

    func next() {
        if let v = queue.pop() {
            // the video playing was queued again: from the start
            guard v.id != video?.id else { seek(to: 0); player.play(); return }
            return open(v, remember: true)
        }
        guard let v = watch?.related.first else { return }
        open(v)
    }

    /// Previous: back to the start, or the video before when already near it.
    func previous() {
        if position > 3 || back.isEmpty {
            seek(to: 0)
        } else if let v = back.popLast() {
            open(v, remember: false)
        }
    }

    /// Tries the video again after an error.
    func retry() {
        guard let v = video else { return }
        video = nil
        open(v, remember: false, audio: audioRequested)
    }

    private func didEnd() {
        nowPlaying?.update()
        // watched to the end: the next time starts from the beginning
        if let v = video { ResumePositions.save(v.id, at: nil) }
        if loop {
            seek(to: 0)
            player.play()
            return
        }
        ended = true
        if sleepAtEnd {
            setSleepTimer(minutes: 0)
            return
        }
        // the queue goes straight on (Android); then Autoplay's related video
        if !queue.isEmpty || autoplay, hasNext { next() }
    }

    // ---- SponsorBlock ----

    private func loadSegments(_ id: String) async {
        guard SBPrefs.isEnabled, let all = try? await SponsorBlock.segments(id), video?.id == id else { return }
        let min = UserDefaults.standard.double(forKey: SBPrefs.minDuration)
        segments = all.filter { $0.category.action != .off && ($0.isHighlight || $0.end - $0.start >= min) }
    }

    /// Skips, offers or leaves the segment playing now, as its category says.
    private func checkSegments(_ pos: Double) {
        guard SBPrefs.isEnabled, !segments.isEmpty else { return }
        var prompt: Segment?
        for seg in segments {
            let action = seg.category.action
            if seg.isHighlight {
                // "Skip to highlight" in the first 15 s, when it is later on
                if action != .off, pos < 15, !skipped.contains(seg.id), seg.start > pos + 5 { prompt = seg }
                continue
            }
            guard pos >= seg.start, pos < seg.end - 0.3, !skipped.contains(seg.id) else { continue }
            switch action {
            case .skip:
                skipped.insert(seg.id)
                seek(to: duration > 0 && seg.end >= duration - 0.5 ? duration : seg.end)
                if UserDefaults.standard.object(forKey: SBPrefs.showToast) as? Bool ?? true {
                    lastSkip = (seg, pos)
                }
                SponsorBlock.reportSkip(seg.id)
                return
            case .ask:
                prompt = seg
            case .show, .off:
                break
            }
        }
        if prompt != skipPrompt { skipPrompt = prompt }
    }

    /// The skip button: past the segment, or to the highlight.
    func skipPrompted() {
        guard let seg = skipPrompt else { return }
        skipped.insert(seg.id)
        if seg.isHighlight {
            seek(to: seg.start)
        } else {
            lastSkip = (seg, position)
            seek(to: seg.end)
        }
        skipPrompt = nil
    }

    func undoSkip() {
        guard let s = lastSkip else { return }
        lastSkip = nil
        seek(to: s.from)
    }

    /// The speed picked in the player, kept for the channel with Settings > Player >
    /// "Remember speed per channel".
    func setSpeed(_ s: Float) {
        applySpeed(s)
        PlayerPrefs.picked(speed: s, channel: channelId)
    }

    /// Playback speed; `defaultRate` keeps it after a pause.
    private func applySpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if player.rate > 0 { player.rate = s }
    }

    /// the channel playing, for its speed
    private var channelId: String {
        if let id = watch?.channel_id, !id.isEmpty { return id }
        return video?.channel_id ?? ""
    }

    /// Hold for speed (Android's long press, Settings > Gestures): `rate` while the finger
    /// stays down, nil when it lifts.
    func holdSpeed(_ rate: Float?) {
        guard isPlaying || rate == nil else { return }
        player.rate = rate ?? speed
    }

    /// Puts an item in the player and plays it, from `seconds` when given (where the video
    /// was left, or where audio only was switched). The seek waits for the item to be
    /// ready (`startPending`, from the status observer): one before that is not allowed.
    private func start(_ item: AVPlayerItem, from seconds: Double?, play: Bool = true) {
        player.replaceCurrentItem(with: item)
        pendingStart = seconds.map { (item, $0, play) }
        if seconds == nil {
            if play { player.play() }
        } else {
            startPending()
        }
    }

    /// The start position waiting for its item to be ready, sought to once it is.
    private func startPending() {
        guard let p = pendingStart, p.item === player.currentItem else { return }
        switch p.item.status {
        case .readyToPlay:
            pendingStart = nil
            log("start at \(Int(p.seconds)) s")
            player.seek(to: CMTime(seconds: p.seconds, preferredTimescale: 600)) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === p.item else { return }
                    self.history?.seeked(to: p.seconds)
                    self.nowPlaying?.update()
                    if p.play { self.player.play() }
                }
            }
        case .failed:
            log("item failed: \(String(describing: p.item.error)) \(p.item.errorLog()?.events.last.map { "\($0.errorStatusCode) \($0.errorComment ?? "") \($0.uri ?? "")" } ?? "")")
            pendingStart = nil
        default:
            break
        }
    }

    /// The player item for the manifest: the whole stream, or with audio only its audio
    /// rendition alone (then no picture is fetched at all); the original audio track is
    /// selected before it plays (`loadAudio`).
    private func makeItem(_ hls: String) async -> AVPlayerItem? {
        audibleGroup = nil
        audioTracks = []
        audioTrack = nil
        qualities = []
        if audioOnly {
            if let url = await Self.audioRendition(hls) {
                log("audio only: \(url.absoluteString.prefix(120))")
                return AVPlayerItem(url: url)
            }
            // no separate audio in the manifest: with picture after all
            audioOnly = false
        }
        guard let url = URL(string: hls) else { return nil }
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        await loadAudio(asset, item: item, hls: hls)
        return item
    }

    /// Whether this video can switch to audio only and back (not live, not a download).
    var canAudioOnly: Bool { hls != nil && !(video?.is_live ?? true) }

    /// Audio only on or off (the settings sheet), going on from the same spot.
    func setAudioOnly(_ on: Bool) {
        guard on != audioOnly, canAudioOnly, let v = video, let hls else { return }
        let at = player.currentTime().seconds
        let playing = player.rate > 0 || player.timeControlStatus != .paused
        audioOnly = on
        buffering = true
        switching?.cancel()
        switching = Task {
            guard let item = await makeItem(hls), !Task.isCancelled, video?.id == v.id else { return }
            if !audioOnly { applyQuality(quality, to: item) }
            start(item, from: at.isFinite && at > 0 ? at : nil, play: playing)
            Task { await loadOptions(item) }
        }
    }

    /// The audio rendition to play alone: from the audio group of the best variant, the
    /// original track (YouTube names it "… - original"; its content id ends in ".4") with
    /// "Force original audio", else the device language's, the default or the first.
    private static func audioRendition(_ hls: String) async -> URL? {
        guard let master = URL(string: hls), let (data, _) = try? await URLSession.shared.data(from: master),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var best: (bandwidth: Int, group: String)?
        var renditions: [[String: String]] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let a = attributes(line.dropFirst("#EXT-X-STREAM-INF:".count))
                if let group = a["AUDIO"], let bw = Int(a["BANDWIDTH"] ?? ""), bw > best?.bandwidth ?? -1 { best = (bw, group) }
            } else if line.hasPrefix("#EXT-X-MEDIA:") {
                let a = attributes(line.dropFirst("#EXT-X-MEDIA:".count))
                if a["TYPE"] == "AUDIO", a["URI"] != nil { renditions.append(a) }
            }
        }
        let group = renditions.filter { $0["GROUP-ID"] == best?.group }
        let pool = group.isEmpty ? renditions : group
        let original = pool.first { ($0["NAME"] ?? "").lowercased().hasSuffix("original") || ($0["YT-EXT-AUDIO-CONTENT-ID"] ?? "").hasSuffix(".4") }
        let device = Locale.preferredLanguages.first.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 } ?? ""
        let local = pool.first { !device.isEmpty && ($0["LANGUAGE"] ?? "").lowercased().hasPrefix(device.lowercased()) }
        let fallback = pool.first { $0["DEFAULT"] == "YES" } ?? pool.first
        let pick = PlayerPrefs.forceOriginal ? original ?? fallback : local ?? fallback ?? original
        guard let uri = pick?["URI"] else { return nil }
        return URL(string: uri, relativeTo: master)?.absoluteURL
    }

    /// An HLS attribute list: `KEY=value,KEY="quoted, value"`.
    private static func attributes(_ s: Substring) -> [String: String] {
        var out: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        for c in s {
            if inKey {
                if c == "=" { inKey = false } else if c != "," { key.append(c) }
            } else if c == "\"" {
                quoted.toggle()
            } else if c == "," && !quoted {
                out[key] = value
                key = ""; value = ""; inKey = true
            } else {
                value.append(c)
            }
        }
        if !key.isEmpty { out[key] = value }
        return out
    }

    /// The stream's heights, once the item can say.
    private func loadOptions(_ item: AVPlayerItem) async {
        guard let asset = item.asset as? AVURLAsset else { return }
        if let variants = try? await asset.load(.variants) {
            let heights = Set(variants.compactMap { $0.videoAttributes.map { Int($0.presentationSize.height) } }.filter { $0 > 0 })
            if item === player.currentItem { qualities = heights.sorted(by: >) }
        }
    }

    /// The audio tracks, with the original selected (`AudioChoice.selectOriginal`). The
    /// manifest's own subtitles are turned off: `CaptionOverlay` draws the captions.
    /// Without Settings > Player > "Force original audio" AVPlayer picks the track itself
    /// (YouTube's default: the dub in the device's language, where there is one).
    private func loadAudio(_ asset: AVURLAsset, item: AVPlayerItem, hls: String) async {
        guard let (group, choices) = await AudioChoice.selectOriginal(asset, item: item, hls: hls) else { return }
        audibleGroup = group
        audioTracks = choices
        if !PlayerPrefs.forceOriginal {
            item.selectMediaOptionAutomatically(in: group)
            let playing = item.currentMediaSelection.selectedMediaOption(in: group)
            audioTrack = choices.first { $0.option == playing }
        } else if let original = choices.first(where: \.original) {
            audioTrack = original
        } else {
            let playing = item.currentMediaSelection.selectedMediaOption(in: group)
            audioTrack = choices.first { $0.option == playing }
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        log("audio: \(choices.count) tracks, selected \(selected?.displayName ?? "none") [\(selected?.extendedLanguageTag ?? "")] = \(audioTrack?.label ?? "default")")
    }

    /// Plays another audio track (a dub, or the original again).
    func setAudio(_ choice: AudioChoice) {
        guard let item = player.currentItem, let group = audibleGroup else { return }
        item.select(choice.option, in: group)
        audioTrack = choice
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        log("audio: selected \(selected?.displayName ?? "none") [\(selected?.extendedLanguageTag ?? "")]")
    }

    /// The height playing now, for "Auto (720p)".
    var playingHeight: Int { Int(player.currentItem?.presentationSize.height ?? 0) }

    /// The quality picked in the player, kept with Settings > Player > "Remember last quality".
    func setQuality(_ height: Int) {
        guard let item = player.currentItem else { return }
        applyQuality(height, to: item)
        PlayerPrefs.picked(quality: height)
    }

    /// Caps the stream at a height (0: automatic), as the HLS player allows.
    private func applyQuality(_ height: Int, to item: AVPlayerItem) {
        quality = height
        if height == 0 {
            item.preferredMaximumResolution = .zero
            item.preferredPeakBitRate = 0
        } else {
            item.preferredMaximumResolution = CGSize(width: 10_000, height: CGFloat(height))
            item.preferredPeakBitRate = 0
        }
    }

    /// Turns captions on in a track (its cues are fetched through the core), or off.
    func setCaption(_ track: CaptionTrack?) {
        captionTask?.cancel()
        caption = track
        captionsWanted = track != nil
        cues = CueTimeline()
        clock.captionText = nil
        guard let track else { return }
        captionTask = Task {
            do {
                let list = try await Core.captions(track.url)
                guard !Task.isCancelled, caption == track else { return }
                cues = CueTimeline(list)
                updateCaption(player.currentTime().seconds)
                log("captions: \(track.name), \(list.count) cues")
            } catch {
                guard !Task.isCancelled, caption == track else { return }
                log("captions: \(track.name) failed: \(error.localizedDescription)")
                caption = nil
            }
        }
    }

    /// The caption lines for the time playing (on every tick and after a seek).
    private func updateCaption(_ t: Double) {
        let text = caption == nil ? nil : cues.text(at: t)
        if text != clock.captionText { clock.captionText = text }
    }

    /// Pauses after `minutes`; -1 at the end of the video, 0 turns it off.
    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepAt = nil
        sleepAtEnd = minutes == -1
        guard minutes > 0 else { return }
        let at = Date().addingTimeInterval(Double(minutes) * 60)
        sleepAt = at
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(Double(minutes) * 60))
            guard !Task.isCancelled else { return }
            player.pause()
            sleepAt = nil
        }
    }

    /// Turns the player sideways to fill the screen, or back upright.
    func setFullscreen(_ on: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) { fullscreen = on }
        guard !stayUpright else { return }
        // TODO: Modernization - this walks the app's scenes for the first one, which can be
        // another window's on iPad; pass the watch page's own window scene in instead, and
        // consider `prefersInterfaceOrientationLocked` (iOS 26+) for the sideways lock.
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        guard on else {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            return
        }
        // the way the phone is held, from gravity: with the rotation lock on the device
        // orientation stays portrait, and a fixed side (`.landscapeRight`, or `.landscape`,
        // which picks the same one) is upside down held the other way
        Task { @MainActor in
            let side = await Self.heldLandscape()
            log("fullscreen by button: gravity x \(side.x), scene \(scene.effectiveGeometry.interfaceOrientation.rawValue) -> \(side.mask.rawValue)")
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: side.mask)) { [weak self] error in
                Task { @MainActor in self?.log("geometry request failed: \(error.localizedDescription)") }
            }
        }
    }

    private static let motion = CMMotionManager()

    /// Which landscape the phone is held in, from one gravity reading: the right edge up
    /// (gravity toward -x) is landscapeRight, the left edge up landscapeLeft; lying flat
    /// or upright, either.
    private static func heldLandscape() async -> (x: Double, mask: UIInterfaceOrientationMask) {
        guard motion.isDeviceMotionAvailable else { return (0, .landscape) }
        let x: Double = await withCheckedContinuation { done in
            var finished = false
            motion.deviceMotionUpdateInterval = 1 / 30
            motion.startDeviceMotionUpdates(to: .main) { data, _ in
                guard !finished, let g = data?.gravity else { return }
                finished = true
                motion.stopDeviceMotionUpdates()
                done.resume(returning: g.x)
            }
        }
        if x < -0.5 { return (x, .landscapeRight) }
        if x > 0.5 { return (x, .landscapeLeft) }
        return (x, .landscape)
    }

    func skip(_ seconds: Double) {
        seek(to: player.currentTime().seconds + seconds)
    }

    func seek(to seconds: Double) {
        history?.seeked(to: max(0, seconds))
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.nowPlaying?.update()
                self.updateCaption(self.player.currentTime().seconds)
            }
        }
    }

    /// Whether a video played as the app began to leave (`.inactive`), so it can
    /// go on after iOS paused it with the picture.
    private var playingWhenLeaving = false

    /// The scene phase changed: as the app leaves, iOS starts the automatic PiP
    /// (during `.inactive`); once in the background without PiP, the player is taken
    /// off the views (or iOS pauses it with the hidden picture) and keeps playing.
    func scenePhase(_ phase: ScenePhase) {
        log("scene \(phase) playing=\(isPlaying) pip=\(pipActive)")
        switch phase {
        case .inactive:
            if !detached { playingWhenLeaving = isPlaying }
        case .background:
            savePosition()
            guard !pipActive else { return }
            detached = true
            // Settings > Player > "Background play" off: pauses when the app is left (Picture
            // in Picture still plays, as on Android)
            if !PlayerPrefs.backgroundPlayEnabled {
                player.pause()
            } else if playingWhenLeaving {
                player.play()
            }
        case .active:
            detached = false
        @unknown default:
            break
        }
    }

    func log(_ s: String) {
        #if DEBUG
        print("[st] \(s)")
        #endif
    }

    /// Keeps where the video is, for "Resume where you left off".
    private func savePosition() {
        guard let v = video, !v.is_live, player.currentItem != nil else { return }
        ResumePositions.save(v.id, at: player.currentTime().seconds)
    }

    func collapse() {
        withAnimation(.spring(duration: 0.3)) { expanded = false }
    }

    func close() {
        savePosition()
        loading?.cancel()
        switching?.cancel()
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
        back = []
        queue.clear()
        if fullscreen { setFullscreen(false) }
        player.pause()
        player.replaceCurrentItem(with: nil)
        nowPlaying?.clear()
        withAnimation(.spring(duration: 0.3)) {
            expanded = false
            video = nil
            watch = nil
        }
    }
}

/// The one Picture in Picture controller. It sits on the newest picture on screen (the
/// fullscreen layer over the watch page, the mini player once the page is minimized) and
/// is never given up while PiP shows: a picture rebuilt under PiP (minimizing, the app
/// going to the background, the iPhone Duo's side bar) used to take its own controller
/// with it, which left `pipActive` stuck and no later PiP could start.
/// Also keeps `pipActive` in step and brings the watch page back with "return to app".
@MainActor
final class PiPHub: NSObject, AVPictureInPictureControllerDelegate {
    unowned let model: PlayerModel
    private var controller: AVPictureInPictureController?
    /// the layer the controller is on, kept while PiP shows even if its view is gone
    private var held: AVPlayerLayer?
    /// the pictures on screen, oldest first
    private var layers: [Weak] = []
    private struct Weak { weak var layer: AVPlayerLayer? }

    /// Settings > Player > "Picture-in-picture", off for audio only (no picture)
    var auto = true {
        didSet { if controller?.canStartPictureInPictureAutomaticallyFromInline != auto { controller?.canStartPictureInPictureAutomaticallyFromInline = auto } }
    }

    init(model: PlayerModel) { self.model = model }

    func add(_ layer: AVPlayerLayer) {
        layers.append(Weak(layer: layer))
        rebind()
    }

    func remove(_ layer: AVPlayerLayer) {
        layers.removeAll { $0.layer == nil || $0.layer === layer }
        rebind()
    }

    /// Points the controller at the newest picture. While PiP shows it stays where it is,
    /// except just before PiP returns to the app (`toSource`), so the window goes back
    /// into a picture on screen, not into one that was taken away meanwhile.
    private func rebind(toSource: Bool = false) {
        guard toSource || !model.pipActive, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        layers.removeAll { $0.layer == nil }
        guard let top = layers.last?.layer else { return }
        if let c = controller {
            guard c.contentSource?.playerLayer !== top else { return }
            c.contentSource = .init(playerLayer: top)
        } else {
            let c = AVPictureInPictureController(contentSource: .init(playerLayer: top))
            c.canStartPictureInPictureAutomaticallyFromInline = auto
            c.delegate = self
            controller = c
        }
        held = top
        model.log("pip on picture \(layers.count) of \(layers.count)")
    }

    private func set(_ active: Bool) {
        model.log("pip active=\(active)")
        model.pipActive = active
        if !active { rebind() }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated { set(true) }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated { model.log("pip failed: \(error)") }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        MainActor.assumeIsolated { set(false) }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            withAnimation(.spring(duration: 0.3)) { model.expanded = true }
            rebind(toSource: true)
        }
        done(true)
    }
}

/// The player's time and caption, apart from `PlayerModel` (handed to the views with
/// `.environmentObject(model.clock)`): they change four times a second while a video plays,
/// and every view that observes `PlayerModel` redraws with them. A redraw of a view above
/// an open ⋮ menu makes SwiftUI update the visible menu (`updateVisibleMenu`), so menus in
/// the feeds and the related videos flickered while a video played. Only the views that
/// show the time (seek bar, time, mini player bar, captions) observe this.
@MainActor
final class PlayerClock: ObservableObject {
    /// seconds
    @Published fileprivate(set) var position: Double = 0
    @Published fileprivate(set) var duration: Double = 0
    @Published fileprivate(set) var buffered: Double = 0
    /// 0...1
    @Published fileprivate(set) var progress: Double = 0
    /// the caption lines on screen now
    @Published fileprivate(set) var captionText: String?

    fileprivate func tick(position: Double, duration: Double, buffered: Double) {
        if self.duration != duration { self.duration = duration }
        if self.position != position { self.position = position }
        if self.buffered != buffered { self.buffered = buffered }
        let progress = duration > 0 ? position / duration : 0
        if self.progress != progress { self.progress = progress }
    }
}

/// The video picture (the watch page under `PlayerControls`, fullscreen, the mini
/// player), with Picture in Picture that starts by itself when the app goes to the
/// background while a video plays.
struct PlayerSurface: UIViewRepresentable {
    @ObservedObject var model: PlayerModel
    /// "Zoom to fill"
    var fill = false
    /// Settings > Player > "Picture-in-picture"
    @AppStorage(PlayerPrefs.autoPip) private var autoPip = true

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        // the picture takes no touches: on iOS 26 this view (with its PiP controller) got
        // every touch over the player, so the controls drawn above it never saw a tap
        // (no buttons, no fullscreen, no seeking); the controls handle them all
        v.isUserInteractionEnabled = false
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = model.detached ? nil : model.player
        model.pip.auto = autoPip && !model.audioOnly
        model.pip.add(v.playerLayer)
        return v
    }

    func makeCoordinator() -> PlayerModel { model }

    static func dismantleUIView(_ v: LayerView, coordinator model: PlayerModel) {
        MainActor.assumeIsolated { model.pip.remove(v.playerLayer) }
    }

    func updateUIView(_ v: LayerView, context: Context) {
        let wanted = model.detached ? nil : model.player
        if v.playerLayer.player !== wanted { v.playerLayer.player = wanted }
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if v.playerLayer.videoGravity != gravity { v.playerLayer.videoGravity = gravity }
        // audio only has no picture for the window
        model.pip.auto = autoPip && !model.audioOnly
    }
}
