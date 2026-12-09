import AVFoundation
import MediaPlayer
import SwiftUI

/// The see-through dark circle behind each control, as in YouTube's 2025 player.
private let controlBg = Color.black.opacity(0.4)

/// Everything drawn over the video (Android `ui/screens/watch/PlayerControls.kt`): the
/// controls shade, double-tap seeking, hold for speed, the fullscreen swipes (brightness,
/// volume, down to leave), the captions, the seek bar with the scrub time, the settings
/// sheet, and the error overlay.
struct PlayerControls: View {
    @ObservedObject var model: PlayerModel
    /// the time and caption (apart from the model, so only these views redraw with them)
    @EnvironmentObject private var clock: PlayerClock
    let fullscreen: Bool
    var onCollapse: () -> Void = {}

    private enum Side { case back, forward }
    /// what a vertical drag in fullscreen does (Android: modes 1, 2 and 3)
    private enum Swipe { case brightness, volume, dismiss }

    @State private var visible = true
    /// bumped on every interaction, restarting the auto-hide
    @State private var interaction = 0
    @State private var scrub: Double?
    @State private var seekSide: Side?
    @State private var seekAmount = 0
    @State private var seekTick = 0
    @State private var holding = false
    @State private var toast: String?
    @State private var showSettings = false
    // taps: a single tap waits to see whether a second one follows
    @State private var lastTap = Date.distantPast
    @State private var lastTapX: CGFloat = 0
    @State private var pendingTap: Task<Void, Never>?
    @State private var pressTask: Task<Void, Never>?
    @State private var pressed = false
    // fullscreen swipes: the mode, its level (0...1) and the drag's last height
    @State private var swipe: Swipe?
    @State private var swipeLevel: Double = 0
    @State private var swipeLastY: CGFloat = 0
    @State private var levels = DeviceLevels()

    @AppStorage(GesturePrefs.doubleTapSeek) private var step = GesturePrefs.defaultSeek
    @AppStorage(GesturePrefs.holdForSpeed) private var holdForSpeed = true
    @AppStorage(GesturePrefs.holdSpeed) private var holdSpeed = GesturePrefs.defaultHoldSpeed
    @AppStorage(GesturePrefs.swipeBrightness) private var swipeBrightness = true
    @AppStorage(GesturePrefs.swipeVolume) private var swipeVolume = true
    @AppStorage(GesturePrefs.swipeToDismiss) private var swipeToDismiss = true
    /// Settings > Player: "Hide controls after", "Show video title in player", "Seek bar
    /// preview thumbnails"
    @AppStorage(PlayerPrefs.controlsTimeout) private var timeout = PlayerPrefs.defaultControlsTimeout
    @AppStorage(PlayerPrefs.showTitleInPlayer) private var showTitle = true
    @AppStorage(PlayerPrefs.seekbarThumbnails) private var thumbnails = true
    @AppStorage(FeedPrefs.hideChapters) private var hideChapters = false
    /// fullscreen: the chapters open as a sheet (on the page they open over the details)
    @State private var showChapters = false
    private let doubleTap: Double = 0.3

