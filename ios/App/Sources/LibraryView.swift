import SwiftUI

/// The You tab (Android `ui/screens/library/LibraryScreen.kt`): the account header, the
/// account's playlists in a row, then Watch later and Liked videos. Signed out, the
/// header and a sign-in prompt.
struct LibraryView: View {
    var openSearch: () -> Void
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var model: PlayerModel
    @State private var playlists: [Playlist]?
    @State private var history: [Video]?
    @State private var error: String?
    @State private var showAccount = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                MainTopBar(openSearch: openSearch)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        AccountHeader(info: account.info) { showAccount = true }.clearOfSideBar()
                        if account.signedIn {
                            signedIn
                        } else {
                            SignInPrompt(icon: "play.square.stack", title: "Your playlists", text: "Sign in to see Watch later, your liked videos and your playlists.")
                        }
                        DownloadsLink().clearOfSideBar()
                    }
                    .padding(.bottom, 24)
                }
                .refreshable { await load() }
                // the rows of pictures reach under a side status bar; the rows with
                // buttons ("View all", the links) stay clear of it
                .underSideBar()
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Playlist.self) { PlaylistView(playlist: $0) }
            // what was just watched shows when the tab comes back
            .onAppear { Task { await loadHistory() } }
        }
        .task(id: account.info?.name) {
            playlists = nil
            history = nil
            await load()
        }
        .sheet(isPresented: $showAccount) { AccountSheet() }
    }

    @ViewBuilder
    private var signedIn: some View {
        let own = (playlists ?? []).filter { $0.id != "WL" && $0.id != "LL" }
        historySection
        SectionHeader(title: "Playlists").clearOfSideBar()
        if let error, playlists == nil {
            Text(error).font(.system(size: 14)).foregroundStyle(Theme.text2).padding(.horizontal, 16).padding(.vertical, 12)
        } else if playlists == nil {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 8).fill(Theme.skeleton).frame(width: 160, height: 90)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area: keep its chips clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()
        } else if own.isEmpty {
            Text("Playlists you make or save will show up here.")
                .font(.system(size: 14)).foregroundStyle(Theme.text2).padding(.horizontal, 16).padding(.vertical, 12)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(own) { p in
                        NavigationLink(value: p) { PlaylistTile(playlist: p) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area: keep its chips clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()
        }
        Spacer().frame(height: 12)
        LibraryLink(icon: "clock.arrow.circlepath", label: "History", detail: nil) { HistoryView() }.clearOfSideBar()
        LibraryLink(icon: "clock", label: "Watch later", detail: count("WL")) { PlaylistView(playlist: system("WL", "Watch later")) }.clearOfSideBar()
        LibraryLink(icon: "hand.thumbsup", label: "Liked videos", detail: count("LL")) { PlaylistView(playlist: system("LL", "Liked videos")) }.clearOfSideBar()
    }

    /// Android's History section: the last 20 videos in a row, "View all" for the rest.
    @ViewBuilder
    private var historySection: some View {
        SectionHeader(title: "History") {
            NavigationLink { HistoryView() } label: {
                Text("View all").font(.labelLarge).foregroundStyle(Theme.link).padding(.horizontal, 8).padding(.vertical, 6)
            }
        }
        .clearOfSideBar()
        if let history, history.isEmpty {
            Text(UserDefaults.standard.object(forKey: HistoryReporter.settingKey) as? Bool ?? true
                 ? "Videos you watch will show up here." : "Watch history is paused.")
                .font(.system(size: 14)).foregroundStyle(Theme.text2).padding(.horizontal, 16).padding(.vertical, 12)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    if let history {
                        ForEach(history.prefix(20)) { v in
                            Button { model.open(v) } label: { HistoryTile(video: v) }.buttonStyle(.plain)
                        }
                    } else {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 8).fill(Theme.skeleton).frame(width: 160, height: 90)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area: keep its chips clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()
        }
        Spacer().frame(height: 8)
    }

    private func loadHistory() async {
        guard account.signedIn, let token = try? await account.token() else { return }
        if let feed = try? await Core.history(token) { history = feed.videos }
    }

    private func count(_ id: String) -> String? {
        playlists?.first { $0.id == id }.map(\.count).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Watch later and Liked videos open even when the list didn't name them.
    private func system(_ id: String, _ title: String) -> Playlist {
        playlists?.first { $0.id == id } ?? Playlist(id: id, title: title, thumbnail: "", count: "")
    }

    private func load() async {
        guard account.signedIn else { return }
        error = nil
        async let h: Void = loadHistory()
        do {
            playlists = try await Core.playlists(try await account.token())
        } catch {
            self.error = error.localizedDescription
        }
        await h
    }
}

/// The account at the top of the You tab: avatar, name and handle, or a sign-in line.
struct AccountHeader: View {
    let info: AccountInfo?
    var onTap: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            if let info {
                Avatar(url: info.avatar ?? "", size: 64)
            } else {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 36))
                    .foregroundStyle(Theme.text2)
                    .frame(width: 64, height: 64)
                    .background(Theme.chip, in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(info?.name ?? "You're not signed in")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(info.map { [$0.handle, "Manage account"].compactMap { $0 }.joined(separator: " · ") } ?? "Sign in to see your feed and playlists ›")
                    .font(.bodySmall)
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityIdentifier("accountHeader")
    }
}

