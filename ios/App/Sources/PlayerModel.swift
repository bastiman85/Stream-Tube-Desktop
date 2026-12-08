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

    let player = AVPlayer()
    private var timeObserver: Any?
    private var loading: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()
    private var nowPlaying: NowPlaying?

    init() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, let item = self.player.currentItem else { return }
                let total = item.duration.seconds
                self.progress = total.isFinite && total > 0 ? time.seconds / total : 0
            }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.isPlaying = $0 != .paused
                self?.nowPlaying?.update()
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

    /// Opens a video on the full watch page and starts it.
    func open(_ v: Video) {
        withAnimation(.spring(duration: 0.3)) { expanded = true }
        guard v.id != video?.id else { return }
        video = v
        watch = nil
        error = nil
        progress = 0
        player.replaceCurrentItem(with: nil)
        loading?.cancel()
        loading = Task {
            async let details = Core.watch(v.id)
            do {
                let p = try await Core.playback(v.id)
                guard !Task.isCancelled, video?.id == v.id, let url = URL(string: p.hls_url) else { return }
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
                player.play()
            } catch {
                if video?.id == v.id { self.error = error.localizedDescription }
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
        isPlaying ? player.pause() : player.play()
    }

    func skip(_ seconds: Double) {
        seek(to: player.currentTime().seconds + seconds)
    }

    func seek(to seconds: Double) {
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

/// The watch page's player: the system controls, and Picture in Picture that starts
/// by itself when the app goes to the background while a video plays.
struct PlayerController: UIViewControllerRepresentable {
    @ObservedObject var model: PlayerModel

    func makeCoordinator() -> PiPDelegate { PiPDelegate(model: model) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        // the app publishes Now Playing itself (NowPlaying), also for the mini player
        vc.updatesNowPlayingInfoCenter = false
        vc.delegate = context.coordinator
        vc.player = model.detached ? nil : model.player
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        let wanted = model.detached ? nil : model.player
        if vc.player !== wanted { vc.player = wanted }
    }
}

/// Keeps `pipActive` in step and brings the watch page back when PiP is closed with
/// its "return to app" button.
final class PiPDelegate: NSObject, AVPlayerViewControllerDelegate, AVPictureInPictureControllerDelegate {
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

    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) { set(true) }
    func playerViewController(_ vc: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) { MainActor.assumeIsolated { model.log("pip failed: \(error)") } }
    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) { set(false) }
    func playerViewController(_ vc: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { restore(done) }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { set(true) }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { MainActor.assumeIsolated { model.log("mini pip failed: \(error)") } }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) { set(false) }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) { restore(done) }
}

/// The video picture without controls (the mini player), with the same automatic PiP.
struct PlayerSurface: UIViewRepresentable {
    @ObservedObject var model: PlayerModel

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
    }
}