    var body: some View {
        GeometryReader { g in
            ZStack {
                gestureLayer(size: g.size)
                // double-tap seek feedback
                if seekSide == .back {
                    SeekRipple(seconds: seekAmount, forward: false)
                        .frame(width: g.size.width * 0.4).frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity).allowsHitTesting(false)
                }
                if seekSide == .forward {
                    SeekRipple(seconds: seekAmount, forward: true)
                        .frame(width: g.size.width * 0.4).frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity).allowsHitTesting(false)
                }
                if holding {
                    Pill {
                        Text(PlayerSettingsSheet.speed(Float(holdSpeed))).font(.system(size: 14, weight: .semibold))
                        Image(systemName: "forward.fill").font(.system(size: 14))
                    }
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 14)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    .allowsHitTesting(false)
                }
                // brightness / volume while swiping
                if swipe == .brightness || swipe == .volume {
                    Pill {
                        Image(systemName: swipe == .brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 16)).frame(width: 22)
                        Capsule().fill(.white.opacity(0.3)).frame(width: 120, height: 4)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 120 * swipeLevel, height: 4) }
                            .padding(.leading, 6)
                    }
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, 24)
                    .allowsHitTesting(false)
                }
                // always in the tree, faded: a removal transition here could linger on
                // screen after `visible` went false (the player redraws four times a second)
                controls(g.size)
                    .opacity(visible || scrub != nil ? 1 : 0)
                    .allowsHitTesting(visible || scrub != nil)
                if let text = clock.captionText {
                    let raised = visible || scrub != nil
                    CaptionOverlay(text: text, fullscreen: fullscreen)
                        .frame(maxWidth: g.size.width * 0.86)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        // above the time and the seek bar while they show
                        .padding(.bottom, fullscreen ? (raised ? 112 : 28) : (raised ? 58 : 14))
                        .allowsHitTesting(false)
                }
                if !fullscreen && !(model.video?.is_live ?? false) {
                    Seekbar(model: model, showThumb: visible || scrub != nil, scrub: $scrub, onInteract: { interaction += 1 })
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .offset(y: 11)
                }
                if let scrub {
                    scrubTime(scrub, width: g.size.width)
                }
                if let toast {
                    Pill { Text(toast).font(.system(size: 13, weight: .medium)) }
                        .frame(maxHeight: .infinity, alignment: .top).padding(.top, 56)
                        .transition(.opacity).allowsHitTesting(false)
                }
                // SponsorBlock's skip button (Android: bottom right, over the controls)
                if let seg = model.skipPrompt {
                    Button { model.skipPrompted(); interaction += 1 } label: {
                        HStack(spacing: 8) {
                            Circle().fill(seg.category.color).frame(width: 8, height: 8)
                            Text(seg.isHighlight ? "Skip to highlight" : "Skip \(seg.category.label.lowercased())")
                                .font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.forward.2").font(.system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 12).padding(.bottom, fullscreen ? 140 : 40)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                // "Skipped sponsor · Undo" (Android's toast with Undo)
                if let skip = model.lastSkip {
                    HStack(spacing: 12) {
                        Text("Skipped \(skip.segment.category.label.lowercased())").font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Button("Undo") { model.undoSkip() }.font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.link)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.72), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .top).padding(.top, fullscreen ? 64 : 52)
                    .transition(.opacity)
                    .task(id: skip.segment.id) {
                        try? await Task.sleep(for: .seconds(4))
                        if model.lastSkip?.segment.id == skip.segment.id { model.lastSkip = nil }
                    }
                }
                if let error = model.error {
                    VStack(spacing: 12) {
                        Text(error).font(.system(size: 14)).foregroundStyle(.white).multilineTextAlignment(.center)
                        Button("Retry") { model.retry() }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.85))
                }
            }
            .animation(.easeOut(duration: 0.15), value: visible)
            .animation(.easeOut(duration: 0.15), value: scrub != nil)
            .animation(.easeOut(duration: 0.15), value: seekSide)
            .animation(.easeOut(duration: 0.15), value: holding)
            .animation(.easeOut(duration: 0.2), value: model.skipPrompt)
            .animation(.easeOut(duration: 0.2), value: model.lastSkip?.segment.id)
        }
        // auto-hide while playing
        .task(id: "\(visible)-\(interaction)-\(model.isPlaying)-\(scrub == nil)") {
            guard visible, model.isPlaying, scrub == nil else { return }
            try? await Task.sleep(for: .seconds(Double(timeout)))
            if !Task.isCancelled { visible = false }
        }
        .task(id: seekTick) {
            guard seekSide != nil else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !Task.isCancelled { seekSide = nil; seekAmount = 0 }
        }
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { toast = nil }
        }
        .sheet(isPresented: $showSettings) {
            PlayerSettingsSheet(model: model)
                .presentationDetents(fullscreen ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showChapters) {
            ChaptersPanel()
                .environmentObject(model)
                .environmentObject(clock)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: gestures

    /// YouTube's taps (Android's gesture layer): one tap shows or hides the controls; a
    /// double tap on the left or right 40 % seeks (Settings > Gestures: 5 to 30 s); while
    /// that seek shows, each further tap on the same side seeks again at once; a double tap
    /// in the middle plays or pauses; holding plays faster until the finger lifts.
    /// In fullscreen a vertical drag changes the brightness on the left, the volume on the
    /// right, and anywhere else (or low down) a drag down leaves fullscreen.
    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .background { if fullscreen { DeviceLevelsHost(levels: levels).frame(width: 1, height: 1) } }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        guard pressed else {
                            pressed = true
                            pressTask = Task {
                                try? await Task.sleep(for: .milliseconds(500))
                                guard !Task.isCancelled, holdForSpeed, model.isPlaying, !(model.video?.is_live ?? false) else { return }
                                pendingTap?.cancel()
                                holding = true
                                visible = false
                                model.holdSpeed(Float(holdSpeed))
                            }
                            return
                        }
                        if let swipe {
                            swiped(swipe, to: v.translation.height, height: size.height)
                            return
                        }
                        // moved away: no hold, no tap; in fullscreen a vertical drag swipes
                        guard !holding, hypot(v.translation.width, v.translation.height) > 12 else { return }
                        pressTask?.cancel()
                        if fullscreen && abs(v.translation.height) > abs(v.translation.width) {
                            startSwipe(at: v.startLocation, size: size)
                            swipeLastY = v.translation.height
                        }
                    }
                    .onEnded { v in
                        pressed = false
                        pressTask?.cancel()
                        if holding {
                            holding = false
                            model.holdSpeed(nil)
                            return
                        }
                        if let mode = swipe {
                            swipe = nil
                            // Android: down more than a tenth of the height
                            if mode == .dismiss && swipeToDismiss && v.translation.height > size.height * 0.1 {
                                model.setFullscreen(false)
                            }
                            return
                        }
                        guard hypot(v.translation.width, v.translation.height) < 12 else { return }
                        tap(at: v.location.x, width: size.width)
                    }
            )
    }

    /// Android's zones: the bottom 28 % and the middle leave fullscreen; the left 28 % is
    /// brightness and the right 28 % volume, when they are on.
    private func startSwipe(at p: CGPoint, size: CGSize) {
        if p.y > size.height * 0.72 {
            swipe = .dismiss
        } else if p.x < size.width * 0.28 && swipeBrightness {
            swipe = .brightness
            swipeLevel = levels.brightness
        } else if p.x > size.width * 0.72 && swipeVolume {
            swipe = .volume
            swipeLevel = levels.volume
        } else {
            swipe = .dismiss
        }
    }

    /// A full swipe over 80 % of the height goes from 0 to 1, as on Android.
    private func swiped(_ mode: Swipe, to y: CGFloat, height: CGFloat) {
        let dy = y - swipeLastY
        swipeLastY = y
        switch mode {
        case .brightness:
            swipeLevel = min(max(swipeLevel - dy / (max(height, 1) * 0.8), 0.01), 1)
            levels.setBrightness(swipeLevel)
        case .volume:
            swipeLevel = min(max(swipeLevel - dy / (max(height, 1) * 0.8), 0), 1)
            levels.setVolume(swipeLevel)
        case .dismiss:
            break
        }
    }

    private func tap(at x: CGFloat, width: CGFloat) {
        let side: Side? = x < width * 0.4 ? .back : x > width * 0.6 ? .forward : nil
        let now = Date()
        let quick = now.timeIntervalSince(lastTap) < doubleTap + 0.1 && abs(x - lastTapX) < 144
        if let active = seekSide, side == active {
            pendingTap?.cancel()
            seek(active)
            seekAmount += step
            seekTick += 1
        } else if quick, pendingTap != nil {
            pendingTap?.cancel()
            pendingTap = nil
            if let side {
                seek(side)
                seekSide = side
                seekAmount = step
                seekTick += 1
                visible = false
            } else {
                model.togglePlay()
                visible = true
                interaction += 1
            }
        } else {
            seekSide = nil
            // a tap still waiting (far from this one) counts once with it
            pendingTap?.cancel()
            pendingTap = Task {
                try? await Task.sleep(for: .seconds(doubleTap))
                guard !Task.isCancelled else { return }
                pendingTap = nil
                visible.toggle()
                interaction += 1
            }
        }
        lastTap = now
        lastTapX = x
    }

    private func seek(_ side: Side) {
        model.skip(side == .back ? -Double(step) : Double(step))
    }

    // MARK: controls

    private func controls(_ size: CGSize) -> some View {
        ZStack {
            // the dimming covers the whole picture, also under the camera and a side status
            // bar, where the buttons don't go
            Color.black.opacity(0.32).allowsHitTesting(false).ignoresSafeArea(edges: fullscreen ? .all : .horizontal)
            VStack(spacing: 0) {
                topRow
                Spacer(minLength: 0)
                bottomRow
            }
            .padding(fullscreen ? EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 12) : EdgeInsets())
            centerRow
        }
    }

    private var topRow: some View {
        HStack(spacing: 4) {
            CircleButton(icon: "chevron.down", size: 40) {
                if fullscreen { model.setFullscreen(false) } else { onCollapse() }
            }
            .padding(6)
            if fullscreen && showTitle {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.watch?.title ?? model.video?.title ?? "").font(.titleMedium).foregroundStyle(.white).lineLimit(1)
                    Text(model.watch?.channel ?? model.video?.channel ?? "").font(.bodySmall).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer()
            }
            // autoplay, captions and settings: the top-right of YouTube's player, on one pill
            HStack(spacing: 0) {
                if !(model.video?.is_live ?? false) {
                    AutoplaySwitch(on: model.autoplay) {
                        model.autoplay.toggle()
                        interaction += 1
                        toast = model.autoplay ? "Autoplay is on" : "Autoplay is off"
                    }
                    .padding(.horizontal, 6)
                }
                Button {
                    interaction += 1
                    if model.captions.isEmpty {
                        toast = "Captions aren't available for this video"
                    } else if model.caption != nil {
                        model.setCaption(nil)
                    } else {
                        model.setCaption(CaptionTrack.preferred(in: model.captions))
                    }
                } label: {
                    Image(systemName: model.caption != nil ? "captions.bubble.fill" : "captions.bubble")
                        .accessibilityLabel("Captions")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(model.captions.isEmpty ? 0.5 : 1))
                        .frame(width: 40, height: 40)
                }
                Button { interaction += 1; showSettings = true } label: {
                    Image(systemName: "gearshape.fill").font(.system(size: 18)).foregroundStyle(.white).frame(width: 40, height: 40)
                }
            }
            .padding(.horizontal, 2)
            .frame(height: 40)
            .background(controlBg, in: Capsule())
            .padding(.trailing, 6)
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
    }

    private var centerRow: some View {
        HStack(spacing: fullscreen ? 56 : 36) {
            CircleButton(icon: "backward.end.fill", size: 52, enabled: model.hasPrevious) { model.previous(); interaction += 1 }
            ZStack {
                if model.buffering && !model.isPlaying || model.buffering && clock.position == 0 {
                    ProgressView().tint(.white).controlSize(.large).frame(width: 68, height: 68)
                } else {
                    Button { model.togglePlay(); interaction += 1 } label: {
                        Image(systemName: model.ended ? "arrow.counterclockwise" : model.isPlaying && !model.buffering ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 68, height: 68)
                            .background(controlBg, in: Circle())
                    }
                    .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                }
            }
            CircleButton(icon: "forward.end.fill", size: 52, enabled: model.hasNext) { model.next(); interaction += 1 }
        }
    }

    private var bottomRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if model.video?.is_live ?? false {
                    Text("LIVE").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.live, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    Text(Self.time(scrub ?? clock.position) + " / " + Self.time(clock.duration))
                        .font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(controlBg, in: Capsule())
                        .fixedSize()
                    // Android: "  •  " and the chapter playing; a tap opens the chapters
                    if !hideChapters, let chapter = model.watch?.chapters.at(clock.position) {
                        Text("  •  ").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                        Button {
                            interaction += 1
                            if fullscreen { showChapters = true } else { model.chaptersOpen = true }
                        } label: {
                            HStack(spacing: 0) {
                                Text(chapter.title).font(.system(size: 13)).lineLimit(1)
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).padding(.leading, 2)
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 3)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 8)
                CircleButton(icon: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: 40) {
                    interaction += 1
                    model.setFullscreen(!fullscreen)
                }
                .padding(.trailing, 4)
            }
            .padding(.leading, 14).padding(.trailing, 4)
            if fullscreen && !(model.video?.is_live ?? false) {
                Seekbar(model: model, showThumb: true, scrub: $scrub, onInteract: { interaction += 1 })
                    .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, fullscreen ? 16 : 10)
    }

    /// Over the seek bar while scrubbing (Android's `ScrubPreview`): the storyboard's
    /// frame for that time, when the video has one, and the time.
    private func scrubTime(_ seconds: Double, width: CGFloat) -> some View {
        let frac = clock.duration > 0 ? min(max(seconds / clock.duration, 0), 1) : 0
        let w: CGFloat = 170
        let x = min(max(width * frac - w / 2, 8), width - w - 8)
        return VStack(spacing: 6) {
            if thumbnails, let board = model.storyboard, let frame = board.frame(at: seconds, length: clock.duration) {
                StoryboardFrame(url: frame.url, rect: frame.rect)
                    .frame(width: 160, height: 160 * CGFloat(board.height) / CGFloat(board.width))
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.9), lineWidth: 1.5))
            }
            if !hideChapters, let chapter = model.watch?.chapters.at(seconds) {
                Text(chapter.title)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 3)
                    .frame(maxWidth: w)
            }
            Text(Self.time(seconds))
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 3)
        }
            .frame(width: w)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .offset(x: x, y: fullscreen ? -130 : -30)
            .allowsHitTesting(false)
    }

    /// `Format.position`: 0:05, 12:34, 1:02:03.
    static func time(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "0:00" }
        let t = Int(s)
        let (h, m, sec) = (t / 3600, t % 3600 / 60, t % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// The seek bar (Android `Seekbar.kt`): track, buffered and played ranges cut where
/// chapters start, and a thumb that grows while dragging; tap to jump, drag to scrub.
struct Seekbar: View {
    @ObservedObject var model: PlayerModel
    /// the time and caption (apart from the model, so only these views redraw with them)
    @EnvironmentObject private var clock: PlayerClock
    @AppStorage(PlayerPrefs.seekbarChapters) private var seekbarChapters = true
    @AppStorage(FeedPrefs.hideChapters) private var hideChapters = false
    let showThumb: Bool
    @Binding var scrub: Double?
    var onInteract: () -> Void

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let dur = max(clock.duration, 1)
            let shown = min(max((scrub ?? clock.position) / dur, 0), 1)
            let h: CGFloat = scrub != nil ? 5 : 3
            let thumb: CGFloat = scrub != nil ? 8 : showThumb ? 6 : 0
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.28)).frame(height: h)
                    Rectangle().fill(.white.opacity(0.5)).frame(width: w * min(max(clock.buffered / dur, 0), 1), height: h)
                    Rectangle().fill(Theme.accent).frame(width: w * shown, height: h)
                }
                .frame(width: w, alignment: .leading)
                .mask { ChapterCuts(starts: chapterStarts) }
                // SponsorBlock segments in their colours, highlights as a short tick
                // (only once the length is known: before, every segment would span the bar)
                ForEach(clock.duration > 0 ? model.segments : []) { seg in
                    let x = w * min(seg.start / dur, 1)
                    if seg.isHighlight {
                        RoundedRectangle(cornerRadius: 2).fill(seg.category.color)
                            .frame(width: 4, height: h + 2)
                            .offset(x: x - 2)
                    } else {
                        Rectangle().fill(seg.category.color.opacity(0.9))
                            .frame(width: min(max(w * (seg.end - seg.start) / dur, 2), max(w - x, 0)), height: h)
                            .offset(x: x)
                    }
                }
                .allowsHitTesting(false)
                Circle().fill(Theme.accent).frame(width: thumb * 2, height: thumb * 2)
                    .offset(x: w * shown - thumb)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: scrub != nil)
            .animation(.easeOut(duration: 0.15), value: showThumb)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        scrub = min(max(v.location.x / w, 0), 1) * dur
                        onInteract()
                    }
                    .onEnded { v in
                        model.seek(to: min(max(v.location.x / w, 0), 1) * dur)
                        scrub = nil
                    }
            )
        }
        .frame(height: 24)
    }

    /// Where chapters start, as fractions (not at the very ends; none before the length is known).
    private var chapterStarts: [Double] {
        guard seekbarChapters, !hideChapters, clock.duration > 0, let chapters = model.watch?.chapters else { return [] }
        return chapters.map { $0.start / clock.duration }.filter { $0 > 0.002 && $0 < 0.998 }
    }
}

