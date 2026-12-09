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
    @Published private(set) var error: String?
    @Published var expanded = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var isPlaying = false
    /// Picture in Picture is showing the video (the inline views then give it up)
    @Published var pipActive = false
    /// In the background without PiP: the player is taken off every view, or iOS
    /// pauses it along with the hidden picture; the sound goes on
    @Published private(set) var detached = false

    // ---- what the custom controls show (Android `PlayerState` / `progress`) ----
    /// seconds
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var buffered: Double = 0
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
    @Published var autoplay = UserDefaults.standard.object(forKey: "autoplayNext") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoplay, forKey: "autoplayNext") }
    }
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
    @Published private(set) var captionText: String?
    /// the HLS audio renditions (dubs), the original first, and the one playing
    @Published private(set) var audioTracks: [AudioChoice] = []
    @Published private(set) var audioTrack: AudioChoice?
    /// when the sleep timer pauses: a time, or at the end of the video
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAtEnd = false
    /// videos opened before this one, for Previous
    private var back: [Video] = []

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
    private var loading: Task<Void, Never>?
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
                self.duration = total.isFinite ? total : 0
                self.position = time.seconds.isFinite ? time.seconds : 0
                self.progress = total.isFinite && total > 0 ? time.seconds / total : 0
                self.buffered = item.loadedTimeRanges.map(\.timeRangeValue)
                    .first { $0.containsTime(time) || $0.start.seconds > time.seconds - 1 }
                    .map { $0.end.seconds } ?? 0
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
        // the duration is known once the item is ready
        player.publisher(for: \.currentItem?.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.nowPlaying?.update() }
            .store(in: &bag)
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

    /// Opens a video on the full watch page and starts it.
    func open(_ v: Video) {
        open(v, remember: true)
    }

    /// Plays a downloaded file (Downloads): no playback lookup, so it plays offline. The
    /// watch page's details, related videos and comments still load when there is a
    /// network, and stay empty when there is none.
    func open(_ v: Video, localFile: URL) {
        open(v, remember: true, localFile: localFile)
    }

    private func open(_ v: Video, remember: Bool, localFile: URL? = nil) {
        withAnimation(.spring(duration: 0.3)) { expanded = true }
        // the same video again: keep playing it, unless its file is asked for
        guard v.id != video?.id || localFile != nil else { return }
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
        if remember, let current = video, current.id != v.id { back.append(current) }
        video = v
        watch = nil
        error = nil
        progress = 0
        position = 0
        duration = 0
        buffered = 0
        ended = false
        buffering = true
        qualities = []
        quality = 0
        captions = []
        storyboard = nil
        caption = nil
        captionText = nil
        cues = CueTimeline()
        captionTask?.cancel()
        audioTracks = []
        audioTrack = nil
        audibleGroup = nil
        segments = []
        skipPrompt = nil
        lastSkip = nil
        skipped = []
        player.replaceCurrentItem(with: nil)
        loading?.cancel()
        Task { await loadSegments(v.id) }
        loading = Task {
            async let details = Core.watch(v.id)
            if let localFile {
                let item = AVPlayerItem(url: localFile)
                player.replaceCurrentItem(with: item)
                player.play()
            } else {
                do {
                    let p = try await Core.playback(v.id)
                    guard !Task.isCancelled, video?.id == v.id, let url = URL(string: p.hls_url) else { return }
                    let asset = AVURLAsset(url: url)
                    let item = AVPlayerItem(asset: asset)
                    // the audio track is chosen before playing, so a dub never starts
                    await loadAudio(asset, item: item, hls: p.hls_url)
                    guard !Task.isCancelled, video?.id == v.id else { return }
                    captions = p.captions
                    storyboard = p.storyboard
                    player.replaceCurrentItem(with: item)
                    player.play()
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

    /// Next: the first related video (Android's up next).
    var hasNext: Bool { watch?.related.first != nil }
    var hasPrevious: Bool { !back.isEmpty || position > 3 }

    func next() {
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
        open(v, remember: false)
    }

    private func didEnd() {
        nowPlaying?.update()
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
        if autoplay, hasNext { next() }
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

    /// Playback speed; `defaultRate` keeps it after a pause.
    func setSpeed(_ s: Float) {
        speed = s
        player.defaultRate = s
        if player.rate > 0 { player.rate = s }
    }

    /// Hold for 2x (Android's long press): a speed for while the finger stays down.
    func holdSpeed(_ on: Bool) {
        guard isPlaying || !on else { return }
        player.rate = on ? 2 : speed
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
    private func loadAudio(_ asset: AVURLAsset, item: AVPlayerItem, hls: String) async {
        guard let (group, choices) = await AudioChoice.selectOriginal(asset, item: item, hls: hls) else { return }
        audibleGroup = group
        audioTracks = choices
        if let original = choices.first(where: \.original) {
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

    /// Caps the stream at a height (0: automatic), as the HLS player allows.
    func setQuality(_ height: Int) {
        guard let item = player.currentItem else { return }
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
        captionText = nil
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
        if text != captionText { captionText = text }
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
            guard !pipActive else { return }
            detached = true
            if playingWhenLeaving { player.play() }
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

    func collapse() {
        withAnimation(.spring(duration: 0.3)) { expanded = false }
    }

    func close() {
        loading?.cancel()
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
        back = []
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

/// Keeps `pipActive` in step and brings the watch page back when PiP is closed with
/// its "return to app" button.
final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    let model: PlayerModel
    var pip: AVPictureInPictureController?

    init(model: PlayerModel) { self.model = model }

    private func set(_ active: Bool) { MainActor.assumeIsolated { model.log("pip active=\(active)"); model.pipActive = active } }
    private func restore(_ done: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            withAnimation(.spring(duration: 0.3)) { model.expanded = true }
        }
        done(true)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { set(true) }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { MainActor.assumeIsolated { model.log("mini pip failed: \(error)") } }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { set(false) }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { restore(done) }
}

/// The video picture (the watch page under `PlayerControls`, fullscreen, the mini
/// player), with Picture in Picture that starts by itself when the app goes to the
/// background while a video plays.
struct PlayerSurface: UIViewRepresentable {
    @ObservedObject var model: PlayerModel
    /// "Zoom to fill"
    var fill = false

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeCoordinator() -> PiPDelegate { PiPDelegate(model: model) }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = model.detached ? nil : model.player
        if AVPictureInPictureController.isPictureInPictureSupported(), let pip = AVPictureInPictureController(playerLayer: v.playerLayer) {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            pip.delegate = context.coordinator
            context.coordinator.pip = pip
        }
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        let wanted = model.detached ? nil : model.player
        if v.playerLayer.player !== wanted { v.playerLayer.player = wanted }
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if v.playerLayer.videoGravity != gravity { v.playerLayer.videoGravity = gravity }
    }
}
