import AVFoundation
import Combine
import SwiftUI

/// The Shorts tab (Android `ui/screens/shorts/ShortsScreen.kt`): a full-screen vertical
/// pager. Each Short plays looped on its own player, only while it is the page on
/// screen; the feed goes on from YouTube's Shorts sequence as the end nears. The main
/// player pauses while Shorts are open. With Settings > Shorts > "Full screen Shorts"
/// the status bar hides (RootView hides the navigation bar and the mini player) and a
/// back arrow in place of the title goes Home.
struct ShortsView: View {
    var openSearch: () -> Void
    /// the back arrow in full screen: to Home
    var goHome: () -> Void = {}
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var account: Account
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [Video] = []
    @State private var continuation: String?
    @State private var current: String?
    @State private var error: String?
    @State private var loadingMore = false
    /// what the user rated here; YouTube doesn't say how the account rated a video
    @State private var ratings: [String: Rating] = [:]
    @State private var comments: CommentsTarget?
    @State private var toast: String?
    @AppStorage(ShortsPrefs.fullscreen) private var fullscreen = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            if items.isEmpty {
                if let error {
                    VStack(spacing: 12) {
                        Text(error).font(.system(size: 14)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
                        Button("Try again") { Task { await loadFirst() } }.font(.labelLarge).foregroundStyle(.white)
                    }
                    .padding(32)
                    .frame(maxHeight: .infinity)
                } else {
                    ProgressView().tint(.white).controlSize(.large).frame(maxHeight: .infinity)
                }
            } else {
                pager
            }
            HStack {
                if fullscreen {
                    Button(action: goHome) {
                        Image(systemName: "arrow.left").font(.system(size: 20)).foregroundStyle(.white).frame(width: 48, height: 48)
                    }
                    .accessibilityLabel("Back")
                } else {
                    Text("Shorts").font(.titleLarge).foregroundStyle(.white).padding(.leading, 12)
                }
                Spacer()
                Button(action: openSearch) {
                    Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.white).frame(width: 48, height: 48)
                }
            }
            .padding(4)
            .shadow(color: .black.opacity(0.5), radius: 3)
            if let toast {
                Text(toast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.chipSelectedText)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.chipSelected, in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 96)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea(edges: .top))
        .statusBarHidden(fullscreen)
        .persistentSystemOverlays(fullscreen ? .hidden : .automatic)
        .onAppear { model.player.pause() }
        .task { if items.isEmpty { await loadFirst() } }
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { toast = nil }
        }
        .sheet(item: $comments) { target in
            CommentsPanel(target: target)
                .environmentObject(account)
                .presentationDetents([.fraction(0.72), .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.bg)
        }
    }

    /// Like, dislike or take it back: on the account (signed in only), shown at once and
    /// undone if YouTube refuses.
    private func rate(_ id: String, _ to: Rating) {
        guard account.signedIn else {
            withAnimation { toast = "Sign in to rate videos" }
            return
        }
        let before = ratings[id]
        ratings[id] = to == .removelike ? nil : to
        Task {
            do {
                try await Core.rate(try await account.token(), id: id, to)
            } catch {
                ratings[id] = before
                withAnimation { toast = error.localizedDescription }
            }
        }
    }

    private var pager: some View {
        // the width from the view's own frame: in landscape a vertical scroll view's
        // container reaches under the side safe areas, which would push the channel and
        // title off the left edge and the action rail off the right
        GeometryReader { geo in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, v in
                        ShortPage(
                            video: v, active: isActive(v), near: isNear(i), rating: ratings[v.id],
                            hasNext: i < items.count - 1,
                            onRate: { rate(v.id, $0) }, onComments: { comments = $0 },
                            onEnded: { playNext(after: i) }
                        )
                            .containerRelativeFrame(.vertical)
                            .frame(width: geo.size.width)
                            .id(v.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            // a scroll view draws under the status bar; the pages stay below it
            .clipped()
        }
        .onChange(of: current) { loadMoreIfNeeded() }
    }

    /// Settings > Shorts > Play next automatically: on to the next Short when one ends.
    private func playNext(after i: Int) {
        guard i + 1 < items.count else { return }
        withAnimation { current = items[i + 1].id }
    }

    /// Plays only on screen: not with the watch page over it or the app in the background.
    private func isActive(_ v: Video) -> Bool {
        v.id == current && scenePhase == .active && !model.expanded
    }

    /// The page on screen and its neighbours get their stream ready.
    private func isNear(_ i: Int) -> Bool {
        guard let c = items.firstIndex(where: { $0.id == current }) else { return i == 0 }
        return abs(i - c) <= 1
    }

    private func loadFirst() async {
        error = nil
        do {
            let feed = try await Core.shorts(nil)
            items = feed.videos
            continuation = feed.continuation
            current = items.first?.id
            if items.isEmpty { error = "No Shorts right now." }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMoreIfNeeded() {
        guard let i = items.firstIndex(where: { $0.id == current }), i >= items.count - 4, !loadingMore, let token = continuation else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let feed = try? await Core.shorts(token) else { return }
            let known = Set(items.map(\.id))
            items += feed.videos.filter { !known.contains($0.id) }
            continuation = feed.continuation
        }
    }
}

/// One Short: its picture, the cover until it plays, the channel and title over the
/// bottom, the action rail on the right (Like, Dislike, Comments, Share). Tap to pause or
/// play; hold to play faster (Settings > Gestures).
private struct ShortPage: View {
    let video: Video
    let active: Bool
    let near: Bool
    let rating: Rating?
    /// a Short after this one to go on to
    let hasNext: Bool
    let onRate: (Rating) -> Void
    let onComments: (CommentsTarget) -> Void
    /// it ended with "Play next automatically" on
    let onEnded: () -> Void
    @StateObject private var short = ShortPlayer()
    @EnvironmentObject private var account: Account
    /// compact in an iPhone's landscape, where the page is too low for the rail's column
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var tapIcon: String?
    @State private var holding = false
    @AppStorage(ShortsPrefs.autoAdvance) private var autoAdvance = false
    @AppStorage(FeedPrefs.hideComments) private var hideComments = false
    @AppStorage(GesturePrefs.holdForSpeed) private var holdForSpeed = true
    @AppStorage(GesturePrefs.holdSpeed) private var holdSpeed = GesturePrefs.defaultHoldSpeed
    @AppStorage(RYDPrefs.enabled) private var rydEnabled = true
    @AppStorage(RYDPrefs.shorts) private var rydShorts = true
    /// Return YouTube Dislike's votes (Settings > Shorts > "Dislikes on Shorts")
    @State private var votes: Votes?

    var body: some View {
        ZStack {
            Color.black
            ShortSurface(player: short.player)
            if !short.started {
                AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFit() } placeholder: { Color.black }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .allowsHitTesting(false)
            }
            if let error = short.error {
                Text(error).font(.system(size: 14)).foregroundStyle(.white).multilineTextAlignment(.center).padding(32)
            } else if active && !short.started {
                ProgressView().tint(.white).controlSize(.large)
            }
            if let tapIcon {
                Image(systemName: tapIcon)
                    .font(.system(size: 36))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(.black.opacity(0.4), in: Circle())
                    .transition(.scale.combined(with: .opacity))
            }
            if holding {
                HStack(spacing: 6) {
                    Text(PlayerSettingsSheet.speed(Float(holdSpeed))).font(.system(size: 14, weight: .semibold))
                    Image(systemName: "forward.fill").font(.system(size: 14))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(.black.opacity(0.65), in: Capsule())
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 52)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .allowsHitTesting(false)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .frame(height: 260)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            overlay
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        // Android's long press: faster while the finger stays down; moving lets the pager scroll
        .onLongPressGesture(minimumDuration: 0.5, maximumDistance: 12) {
            guard active, short.started, holdForSpeed else { return }
            withAnimation(.easeOut(duration: 0.15)) { holding = true }
            short.hold(holdSpeed)
        } onPressingChanged: { pressing in
            guard !pressing, holding else { return }
            withAnimation(.easeOut(duration: 0.15)) { holding = false }
            short.hold(nil)
        }
        .onAppear { short.attach(account) }
        .onChange(of: autoAdvance && hasNext, initial: true) { _, on in short.advances = on }
        .onReceive(short.ended) { onEnded() }
        .onChange(of: near, initial: true) { _, near in if near { short.prepare(video.id) } }
        .onChange(of: active, initial: true) { _, active in
            if active { short.play(video.id) } else { short.leave() }
            if !active && holding {
                holding = false
                short.hold(nil)
            }
        }
        .task(id: tapIcon) {
            guard tapIcon != nil else { return }
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation { tapIcon = nil }
        }
        .task(id: rydEnabled && rydShorts) {
            votes = rydEnabled && rydShorts ? await ReturnDislike.votes(video.id) : nil
        }
    }

    private var overlay: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Avatar(url: short.avatar, size: 34)
                    Text(short.channel.isEmpty ? " " : "@" + short.channel.replacingOccurrences(of: " ", with: ""))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .onTapGesture { ChannelRouter.shared.open(id: "", name: short.channel, avatar: short.avatar) }
                Text(short.title.isEmpty ? video.title : short.title)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14).padding(.bottom, 24)
            rail.padding(.trailing, 8).padding(.bottom, 28)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .shadow(color: .black.opacity(0.4), radius: 2)
    }

    /// Android's right action rail: round buttons with a label under each; in a row when
    /// the page is too low for the column (an iPhone in landscape).
    private var rail: some View {
        let layout = verticalSizeClass == .compact ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            let liked = rating == .like, disliked = rating == .dislike
            Button { onRate(liked ? .removelike : .like) } label: {
                RailButton(icon: "hand.thumbsup.fill", label: likesLabel(liked), active: liked)
            }
            Button { onRate(disliked ? .removelike : .dislike) } label: {
                RailButton(icon: "hand.thumbsdown.fill", label: ReturnDislike.label(votes, disliked: disliked) ?? "Dislike", active: disliked)
            }
            // Settings > Feed & content > Hide comments, as on Android
            if !hideComments {
                Button { onComments(CommentsTarget(id: video.id, token: short.commentsToken, count: short.commentCount)) } label: {
                    RailButton(icon: "text.bubble.fill", label: short.commentCount.isEmpty ? "Comments" : short.commentCount)
                }
            }
            ShareLink(item: URL(string: "https://youtube.com/shorts/\(video.id)")!) {
                RailButton(icon: "arrowshape.turn.up.right.fill", label: "Share")
            }
        }
        .buttonStyle(.plain)
    }

    /// YouTube's like count, else Return YouTube Dislike's (as on Android), else "Like".
    private func likesLabel(_ liked: Bool) -> String {
        if !short.likes.isEmpty { return short.likes }
        guard let votes, votes.likes >= 0 else { return "Like" }
        return ReturnDislike.compact(votes.likes + (liked ? 1 : 0))
    }

    private func toggle() {
        guard active, short.started else { return }
        withAnimation(.spring(duration: 0.25)) {
            if short.playing {
                short.pause()
                tapIcon = "pause.fill"
            } else {
                short.resume()
                tapIcon = "play.fill"
            }
        }
    }
}