/// The screen's brightness and the system volume, for the fullscreen swipes.
///
/// Brightness: `UIScreen.brightness` of the player's own window scene. It is system-wide on
/// iOS (Android sets only the app window's), so the brightness from before the first swipe
/// comes back when the app leaves the foreground.
///
/// Volume: iOS has no public setter for the system volume. `MPVolumeView` is the
/// sanctioned control for it; a nearly invisible one sits in the fullscreen player and its
/// slider is moved. That changes the real output volume (the hardware buttons and Control
/// Center follow) and, with the view on screen, iOS shows no volume HUD over the video.
/// The alternative, `AVPlayer.volume`, only scales this player under the system level, so
/// a swipe could never go louder than the buttons have set.
@MainActor final class DeviceLevels {
    fileprivate weak var host: UIView?
    fileprivate weak var volumeView: MPVolumeView?

    /// the brightness before the app changed it, restored when the app leaves
    private static var system: (screen: UIScreen, value: CGFloat)?
    private static var observer: NSObjectProtocol?

    private var screen: UIScreen? { host?.window?.windowScene?.screen }

    var brightness: Double { Double(screen?.brightness ?? 0.5) }

    func setBrightness(_ value: Double) {
        guard let screen else { return }
        if Self.system == nil {
            Self.system = (screen, screen.brightness)
            Self.observer = Self.observer ?? NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    guard let system = DeviceLevels.system else { return }
                    system.screen.brightness = system.value
                    DeviceLevels.system = nil
                }
            }
        }
        screen.brightness = CGFloat(value)
    }

    var volume: Double { Double(AVAudioSession.sharedInstance().outputVolume) }

    func setVolume(_ value: Double) {
        guard let slider = volumeView?.subviews.lazy.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = Float(value)
        slider.sendActions(for: .valueChanged)
    }
}