/// `SectionHeader`: a title on the left, and an action on the right ("View all").
struct SectionHeader<Action: View>: View {
    let title: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack {
            Text(title).font(.titleLarge).foregroundStyle(Theme.text)
            Spacer()
            action()
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.top, 16).padding(.bottom, 8)
    }
}

extension SectionHeader where Action == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// `LibraryLink`: icon, label and a detail on the right, opening its page.
private struct LibraryLink<Destination: View>: View {
    let icon: String
    let label: String
    let detail: String?
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 24) {
                Image(systemName: icon).font(.system(size: 20)).frame(width: 24)
                Text(label).font(.system(size: 16)).frame(maxWidth: .infinity, alignment: .leading)
                if let detail { Text(detail).font(.bodySmall).foregroundStyle(Theme.text2) }
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The You tab's Downloads row, under Liked videos (Android: "N files"); signed out too.
private struct DownloadsLink: View {
    @ObservedObject private var store = DownloadStore.shared

    var body: some View {
        let n = store.items.count
        LibraryLink(icon: "arrow.down.to.line", label: "Downloads", detail: n > 0 ? "\(n) \(n == 1 ? "file" : "files")" : nil) { DownloadsView() }
            .accessibilityIdentifier("downloadsLink")
    }
}

/// A video in the You tab's History row (Android: 160 dp wide, thumbnail, title, channel).
private struct HistoryTile: View {
    let video: Video

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton } }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if !video.length.isEmpty {
                        Text(video.length)
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .padding(.bottom, 4)
            Text(video.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
            Text(video.channel).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
        }
        .frame(width: 160, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The account's whole watch history, more as you scroll; ⋮ removes a video from it.
struct HistoryView: View {
    @EnvironmentObject private var account: Account
    @StateObject private var list = SignedInList(next: Core.historyMore)
    @State private var toast: String?

    var body: some View {
        VStack(spacing: 0) {
            BackTopBar(title: "History")
            VideoFeed(list: list, empty: "Videos you watch will show up here.",
                      removal: CardRemoval(label: "Remove from watch history", icon: "trash", action: remove))
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .toast($toast)
        .task { await list.load(account) { try await Core.history($0) } }
    }

    /// Takes the video out of the list at once, and puts it back if YouTube says no.
    private func remove(_ video: Video) {
        guard let at = list.take(video) else { return }
        Task {
            do {
                try await Core.removeFromHistory(try await account.token(), id: video.id)
                withAnimation { toast = "Removed from watch history" }
            } catch {
                list.put(video, at: at)
                withAnimation { toast = "Couldn't remove it from watch history: \(error.localizedDescription)" }
            }
        }
    }
}

/// A playlist in the You tab's row: its thumbnail, title and size.
private struct PlaylistTile: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PlaylistThumb(url: playlist.thumbnail, count: playlist.count)
            Text(playlist.title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.top, 6)
            if !playlist.count.isEmpty {
                Text(playlist.count).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
            }
        }
        .frame(width: 160, alignment: .leading)
    }
}