/// A Short's own player: the HLS stream from `Core.playback`, looped (or, with "Play next
/// automatically", telling `ended` instead), in its original audio track (Settings >
/// Player > "Force original audio"; off, AVPlayer picks), reported to the watch history
/// like the main player.
@MainActor
final class ShortPlayer: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var title = ""
    @Published private(set) var channel = ""
    @Published private(set) var avatar = ""
    /// "20K", from the watch page
    @Published private(set) var likes = ""
    @Published private(set) var commentCount = ""
    private(set) var commentsToken: String?
    /// the first frames played: the cover can go
    @Published private(set) var started = false
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    /// at the end: go on to the next Short (`ended`) rather than loop
    var advances = false
    let ended = PassthroughSubject<Void, Never>()

    private var loaded: String?
    private var wantsPlay = false
    private var loading: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()
    private var history: HistoryReporter?
    private var timeObserver: Any?

    init() {
        player.actionAtItemEnd = .none
        #if DEBUG
        // silent test runs, like PlayerModel: `simctl spawn <device> defaults write <bundle id> STMuted -bool true`
        player.isMuted = UserDefaults.standard.bool(forKey: "STMuted")
        #endif
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.playing = status == .playing
                if status == .playing { self.started = true }
                let position = self.player.currentTime().seconds
                if status == .playing, let id = self.loaded {
                    let length = self.player.currentItem?.duration.seconds ?? 0
                    self.history?.begin(id, position: position, length: length.isFinite ? length : 0)
                }
                self.history?.tick(position, playing: status == .playing)
            }
            .store(in: &bag)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.history?.tick(time.seconds, playing: self.player.timeControlStatus == .playing)
            }
        }
        // loop: back to the start at the end; or on to the next Short
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                if self.advances && self.wantsPlay {
                    self.ended.send()
                    return
                }
                self.player.seek(to: .zero)
                self.history?.seeked(to: 0)
                if self.wantsPlay { self.player.play() }
            }
            .store(in: &bag)
    }

    deinit {
        loading?.cancel()
    }

    /// Gets the stream ready without playing it (the pages next to the one on screen).
    func prepare(_ id: String) {
        guard loaded != id else { return }
        loaded = id
        error = nil
        loading = Task {
            async let details = try? Core.watch(id)
            do {
                let p = try await Core.playback(id)
                guard !Task.isCancelled, let url = URL(string: p.hls_url) else { return }
                let asset = AVURLAsset(url: url)
                let item = AVPlayerItem(asset: asset)
                // the original audio track, chosen before playing, so a dub never starts;
                // without "Force original audio" AVPlayer's own pick (the device language's dub)
                let audio = await AudioChoice.selectOriginal(asset, item: item, hls: p.hls_url)
                if !PlayerPrefs.forceOriginal, let group = audio?.group { item.selectMediaOptionAutomatically(in: group) }
                guard !Task.isCancelled else { return }
                title = p.title
                channel = p.channel
                player.replaceCurrentItem(with: item)
                if wantsPlay { player.play() }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if let w = await details, !Task.isCancelled {
                avatar = w.avatar
                likes = w.likes
                commentCount = w.comment_count
                commentsToken = w.comments_token
                if channel.isEmpty { channel = w.channel }
            }
        }
    }

    /// Reports to this account's watch history from now on.
    func attach(_ account: Account) {
        if history == nil { history = HistoryReporter(account: account) }
    }

    /// The page came on screen: from the start, as YouTube does.
    func play(_ id: String) {
        wantsPlay = true
        prepare(id)
        player.seek(to: .zero)
        history?.seeked(to: 0)
        player.play()
    }

    /// The page left the screen: paused, and its last report sent.
    func leave() {
        pause()
        history?.finish(at: player.currentItem == nil ? nil : player.currentTime().seconds)
    }

    func resume() {
        wantsPlay = true
        player.play()
    }

    func pause() {
        wantsPlay = false
        player.pause()
    }

    /// Hold for speed: `speed` while held (playing, as on Android), back to 1x on `nil`.
    func hold(_ speed: Double?) {
        if let speed {
            wantsPlay = true
            player.rate = Float(speed)
        } else if wantsPlay {
            player.rate = 1
        }
    }
}

/// Android's `RailButton`: a 40 pt circle (white with a black icon when on), the label
/// under it; it pops when turned on.
private struct RailButton: View {
    let icon: String
    let label: String
    var active = false
    @State private var pop = 1.0

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(active ? .black : .white)
                .frame(width: 40, height: 40)
                .background(active ? Color.white : Color.black.opacity(0.3), in: Circle())
                .scaleEffect(pop)
            if !label.isEmpty {
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.white).lineLimit(1)
            }
        }
        .frame(minWidth: 48)
        .padding(3)
        .contentShape(Rectangle())
        .onChange(of: active) { _, on in
            guard on else { return }
            withAnimation(.easeOut(duration: 0.11)) { pop = 1.25 }
            withAnimation(.spring(duration: 0.35, bounce: 0.5).delay(0.11)) { pop = 1 }
        }
    }
}

/// The Short's picture, whole (letterboxed) on the page.
private struct ShortSurface: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