/// Puts the hidden `MPVolumeView` in the window and hands `DeviceLevels` its view.
private struct DeviceLevelsHost: UIViewRepresentable {
    let levels: DeviceLevels

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.isUserInteractionEnabled = false
        let volume = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        // not hidden and not fully transparent, or iOS treats it as gone and shows its HUD
        volume.alpha = 0.01
        view.addSubview(volume)
        view.clipsToBounds = true
        levels.host = view
        levels.volumeView = volume
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// `CircleButton`: an icon on the see-through dark circle.
private struct CircleButton: View {
    let icon: String
    let size: CGFloat
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.4))
                .frame(width: size, height: size)
                .background(controlBg, in: Circle())
        }
        .disabled(!enabled)
    }
}

/// `Pill`: white text and icons on a dark capsule (hold for 2x, toasts).
private struct Pill<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 4) { content() }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.black.opacity(0.65), in: Capsule())
    }
}

/// The autoplay switch on the top pill: a small switch with play / pause in its thumb.
private struct AutoplaySwitch: View {
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(.white.opacity(on ? 0.5 : 0.2)).frame(width: 36, height: 20)
                Circle().fill(.white.opacity(on ? 1 : 0.9)).frame(width: 18, height: 18)
                    .overlay(Image(systemName: on ? "play.fill" : "pause.fill").font(.system(size: 8)).foregroundStyle(.black))
                    .padding(1)
            }
            .animation(.easeOut(duration: 0.15), value: on)
            .frame(height: 40)
        }
        .accessibilityLabel("Autoplay")
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// `SeekRipple`: the half-circle glow with three chevrons and "10 seconds".
private struct SeekRipple: View {
    let seconds: Int
    let forward: Bool
    @State private var phase = 0

