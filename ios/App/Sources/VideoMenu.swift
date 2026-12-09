import SwiftUI
import UIKit

// MARK: the menu

/// What the video menu hands to the rest of the app, set with
/// `.environment(\.videoMenuActions, ...)` above the cards. Each item shows only when its
/// action is set, so these stay hidden until the player has them; "Go to channel" opens
/// the channel page (`ChannelRouter`) unless a list sets it to nil.
/// Equal when `id` is: SwiftUI can't compare closures, so without it RootView's value counted
/// as new on each redraw (four a second while a video plays) and open ⋮ menus flickered.
/// Whoever changes the actions gives them a new `id`.
struct VideoMenuActions: Equatable {
    var id = "default"
    /// Android's "Play next in queue" and "Add to queue": set them only while something
    /// plays (Android shows them then); the action also toasts "Playing next" / "Added to queue"
    var playNext: ((Video) -> Void)?
    var addToQueue: ((Video) -> Void)?
    /// Android's "Play as audio": opens the video with the player in audio-only mode
    var playAsAudio: ((Video) -> Void)?
    /// Android's "Go to channel" (`video.channel_id`, or the name when a card has no id):
    /// the channel page
    var openChannel: ((Video) -> Void)? = { video in MainActor.assumeIsolated { ChannelRouter.shared.open(video) } }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

private struct VideoMenuActionsKey: EnvironmentKey {
    static let defaultValue = VideoMenuActions()
}

extension EnvironmentValues {
    var videoMenuActions: VideoMenuActions {
        get { self[VideoMenuActionsKey.self] }
        set { self[VideoMenuActionsKey.self] = newValue }
    }
}

/// The items of a video card's ⋮ menu (Android `VideoMenuSheet`), in Android's order and
/// words. Signed out, the account's items (Watch later, playlists) are left out.
struct VideoMenuItems: View {
    let video: Video
    /// the list's own "remove" item, first (History: "Remove from watch history")
    var removal: CardRemoval?
    /// opens "Save video to..."
    var saveToPlaylist: () -> Void
    /// opens the download sheet
    var download: () -> Void
    @EnvironmentObject private var account: Account
    @Environment(\.videoMenuActions) private var actions
    @AppStorage(FeedPrefs.blockedChannels) private var blocked = ""

    var body: some View {
        if let removal {
            Button(role: .destructive) { removal.action(video) } label: { Label(removal.label, systemImage: removal.icon) }
        }
        // the player's items (PlayerModel: a queue and audio-only playback), when wired up
        if let playNext = actions.playNext {
            Button { playNext(video) } label: { Label("Play next in queue", systemImage: "text.line.first.and.arrowtriangle.forward") }
        }
        if let addToQueue = actions.addToQueue {
            Button { addToQueue(video) } label: { Label("Add to queue", systemImage: "text.append") }
        }
        if let playAsAudio = actions.playAsAudio {
            Button { playAsAudio(video) } label: { Label("Play as audio", systemImage: "headphones") }
        }
        if account.signedIn {
            Button { toggleWatchLater() } label: { Label("Save to Watch later", systemImage: "clock") }
            Button(action: saveToPlaylist) { Label("Save to playlist", systemImage: "text.badge.plus") }
        }
        if !video.is_live {
            Button(action: download) { Label("Download", systemImage: "arrow.down.to.line") }
        }
        ShareLink(item: URL(string: "https://youtu.be/\(video.id)")!) { Label("Share", systemImage: "arrowshape.turn.up.right") }
        if !video.channel.isEmpty {
            // the channel page (found by name when the card has no channel id)
            if let openChannel = actions.openChannel {
                Button { openChannel(video) } label: { Label("Go to channel", systemImage: "person.crop.square") }
            }
            // its videos leave the feeds
            Button { block() } label: { Label("Don't recommend channel", systemImage: "nosign") }
        }
    }

    /// Saves to the account's Watch later, or takes it out when it is there already.
    private func toggleWatchLater() {
        Task {
            do {
                let saved = try await Core.toggleWatchLater(try await account.token(), id: video.id)
                Toast.show(saved ? "Saved to Watch later" : "Removed from Watch later")
            } catch {
                Toast.show(error.localizedDescription)
            }
        }
    }

    private func block() {
        var list: [BlockedChannel] = FeedPrefs.decode(blocked)
        guard !list.contains(where: { $0.matches(video) }) else { return }
        list.append(BlockedChannel(id: video.channel_id, name: video.channel))
        blocked = FeedPrefs.encode(list)
        Toast.show("\(video.channel) is blocked. Unblock it in Settings › Feed & content.")
    }
}

// MARK: Save video to...

/// "Save video to..." (Android `SaveToPlaylistSheet`), on the account: its playlists with a
/// check on those that hold the video (tap to add or take out), then "New playlist".
struct SaveToPlaylistSheet: View {
    let video: Video
    @EnvironmentObject private var account: Account
    @State private var rows: [Row]?
    @State private var error: String?
    /// YouTube said which playlists hold the video (else every box starts empty)
    @State private var known = true
    @State private var busy: Set<String> = []
    @State private var naming = false
    /// creating playlists needs a call YouTube allows the TV sign-in (it doesn't yet)
    private static let canCreate = false
    @State private var name = ""

