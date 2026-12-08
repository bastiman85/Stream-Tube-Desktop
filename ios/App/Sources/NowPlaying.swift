import AVKit
import MediaPlayer

/// The lock screen, Control Center and headphone controls (the Android app's media
/// session; ShadeTube's `Smtc_ios.mm` does the same with these two classes).
@MainActor
final class NowPlaying {
    private weak var model: PlayerModel?
    private var artwork: (id: String, art: MPMediaItemArtwork)?
    private var artworkTask: Task<Void, Never>?

    init(model: PlayerModel) {
        self.model = model
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.run { $0.player.play() } ?? .commandFailed }
        c.pauseCommand.addTarget { [weak self] _ in self?.run { $0.player.pause() } ?? .commandFailed }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.run { $0.togglePlay() } ?? .commandFailed }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { [weak self] _ in self?.run { $0.skip(10) } ?? .commandFailed }
        c.skipBackwardCommand.addTarget { [weak self] _ in self?.run { $0.skip(-10) } ?? .commandFailed }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            return self?.run { $0.seek(to: e.positionTime) } ?? .commandFailed
        }
        setEnabled(false)
    }

    private func run(_ f: (PlayerModel) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let model, model.video != nil else { return .noActionableNowPlayingItem }
        f(model)
        return .success
    }

    private func setEnabled(_ on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        for cmd in [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand, c.skipForwardCommand, c.skipBackwardCommand, c.changePlaybackPositionCommand] {
            cmd.isEnabled = on
        }
    }

    /// Publishes what plays now, where it is and whether it runs. Called when the
    /// video, its details or the play state change, and after a seek.
    func update() {
        guard let model, let video = model.video else {
            clear()
            return
        }
        setEnabled(true)
        let item = model.player.currentItem
        let duration = item?.duration.seconds ?? 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: model.watch?.title ?? video.title,
            MPMediaItemPropertyArtist: model.watch?.channel ?? video.channel,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.player.currentTime().seconds.isFinite ? model.player.currentTime().seconds : 0,
            MPNowPlayingInfoPropertyPlaybackRate: model.isPlaying ? Double(model.player.rate == 0 ? 1 : model.player.rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: video.is_live,
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let art = artwork, art.id == video.id {
            info[MPMediaItemPropertyArtwork] = art.art
        } else {
            loadArtwork(for: video)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = model.isPlaying ? .playing : .paused
    }

    func clear() {
        artworkTask?.cancel()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        setEnabled(false)
    }

    private func loadArtwork(for video: Video) {
        let url = URL(string: video.thumbnail.isEmpty ? "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg" : video.thumbnail)
        guard let url, artworkTask == nil || artwork?.id != video.id else { return }
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
            guard let self, !Task.isCancelled, self.model?.video?.id == video.id else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artwork = (video.id, art)
            self.artworkTask = nil
            self.update()
        }
    }
}