    var body: some View {
        ZStack {
            (forward
                ? UnevenRoundedRectangle(topLeadingRadius: 1000, bottomLeadingRadius: 1000)
                : UnevenRoundedRectangle(bottomTrailingRadius: 1000, topTrailingRadius: 1000))
                .fill(.white.opacity(0.14))
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { i in
                        let idx = forward ? i : 2 - i
                        Image(systemName: "play.fill")
                            .font(.system(size: 13))
                            .scaleEffect(x: forward ? 1 : -1)
                            .foregroundStyle(.white.opacity(idx == phase || idx == phase - 1 ? 1 : 0.35))
                    }
                }
                Text("\(seconds) seconds").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                phase = (phase + 1) % 4
            }
        }
    }
}

/// The player's settings (Android `PlayerSettingsSheet.kt`): quality, speed, captions,
/// the audio track (when the video has dubs), audio only, loop, zoom to fill and the sleep
/// timer, each list on its own page.
struct PlayerSettingsSheet: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    private enum Page { case main, quality, speed, captions, audio, sleep }
    @State private var page = Page.main
    @State private var custom: Float = 1

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                switch page {
                case .main: main
                case .quality:
                    Header(title: "Quality") { page = .main }
                    Choice(title: "Auto", badge: "Adjusts to your connection", selected: model.quality == 0) { model.setQuality(0); dismiss() }
                    ForEach(model.qualities, id: \.self) { h in
                        Choice(title: "\(h)p", badge: h >= 2160 ? "4K" : h >= 720 ? "HD" : nil, selected: model.quality == h) { model.setQuality(h); dismiss() }
                    }
                case .speed:
                    Header(title: "Playback speed") { page = .main }
                    VStack(spacing: 4) {
                        Text(Self.speed(custom)).font(.system(size: 24))
                        Slider(value: $custom, in: 0.25...4, step: 0.05) { editing in if !editing { model.setSpeed(custom) } }
                            .tint(Theme.accent)
                    }
                    .padding(.horizontal, 24).padding(.vertical, 8)
                    ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3] as [Float], id: \.self) { s in
                        Choice(title: s == 1 ? "Normal" : Self.speed(s), badge: nil, selected: model.speed == s) { model.setSpeed(s); dismiss() }
                    }
                case .captions:
                    Header(title: "Captions") { page = .main }
                    Choice(title: "Off", badge: nil, selected: model.caption == nil) { model.setCaption(nil); dismiss() }
                    ForEach(model.captions, id: \.self) { c in
                        Choice(title: c.name, badge: nil, selected: model.caption == c) { model.setCaption(c); dismiss() }
                    }
                case .audio:
                    Header(title: "Audio track") { page = .main }
                    ForEach(model.audioTracks) { a in
                        Choice(title: a.label, badge: nil, selected: model.audioTrack == a) { model.setAudio(a); dismiss() }
                    }
                case .sleep:
                    Header(title: "Sleep timer") { page = .main }
                    Choice(title: "Off", badge: nil, selected: model.sleepAt == nil && !model.sleepAtEnd) { model.setSleepTimer(minutes: 0); dismiss() }
                    ForEach([10, 15, 20, 30, 45, 60], id: \.self) { m in
                        Choice(title: "\(m) minutes", badge: nil, selected: false) { model.setSleepTimer(minutes: m); dismiss() }
                    }
                    Choice(title: "End of video", badge: nil, selected: model.sleepAtEnd) { model.setSleepTimer(minutes: -1); dismiss() }
                }
            }
            .padding(.top, 12).padding(.bottom, 12)
            .animation(.easeOut(duration: 0.2), value: page)
        }
        .background(Theme.bg)
        .onAppear { custom = model.speed }
    }

    @ViewBuilder private var main: some View {
        let live = model.video?.is_live ?? false
        if !model.qualities.isEmpty && !model.audioOnly {
            let h = model.playingHeight
            MenuRow(icon: "slider.horizontal.3", title: "Quality", value: model.quality == 0 ? "Auto" + (h > 0 ? " (\(h)p)" : "") : "\(model.quality)p") { page = .quality }
        }
        if !live {
            MenuRow(icon: "speedometer", title: "Playback speed", value: model.speed == 1 ? "Normal" : Self.speed(model.speed)) { page = .speed }
        }
        MenuRow(icon: "captions.bubble", title: "Captions", value: model.caption?.name ?? (model.captions.isEmpty ? "Unavailable" : "Off")) {
            if !model.captions.isEmpty { page = .captions }
        }
        if model.audioTracks.count > 1 {
            MenuRow(icon: "speaker.wave.2", title: "Audio track", value: model.audioTrack?.label ?? "Default") { page = .audio }
        }
        // Android's "Audio only" row: the audio rendition alone, from the same spot
        if model.canAudioOnly {
            ToggleRow(icon: "headphones", title: "Audio only", on: model.audioOnly) { model.setAudioOnly($0); dismiss() }
        }
        ToggleRow(icon: "repeat", title: "Loop video", on: model.loop) { model.loop = $0 }
        ToggleRow(icon: "aspectratio", title: "Zoom to fill", on: model.zoom) { model.zoom = $0 }
        MenuRow(icon: "moon", title: "Sleep timer", value: model.sleepAtEnd ? "End of video" : model.sleepAt.map { "\(Int($0.timeIntervalSinceNow / 60) + 1) min left" } ?? "Off") { page = .sleep }
    }

    /// `Format.speed`: 1.5x, 0.25x.
    static func speed(_ s: Float) -> String {
        let r = (s * 100).rounded() / 100
        return (r == r.rounded() ? String(format: "%.0f", r) : String(format: "%g", r)) + "x"
    }
}