/// `PlaylistThumb`: YouTube's stacked look and the video-count badge.
struct PlaylistThumb: View {
    let url: String
    let count: String

    /// "12 videos" -> "12"
    private var number: String { count.split(separator: " ").first.map(String.init) ?? "" }

    var body: some View {
        VStack(spacing: 2) {
            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                .fill(Theme.text.opacity(0.25))
                .frame(height: 3)
                .padding(.horizontal, 10)
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { AsyncImage(url: URL(string: url)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton } }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 2) {
                        Image(systemName: "list.bullet").font(.system(size: 11, weight: .semibold))
                        if !number.isEmpty, number.first?.isNumber == true { Text(number).font(.system(size: 12, weight: .medium)) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .padding(6)
                }
        }
    }
}

/// `BackTopBar`: back arrow, title and subtitle, and the page's own buttons on the right.
struct BackTopBar<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 4) {
            Button { dismiss() } label: {
                Image(systemName: "arrow.left").font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 48, height: 48)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.titleLarge).foregroundStyle(Theme.text).lineLimit(1)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1) }
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 4)
        .frame(height: 56)
    }
}

extension BackTopBar where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

/// A playlist's videos as the account sees it (Watch later and Liked videos too); signed
/// out, a channel's public playlist. Watch later's ⋮ has YouTube's "Remove watched videos".
struct PlaylistView: View {
    let playlist: Playlist
    @EnvironmentObject private var account: Account
    @StateObject private var list = SignedInList()
    @State private var page: PlaylistPage?
    /// the size after "Remove watched videos" (YouTube's count is from before)
    @State private var count: String?
    @State private var watched: [Video] = []
    @State private var confirmWatched = false
    @State private var busy = false
    @State private var toast: String?

    private var title: String { page?.title.isEmpty == false ? page!.title : playlist.title }

    var body: some View {
        VStack(spacing: 0) {
            BackTopBar(title: title,
                       subtitle: [page?.owner ?? "", count ?? page?.count ?? playlist.count].filter { !$0.isEmpty }.joined(separator: " • ")) {
                if playlist.id == "WL" {
                    Menu {
                        Button { Task { await findWatched() } } label: { Label("Remove watched videos", systemImage: "eye.slash") }
                    } label: {
                        Group {
                            if busy {
                                ProgressView()
                            } else {
                                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 18))
                            }
                        }
                        .foregroundStyle(Theme.text)
                        .frame(width: 48, height: 48)
                    }
                    .disabled(busy || list.videos == nil)
                    .accessibilityIdentifier("playlistMenu")
                }
            }
            VideoFeed(list: list, empty: "This playlist has no videos.")
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .toast($toast)
        .confirmationDialog(watched.count == 1 ? "Remove 1 watched video?" : "Remove \(watched.count) watched videos?",
                            isPresented: $confirmWatched, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { removeWatched() }
        } message: {
            Text("They'll be removed from \(title) on your YouTube account.")
        }
        .task {
            // signed out, a channel's (public) playlist from the channel page
            guard account.signedIn else {
                return await list.loadPublic {
                    let p = try await Core.publicPlaylist(playlist.id)
                    page = p
                    count = nil
                    return Feed(videos: p.videos, continuation: p.continuation)
                }
            }
            await list.load(account) { token in
                let p = try await Core.playlist(token, id: playlist.id)
                page = p
                count = nil
                return Feed(videos: p.videos, continuation: p.continuation)
            }
        }
    }
}

