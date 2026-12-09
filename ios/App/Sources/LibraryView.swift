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

/// The account's whole watch history, more as you scroll.
struct HistoryView: View {
    @EnvironmentObject private var account: Account
    @StateObject private var list = SignedInList()

    var body: some View {
        VStack(spacing: 0) {
            BackTopBar(title: "History")
            VideoFeed(list: list, empty: "Videos you watch will show up here.")
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .task { await list.load(account) { try await Core.history($0) } }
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

/// `BackTopBar`: back arrow, title and subtitle.
struct BackTopBar: View {
    let title: String
    var subtitle: String?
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
        }
        .padding(.horizontal, 4)
        .frame(height: 56)
    }
}

/// A playlist's videos as the account sees it (Watch later and Liked videos too).
struct PlaylistView: View {
    let playlist: Playlist
    @EnvironmentObject private var account: Account
    @StateObject private var list = SignedInList()
    @State private var page: PlaylistPage?

    var body: some View {
        VStack(spacing: 0) {
            BackTopBar(title: page?.title.isEmpty == false ? page!.title : playlist.title,
                       subtitle: [page?.owner ?? "", page?.count ?? playlist.count].filter { !$0.isEmpty }.joined(separator: " • "))
            VideoFeed(list: list, empty: "This playlist has no videos.")
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await list.load(account) { token in
                let p = try await Core.playlist(token, id: playlist.id)
                page = p
                return Feed(videos: p.videos, continuation: p.continuation)
            }
        }
    }
}

/// A signed-in list of videos that loads more as it nears its end.
@MainActor
final class SignedInList: ObservableObject {
    @Published var videos: [Video]?
    @Published var error: String?
    private var continuation: String?
    private var loadingMore = false
    private var first: ((String) async throws -> Feed)?
    private weak var account: Account?

    func load(_ account: Account, force: Bool = false, _ first: @escaping (String) async throws -> Feed) async {
        self.account = account
        self.first = first
        guard force || videos == nil else { return }
        error = nil
        do {
            let feed = try await first(try await account.token())
            videos = feed.videos
            continuation = feed.continuation
        } catch {
            if videos == nil { self.error = error.localizedDescription }
        }
    }

    func reload() async {
        guard let account, let first else { return }
        await load(account, force: true, first)
    }

    func reset() {
        videos = nil
        error = nil
        continuation = nil
    }

    func more(after v: Video) {
        guard let videos, let account, let continuation, !loadingMore,
              let i = videos.firstIndex(of: v), i >= videos.count - 4 else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let feed = try? await Core.more(try await account.token(), continuation: continuation) else { return }
            let known = Set(videos.map(\.id))
            self.videos = (self.videos ?? []) + feed.videos.filter { !known.contains($0.id) }
            self.continuation = feed.continuation
        }
    }
}

/// The cards of a `SignedInList`, with the skeleton, error and empty states.
struct VideoFeed: View {
    @ObservedObject var list: SignedInList
    let empty: String
    /// the Feed & content filters (Home and Subscriptions; not history or playlists)
    var filtering = Filtering.off
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        ScrollView {
            if let videos = list.videos {
                if videos.isEmpty {
                    ContentUnavailableView(empty, systemImage: "play.rectangle")
                } else {
                    VideoGrid(videos: videos, filtering: filtering) { list.more(after: $0) }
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
