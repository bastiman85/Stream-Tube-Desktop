import AVFoundation
import SwiftUI

/// Fullscreen on the iPhone Duo's inner screen held upright and half open, like a small
/// laptop (as Netflix does it): the video fills the half above the fold; below it a dim,
/// blurred reflection of the video, with large glass controls over it. The controls fade
/// out after a few seconds of playing, leaving the reflection; a tap brings them back.
struct TabletopPlayer: View {
    @ObservedObject var model: PlayerModel
    /// the time and caption (apart from the model, so only these views redraw with them)
    @EnvironmentObject private var clock: PlayerClock
    @Environment(\.fold) private var fold
    @State private var scrub: Double?
    @State private var showSettings = false
    @State private var visible = true
    /// bumped by every touch: restarts the fade-out
    @State private var interaction = 0
    /// Settings > Player > "Seek bar preview thumbnails"
    @AppStorage(PlayerPrefs.seekbarThumbnails) private var thumbnails = true

    /// the video ends this far above the fold
    private static let margin: CGFloat = 28
    /// the controls start this far below the fold (the reflection right at it)
    private static let belowFold: CGFloat = 42

    var body: some View {
        ZStack {
            // catches every tap on the screen, also under the home indicator and the
            // reflection (which takes none), so nothing reaches the page below
            Color.black.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { visible.toggle() }; interaction += 1 }
            content
        }
    }

    private var content: some View {
        GeometryReader { g in
            let foldY = max(fold.window.height / 2 - g.frame(in: .global).minY, 0)
            VStack(spacing: 0) {
                screen
                    .frame(height: max(foldY - Self.margin, 0))
                    .ignoresSafeArea(edges: .top)
                // no gap: the reflection starts right under the video area (zoomed to fill,
                // the picture meets it; fitted, the letterbox bar stays)
                ZStack {
                    // the reflection reaches the bottom edge; the controls stay above the home
                    // indicator, where a tap would otherwise land on the bottom row's tiles
                    reflection.ignoresSafeArea(edges: .bottom)
                    panel
                        .padding(.horizontal, 14)
                        .padding(.top, Self.margin + Self.belowFold)
                        .padding(.bottom, 8)
                        .opacity(visible ? 1 : 0)
                        .allowsHitTesting(visible)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .contentShape(Rectangle())
        // a tap anywhere shows the controls, or hides them
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { visible.toggle() }; interaction += 1 }
        // the panel is always dark, like the player
        .environment(\.colorScheme, .dark)
        .task(id: "\(visible)-\(interaction)-\(model.isPlaying)-\(scrub == nil)-\(showSettings)") {
            guard visible, model.isPlaying, scrub == nil, !showSettings else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.4)) { visible = false }
        }
        .sheet(isPresented: $showSettings) {
            PlayerSettingsSheet(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// The video and its captions above the fold.
    private var screen: some View {
        ZStack(alignment: .bottom) {
            Color.black
            PlayerSurface(model: model, fill: model.zoom)
            if model.audioOnly, let video = model.video { AudioOnlyArt(video: video) }
            if let text = clock.captionText {
                CaptionOverlay(text: text, fullscreen: true)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Below the fold: the video mirrored at the fold, blurred and dimmed.
    private var reflection: some View {
        ZStack {
            MirrorSurface(player: model.player)
                .scaleEffect(x: 1, y: -1)
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
        }
        .allowsHitTesting(false)
    }

    /// Netflix's rows: close, title and the small toggles; back 10 / play / forward 10;
    /// the seek bar; previous, next, speed and fill.
    private var panel: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Tile(icon: "xmark", label: "Exit fullscreen") { model.setFullscreen(false) }
                    .frame(width: 104)
                titleCard
                Tile(icon: model.caption != nil ? "captions.bubble.fill" : "captions.bubble", label: "Captions", enabled: !model.captions.isEmpty) {
                    model.setCaption(model.caption != nil ? nil : CaptionTrack.preferred(in: model.captions))
                }
                .frame(width: 104)
                Tile(icon: "gearshape.fill", label: "Settings") { showSettings = true }
                    .frame(width: 104)
            }
            .frame(height: 104)
            // Netflix's middle row: the play tile a little wider than the two beside it
            GeometryReader { row in
                let side = (row.size.width - 20) * 0.3
                HStack(spacing: 10) {
                    Tile(icon: "gobackward.10", label: "Back 10 seconds", size: 28) { model.skip(-10) }
                        .frame(width: side)
                    Tile(icon: playIcon, label: model.isPlaying ? "Pause" : "Play", size: 32) { model.togglePlay() }
                    Tile(icon: "goforward.10", label: "Forward 10 seconds", size: 28) { model.skip(10) }
                        .frame(width: side)
                }
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                Seekbar(model: model, showThumb: true, scrub: $scrub, onInteract: { interaction += 1 })
                    .overlay(alignment: .topLeading) { scrubPreview }
                Text(PlayerControls.time(max(clock.duration - (scrub ?? clock.position), 0)))
                    .font(.system(size: 13, weight: .medium)).monospacedDigit()
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 6)
            HStack(spacing: 10) {
                Tile(icon: "backward.end.fill", label: "Previous", enabled: model.hasPrevious) { model.previous() }
                Tile(icon: "gauge.with.dots.needle.67percent", label: "Speed \(speedLabel)", caption: speedLabel) { nextSpeed() }
                Tile(icon: model.zoom ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: "Zoom to fill") { model.zoom.toggle() }
                Tile(icon: "forward.end.fill", label: "Next", enabled: model.hasNext) { model.next() }
            }
            .frame(height: 92)
        }
        // any touch on the panel keeps it up
        .simultaneousGesture(TapGesture().onEnded { interaction += 1 })
    }

    /// The channel's picture, the channel and the title, as Netflix shows the show and episode.
    private var titleCard: some View {
        HStack(spacing: 12) {
            Avatar(url: model.watch?.avatar ?? model.video?.avatar ?? "", size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.watch?.channel ?? model.video?.channel ?? "")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(model.watch?.title ?? model.video?.title ?? "")
                    .font(.system(size: 15)).foregroundStyle(Theme.text2).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glass(cornerRadius: 16)
    }

    /// While scrubbing: the storyboard frame for that time over the bar, and the time.
    @ViewBuilder private var scrubPreview: some View {
        if thumbnails, let scrub, let board = model.storyboard, let frame = board.frame(at: scrub, length: clock.duration) {
            GeometryReader { g in
                let w: CGFloat = 220
                let h = w * CGFloat(board.height) / CGFloat(board.width)
                let frac = clock.duration > 0 ? min(max(scrub / clock.duration, 0), 1) : 0
                VStack(spacing: 6) {
                    StoryboardFrame(url: frame.url, rect: frame.rect)
                        .frame(width: w, height: h)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.9), lineWidth: 1.5))
                    Text(PlayerControls.time(scrub))
                        .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 3)
                }
                .frame(width: w, height: h + 26)
                // above the bar (the reader's top), clear of the finger on it
                .offset(x: min(max(g.size.width * frac - w / 2, 0), g.size.width - w), y: -(h + 26 + 16))
            }
            .allowsHitTesting(false)
        }
    }

    private var playIcon: String {
        model.ended ? "arrow.counterclockwise" : model.isPlaying && !model.buffering ? "pause.fill" : "play.fill"
    }

    private static let speeds: [Float] = [1, 1.25, 1.5, 2, 0.75]

    private var speedLabel: String {
        model.speed == 1 ? "1x" : String(format: "%gx", model.speed)
    }

    private func nextSpeed() {
        let i = Self.speeds.firstIndex(of: model.speed) ?? 0
        model.setSpeed(Self.speeds[(i + 1) % Self.speeds.count])
    }
}

/// A large rounded glass button filling its space, for the controls below the fold.
private struct Tile: View {
    let icon: String
    let label: String
    var size: CGFloat = 20
    var caption: String?
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: size, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                if let caption {
                    Text(caption).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                }
            }
            .foregroundStyle(enabled ? Theme.text : Theme.text2.opacity(0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glass(cornerRadius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

private extension View {
    /// Liquid Glass where the system has it (iOS 26), else a material: the reflection shows
    /// through.
    @ViewBuilder
    func glass(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

/// A second picture of the same player, for the reflection (no Picture in Picture).
private struct MirrorSurface: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        v.isUserInteractionEnabled = false
        v.playerLayer.videoGravity = .resizeAspectFill
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