extension PlaylistView {
    /// Like YouTube's "Remove watched videos": loads the whole list (not only the pages
    /// shown), then asks about the videos the account has watched (a red bar or "Watched").
    fileprivate func findWatched() async {
        busy = true
        defer { busy = false }
        guard await list.loadAll() else {
            withAnimation { toast = "Couldn't load all of \(title)" }
            return
        }
        watched = (list.videos ?? []).filter { ($0.progress ?? 0) > 0 }
        if watched.isEmpty {
            withAnimation { toast = "No watched videos in \(title)" }
        } else {
            confirmWatched = true
        }
    }

    /// Takes them out of the list at once, and puts them back if YouTube says no.
    fileprivate func removeWatched() {
        let ids = watched.map(\.id)
        guard !ids.isEmpty, let before = list.videos else { return }
        let gone = Set(ids)
        let countBefore = count
        withAnimation { list.videos = before.filter { !gone.contains($0.id) } }
        count = Self.videos(list.videos?.count ?? 0)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Core.removeFromPlaylist(try await account.token(), playlist: playlist.id, ids: ids)
                withAnimation { toast = ids.count == 1 ? "Removed 1 watched video" : "Removed \(ids.count) watched videos" }
            } catch {
                withAnimation { list.videos = before }
                count = countBefore
                withAnimation { toast = "Couldn't remove the watched videos: \(error.localizedDescription)" }
                // past 50 the removal goes in several requests: some may have gone through
                if ids.count > 50 { await list.reload() }
            }
        }
    }

    private static func videos(_ n: Int) -> String { n == 1 ? "1 video" : "\(n) videos" }
}

/// A signed-in list of videos that loads more as it nears its end.
@MainActor
final class SignedInList: ObservableObject {
    @Published var videos: [Video]?
    /// the subscriptions feed's shelves above `videos` (Most relevant, Shorts)
    @Published var relevant: [Video] = []
    @Published var shorts: [Video] = []
    @Published var error: String?
    private var continuation: String?
    private var loadingMore = false
    private var first: ((String) async throws -> Feed)?
    /// loads the page after a continuation (the history keeps its videos removable)
    private let next: (String, String) async throws -> Feed
    private weak var account: Account?
    /// a public list loaded signed out (`loadPublic`): no token, the WEB client's pages
    private var publicFirst: (() async throws -> Feed)?

    init(next: @escaping (String, String) async throws -> Feed = { try await Core.more($0, continuation: $1) }) {
        self.next = next
    }

    func load(_ account: Account, force: Bool = false, _ first: @escaping (String) async throws -> Feed) async {
        self.account = account
        self.first = first
        publicFirst = nil
        guard force || videos == nil else { return }
        error = nil
        do {
            let feed = try await first(try await account.token())
            videos = feed.videos
            relevant = feed.relevant ?? []
            shorts = feed.shorts ?? []
            continuation = feed.continuation
        } catch {
            if videos == nil { self.error = error.localizedDescription }
        }
    }

    /// A public list, signed out (a channel's playlist): its pages come without a token.
    func loadPublic(force: Bool = false, _ first: @escaping () async throws -> Feed) async {
        publicFirst = first
        guard force || videos == nil else { return }
        error = nil
        do {
            let feed = try await first()
            videos = feed.videos
            continuation = feed.continuation
        } catch {
            if videos == nil { self.error = error.localizedDescription }
        }
    }

    /// The page after a continuation, as the account or, for a public list, signed out.
    private func page(after token: String) async throws -> Feed {
        if publicFirst != nil { return try await Core.publicPlaylistMore(token) }
        guard let account else { throw CoreError(message: "Not signed in") }
        return try await next(try await account.token(), token)
    }

    func reload() async {
        if let publicFirst { return await loadPublic(force: true, publicFirst) }
        guard let account, let first else { return }
        await load(account, force: true, first)
    }

    func reset() {
        videos = nil
        relevant = []
        shorts = []
        error = nil
        continuation = nil
    }