    struct Row: Identifiable, Hashable {
        let id: String
        var title: String
        var count: String
        var contains: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Save video to...").font(.titleLarge).foregroundStyle(Theme.text)
                .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 8)
            if let rows {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            Button { toggle(row) } label: { line(row) }
                                .buttonStyle(.plain)
                                .disabled(busy.contains(row.id))
                        }
                        // "New playlist" is hidden: YouTube answers the TV sign-in's
                        // playlist/create with HTTP 400 "Precondition check failed"
                        if Self.canCreate {
                            Button { name = ""; naming = true } label: {
                                HStack(spacing: 20) {
                                    Image(systemName: "plus").font(.system(size: 20)).frame(width: 24)
                                    Text("New playlist").font(.system(size: 16))
                                    Spacer()
                                }
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 20).padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("newPlaylist")
                        }
                        if !known {
                            Text("YouTube didn't say which playlists already have this video.")
                                .font(.bodySmall).foregroundStyle(Theme.text2)
                                .padding(.horizontal, 20).padding(.top, 4)
                        }
                    }
                    .padding(.bottom, 12)
                }
            } else if let error {
                VStack(spacing: 12) {
                    Text(error).font(.system(size: 14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                    Button("Retry") { Task { await load() } }.font(.labelLarge).foregroundStyle(Theme.link)
                }
                .frame(maxWidth: .infinity).padding(24)
                Spacer(minLength: 0)
            } else {
                ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(32)
                Spacer(minLength: 0)
            }
        }
        .background(Theme.bg)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Create") { create(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func line(_ row: Row) -> some View {
        HStack(spacing: 20) {
            Image(systemName: row.contains ? "checkmark.square.fill" : "square")
                .font(.system(size: 20))
                .foregroundStyle(row.contains ? Theme.accent : Theme.text2)
                .frame(width: 24)
            Text(row.title).font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if busy.contains(row.id) {
                ProgressView().controlSize(.small).tint(Theme.text2)
            } else if !row.count.isEmpty {
                Text(row.count).font(.bodySmall).foregroundStyle(Theme.text2)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    /// The save dialog's list (with the checks) and the playlists (with their sizes) at once;
    /// the playlists alone when YouTube sends the TV client no save dialog. Not Liked videos.
    private func load() async {
        error = nil
        do {
            let token = try await account.token()
            async let options = try? Core.saveOptions(token, id: video.id)
            async let lists = try? Core.playlists(token)
            let (o, l) = await (options, lists)
            var byId: [String: Playlist] = [:]
            for p in l ?? [] where byId[p.id] == nil { byId[p.id] = p }
            if let o, !o.isEmpty {
                known = true
                rows = o.filter { $0.id != "LL" }.map {
                    Row(id: $0.id, title: $0.title.isEmpty ? byId[$0.id]?.title ?? $0.id : $0.title, count: byId[$0.id]?.count ?? "", contains: $0.contains)
                }
            } else if let l {
                known = false
                rows = l.filter { $0.id != "LL" }.map { Row(id: $0.id, title: $0.title, count: $0.count, contains: false) }
            } else {
                error = "Couldn't load your playlists"
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Adds or takes out at once, and puts it back if YouTube refuses.
    private func toggle(_ row: Row) {
        guard let i = rows?.firstIndex(where: { $0.id == row.id }) else { return }
        let add = !row.contains
        rows?[i].contains = add
        busy.insert(row.id)
        Task {
            defer { busy.remove(row.id) }
            do {
                let token = try await account.token()
                if add {
                    try await Core.addToPlaylist(token, playlist: row.id, id: video.id)
                } else {
                    try await Core.removeFromPlaylist(token, playlist: row.id, ids: [video.id])
                }
                Toast.show(add ? "Saved to \(row.title)" : "Removed from \(row.title)")
            } catch {
                if let j = rows?.firstIndex(where: { $0.id == row.id }) { rows?[j].contains = !add }
                Toast.show(error.localizedDescription)
            }
        }
    }

    private func create(_ title: String) {
        guard !title.isEmpty else { return }
        Task {
            do {
                let id = try await Core.createPlaylist(try await account.token(), title: title, id: video.id)
                rows = (rows ?? []) + [Row(id: id, title: title, count: "", contains: true)]
                Toast.show("Saved to \(title)")
            } catch {
                Toast.show(error.localizedDescription)
            }
        }
    }
}

// MARK: toasts

/// Android's toast: a short message in a capsule above the bottom navigation, over
/// everything (sheets too), gone after a few seconds. It lives in a small window of its
/// own the size of the capsule, so the screen around it stays usable.
@MainActor
enum Toast {
    private static var window: UIWindow?
    private static var hiding: Task<Void, Never>?

    static func show(_ text: String) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              let main = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first
        else { return }
        hiding?.cancel()
        window?.isHidden = true

        let host = UIHostingController(rootView: ToastView(text: text))
        host.view.backgroundColor = .clear
        let bounds = main.bounds
        let size = host.sizeThatFits(in: CGSize(width: min(bounds.width - 32, 560), height: .greatestFiniteMagnitude))
        // above the bottom navigation and the mini player
        let bottom = main.safeAreaInsets.bottom + 128
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false
        w.rootViewController = host
        w.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height - bottom - size.height, width: size.width, height: size.height)
        w.alpha = 0
        w.isHidden = false
        UIView.animate(withDuration: 0.2) { w.alpha = 1 }
        window = w
        hiding = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.2, animations: { w.alpha = 0 }) { _ in
                w.isHidden = true
                if window === w { window = nil }
            }
        }
    }
}

/// The Shorts page's toast: inverted chip colours, 14pt medium.
private struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.chipSelectedText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(Theme.chipSelected, in: Capsule())
            .accessibilityIdentifier("toast")
    }
}
