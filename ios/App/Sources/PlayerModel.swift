import AVKit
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
    @Published private(set) var captions: [AVMediaSelectionOption] = []
    @Published private(set) var caption: AVMediaSelectionOption?
    /// when the sleep timer pauses: a time, or at the end of the video
    @Published private(set) var sleepAt: Date?
    @Published private(set) var sleepAtEnd = false
    /// videos opened before this one, for Previous
    private var back: [Video] = []

    let player = AVPlayer()
    private var timeObserver: Any?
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
            }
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

    private func open(_ v: Video, remember: Bool) {
        withAnimation(.spring(duration: 0.3)) { expanded = true }
        guard v.id != video?.id else { return }
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
        if remember, let current = video { back.append(current) }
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
        caption = nil
        player.replaceCurrentItem(with: nil)
        loading?.cancel()
        loading = Task {
            async let details = Core.watch(v.id)
            do {
                let p = try await Core.playback(v.id)
                guard !Task.isCancelled, video?.id == v.id, let url = URL(string: p.hls_url) else { return }
                let item = AVPlayerItem(url: url)
                player.replaceCurrentItem(with: item)
                player.play()
                Task { await loadOptions(item) }
            } catch {
                if video?.id == v.id {
                    self.error = error.localizedDescription
                    buffering = false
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

    /// The stream's heights and captions, once the item can say.
    private func loadOptions(_ item: AVPlayerItem) async {
        guard let asset = item.asset as? AVURLAsset else { return }
        if let variants = try? await asset.load(.variants) {
            let heights = Set(variants.compactMap { $0.videoAttributes.map { Int($0.presentationSize.height) } }.filter { $0 > 0 })
            if item === player.currentItem { qualities = heights.sorted(by: >) }
        }
        if let group = try? await asset.loadMediaSelectionGroup(for: .legible), item === player.currentItem {
            captions = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        }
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

    func setCaption(_ option: AVMediaSelectionOption?) {
        guard let item = player.currentItem, let asset = item.asset as? AVURLAsset else { return }
        caption = option
        Task {
            guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
            item.select(option, in: group)
        }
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
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { _ in }
    }

    func skip(_ seconds: Double) {
        seek(to: player.currentTime().seconds + seconds)
    }

    func seek(to seconds: Double) {
        history?.seeked(to: max(0, seconds))
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.nowPlaying?.update() }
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