    func more(after v: Video) {
        guard let videos, account != nil || publicFirst != nil, let continuation, !loadingMore,
              let i = videos.firstIndex(of: v), i >= videos.count - 4 else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let feed = try? await page(after: continuation) else { return }
            append(feed)
        }
    }

    private func append(_ feed: Feed) {
        let known = Set((videos ?? []).map(\.id))
        videos = (videos ?? []) + feed.videos.filter { !known.contains($0.id) }
        continuation = feed.continuation
    }

    /// Loads every page that's left; false when one didn't load.
    func loadAll() async -> Bool {
        guard account != nil || publicFirst != nil, videos != nil else { return false }
        while loadingMore { try? await Task.sleep(for: .milliseconds(100)) }
        loadingMore = true
        defer { loadingMore = false }
        // a continuation that comes back again would never end
        var seen = Set<String>()
        while let token = continuation, seen.insert(token).inserted {
            guard let feed = try? await page(after: token) else { return false }
            append(feed)
        }
        return true
    }

    /// Takes a video out of the list; where it was, to put it back.
    func take(_ video: Video) -> Int? {
        guard let i = videos?.firstIndex(where: { $0.id == video.id }) else { return nil }
        _ = withAnimation { videos?.remove(at: i) }
        return i
    }

    /// Puts a video `take` took back where it was.
    func put(_ video: Video, at i: Int) {
        guard var list = videos, !list.contains(where: { $0.id == video.id }) else { return }
        list.insert(video, at: min(i, list.count))
        withAnimation { videos = list }
    }
}

/// The cards of a `SignedInList`, with the skeleton, error and empty states.
struct VideoFeed: View {
    @ObservedObject var list: SignedInList
    let empty: String
    /// the Feed & content filters (Home and Subscriptions; not history or playlists)
    var filtering = Filtering.off
    /// the list's own "remove" item in each card's ⋮
    var removal: CardRemoval?

    private var filters = FeedFilters()

    var body: some View {
        ScrollView {
            if let videos = list.videos {
                // the subscriptions feed: YouTube's picks and the Shorts in rows, then the
                // latest videos (the picks come in no date order, so they don't lead the list)
                let relevant = filters.apply(list.relevant, filtering)
                let shorts = filters.hideShorts && filtering != .off ? [] : filters.apply(list.shorts, filtering)
                let shelves = !relevant.isEmpty || !shorts.isEmpty
                if videos.isEmpty && !shelves {
                    ContentUnavailableView(empty, systemImage: "play.rectangle")
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !relevant.isEmpty { FeedShelf(title: "Most relevant", videos: relevant) }
                        if !shorts.isEmpty { FeedShelf(title: "Shorts", videos: shorts, shorts: true) }
                        if shelves && !videos.isEmpty { FeedShelfTitle(title: "Latest") }
                        VideoGrid(videos: videos, filtering: filtering, onAppear: { list.more(after: $0) }, removal: removal)
                    }
                }
            } else if let error = list.error {
                ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
            }
        }
        .refreshable { await list.reload() }
        .underSideBar()
    }
}

/// A heading over a row of videos or a list (the channel page's shelf headings).
struct FeedShelfTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(Theme.text)
            .lineLimit(1)
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
            .clearOfSideBar()
    }
}

/// A heading and a row of videos to swipe through, as a channel page's shelves.
struct FeedShelf: View {
    let title: String
    let videos: [Video]
    var shorts = false
    @Environment(\.openVideo) private var openVideo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FeedShelfTitle(title: title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(videos) { v in
                        Button { openVideo(v) } label: {
                            if shorts { ShortTile(video: v).frame(width: 150) } else { ShelfVideo(video: v) }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area: keep its cards clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()
        }
    }
}

/// A short message at the bottom of a page that goes away by itself (the Shorts tab's look).
private struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    Text(message)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.chipSelectedText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.chipSelected, in: Capsule())
                        .padding(.horizontal, 24).padding(.bottom, 24)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("toast")
                }
            }
            .task(id: message) {
                guard message != nil else { return }
                try? await Task.sleep(for: .seconds(3))
                withAnimation { message = nil }
            }
    }
}

private extension View {
    func toast(_ message: Binding<String?>) -> some View { modifier(ToastModifier(message: message)) }
}
