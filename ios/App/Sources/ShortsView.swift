import AVFoundation
import Combine
import SwiftUI

/// The Shorts tab (Android `ui/screens/shorts/ShortsScreen.kt`): a full-screen vertical
/// pager. Each Short plays looped on its own player, only while it is the page on
/// screen; the feed goes on from YouTube's Shorts sequence as the end nears. The main
/// player pauses while Shorts are open.
struct ShortsView: View {
    var openSearch: () -> Void
    @EnvironmentObject private var model: PlayerModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var items: [Video] = []
    @State private var continuation: String?
    @State private var current: String?
    @State private var error: String?
    @State private var loadingMore = false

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
                Text("Shorts").font(.titleLarge).foregroundStyle(.white).padding(.leading, 12)
                Spacer()
                Button(action: openSearch) {
                    Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.white).frame(width: 48, height: 48)
                }
            }
            .padding(4)
            .shadow(color: .black.opacity(0.5), radius: 3)
        }
        .background(Color.black.ignoresSafeArea(edges: .top))
        .onAppear { model.player.pause() }
        .task { if items.isEmpty { await loadFirst() } }
    }

    private var pager: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, v in
                    ShortPage(video: v, active: isActive(v), near: isNear(i))
                        .containerRelativeFrame([.horizontal, .vertical])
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
        .onChange(of: current) { loadMoreIfNeeded() }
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
/// bottom, Share on the right. Tap to pause or play.
private struct ShortPage: View {
    let video: Video
    let active: Bool
    let near: Bool
    @StateObject private var short = ShortPlayer()
    @State private var tapIcon: String?

    var body: some View {
        ZStack {
            Color.black
            ShortSurface(player: short.player)
            if !short.started {
                AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Color.black }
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
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .frame(height: 260)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
            overlay
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .onChange(of: near, initial: true) { _, near in if near { short.prepare(video.id) } }
        .onChange(of: active, initial: true) { _, active in
            if active { short.play(video.id) } else { short.pause() }
        }
        .task(id: tapIcon) {
            guard tapIcon != nil else { return }
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation { tapIcon = nil }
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
                Text(short.title.isEmpty ? video.title : short.title)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14).padding(.bottom, 24)
            ShareLink(item: URL(string: "https://youtube.com/shorts/\(video.id)")!) {
                VStack(spacing: 4) {
                    Image(systemName: "arrowshape.turn.up.right.fill").font(.system(size: 26))
                    Text("Share").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(width: 56)
            }
            .padding(.trailing, 8).padding(.bottom, 28)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .shadow(color: .black.opacity(0.4), radius: 2)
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

/// A Short's own player: the HLS stream from `Core.playback`, looped.
@MainActor
final class ShortPlayer: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var title = ""
    @Published private(set) var channel = ""
    @Published private(set) var avatar = ""
    /// the first frames played: the cover can go
    @Published private(set) var started = false
    @Published private(set) var playing = false
    @Published private(set) var error: String?

    private var loaded: String?
    private var wantsPlay = false
    private var loading: Task<Void, Never>?
    private var bag = Set<AnyCancellable>()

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
            }
            .store(in: &bag)
        // loop: back to the start at the end
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.player.seek(to: .zero)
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
                title = p.title
                channel = p.channel
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
                if wantsPlay { player.play() }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if let w = await details, !Task.isCancelled {
                avatar = w.avatar
                if channel.isEmpty { channel = w.channel }
            }
        }
    }

    /// The page came on screen: from the start, as YouTube does.
    func play(_ id: String) {
        wantsPlay = true
        prepare(id)
        player.seek(to: .zero)
        player.play()
    }

    func resume() {
        wantsPlay = true
        player.play()
    }

    func pause() {
        wantsPlay = false
        player.pause()
    }
}

/// The Short's picture, filling the page.
private struct ShortSurface: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let v = LayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspectFill
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ v: LayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