private struct Header: View {
    let title: String
    let back: () -> Void
    var body: some View {
        Button(action: back) {
            HStack(spacing: 16) {
                Image(systemName: "arrow.left").font(.system(size: 18))
                Text(title).font(.titleMedium)
                Spacer()
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MenuRow: View {
    let icon: String
    let title: String
    let value: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 24)
                Text(title).font(.system(size: 16))
                Spacer()
                Text(value).font(.system(size: 14)).foregroundStyle(Theme.text2)
                Image(systemName: "chevron.right").font(.system(size: 13)).foregroundStyle(Theme.text2)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ToggleRow: View {
    let icon: String
    let title: String
    let on: Bool
    let set: (Bool) -> Void
    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: set)) {
            HStack(spacing: 20) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 24)
                Text(title).font(.system(size: 16))
            }
            .foregroundStyle(Theme.text)
        }
        .tint(Theme.accent)
        .padding(.horizontal, 20).padding(.vertical, 6)
    }
}

private struct Choice: View {
    let title: String
    let badge: String?
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: "checkmark").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : .clear)
                    .frame(width: 22)
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                if let badge { Text(badge).font(.labelSmall).foregroundStyle(Theme.accent) }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One frame of a storyboard sheet: the sheet is fetched once and kept while the app runs.
struct StoryboardFrame: View {
    let url: URL
    let rect: CGRect
    /// the sheet fetched, for the URL it came from
    @State private var sheet: (url: URL, image: UIImage)?

    private static let cache = NSCache<NSURL, UIImage>()

    var body: some View {
        Group {
            if let image = cropped {
                Image(decorative: image, scale: 1).resizable()
            } else {
                Color.black
            }
        }
        .task(id: url) {
            if let cached = Self.cache.object(forKey: url as NSURL) {
                sheet = (url, cached)
                return
            }
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
            Self.cache.setObject(image, forKey: url as NSURL)
            if !Task.isCancelled { sheet = (url, image) }
        }
    }

    /// The frame's part of the sheet (the last sheet can be shorter).
    private var cropped: CGImage? {
        // another sheet's picture would show the wrong frame
        guard let sheet, sheet.url == url, let cg = sheet.image.cgImage else { return nil }
        let r = rect.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return r.isEmpty ? nil : cg.cropping(to: r)
    }
}
