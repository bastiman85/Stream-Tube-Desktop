import SwiftUI
import UIKit

// MARK: opening a channel

/// A channel to show: its id (empty: looked up by `name`, as for a Short), and what is
/// known of it before its page loads.
struct ChannelTarget: Hashable, Identifiable {
    var id: String
    var name: String
    var avatar = ""
}

/// Opens channel pages (Android's `actions.openChannel`) from anywhere: a card's avatar,
/// "Go to channel", the watch page's channel row, a Short's channel name. The first opens
/// over the tab's content (`channelPage(closeOn:)`), later ones go on its own navigation
/// stack, so back goes channel by channel and then closes it, like Android's back.
@MainActor
final class ChannelRouter: ObservableObject {
    static let shared = ChannelRouter()

    @Published private(set) var root: ChannelTarget?
    @Published var path = NavigationPath()
    /// counts the opens, for the watch page to step aside each time
    @Published private(set) var opened = 0
    /// the channel on screen (none while a playlist is over it): opening it again stays
    fileprivate var showing: ChannelTarget?

    func open(_ video: Video) {
        open(id: video.channel_id, name: video.channel, avatar: video.avatar)
    }

    func open(id: String, name: String = "", avatar: String = "") {
        guard !id.isEmpty || !name.isEmpty else { return }
        opened += 1
        let target = ChannelTarget(id: id, name: name, avatar: avatar)
        if root == nil {
            withAnimation(.easeOut(duration: 0.25)) { root = target }
        } else if let showing, id.isEmpty ? name.caseInsensitiveCompare(showing.name) == .orderedSame : id == showing.id {
            return
        } else {
            path.append(target)
        }
    }

    /// Back: the channel before, or out of the channel pages.
    func back() {
        if path.isEmpty { close() } else { path.removeLast() }
    }

    func close() {
        guard root != nil else { return }
        showing = nil
        withAnimation(.easeOut(duration: 0.25)) { root = nil }
        path = NavigationPath()
    }
}

extension View {
    /// Shows the channel pages `ChannelRouter` opens over this view (the tab's content, so
    /// the mini player and the bottom navigation stay), and closes them when `value`
    /// changes (another tab).
    func channelPage<V: Equatable>(closeOn value: V) -> some View {
        modifier(ChannelPresenter(value: value))
    }
}

private struct ChannelPresenter<V: Equatable>: ViewModifier {
    let value: V
    @ObservedObject private var router = ChannelRouter.shared
    @EnvironmentObject private var model: PlayerModel

    func body(content: Content) -> some View {
        content
            .overlay {
                if let root = router.root {
                    ChannelStack(root: root)
                        .id(root)
                        .transition(.move(edge: .trailing))
                }
            }
            .onChange(of: value) { router.close() }
            // opened from the watch page (its channel row, a related video's menu): the
            // player goes to the mini player, as on Android
            .onChange(of: router.opened) { if model.expanded { model.collapse() } }
    }
}

/// The channel pages' own navigation: channels, and the playlists they open.
private struct ChannelStack: View {
    let root: ChannelTarget
    @ObservedObject private var router = ChannelRouter.shared

    var body: some View {
        NavigationStack(path: $router.path) {
            ChannelView(target: root, isRoot: true)
                .navigationDestination(for: ChannelTarget.self) { ChannelView(target: $0, isRoot: false) }
                .navigationDestination(for: Playlist.self) { PlaylistView(playlist: $0) }
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}

// MARK: the page

/// A channel's page (Android `ChannelScreen` and `ChannelHome`): the banner, avatar, name,
/// handle and subscribers, the description's first line (the whole of it in a sheet),
/// Subscribe (signed in), then the tabs as chips: Home (the featured video and the
/// channel's shelves), Videos, Shorts (a grid), Live and Playlists, more as you scroll.
struct ChannelView: View {
    let target: ChannelTarget
    /// the first channel page: back closes the channel pages
    let isRoot: Bool
    @StateObject private var channel = ChannelModel()
    @ObservedObject private var router = ChannelRouter.shared
    @EnvironmentObject private var account: Account
    @EnvironmentObject private var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage(FeedPrefs.hideSubscriberCounts) private var hideSubscribers = false
    @AppStorage(FeedPrefs.blockedChannels) private var blocked = ""
    @State private var selected: String?
    @State private var collapsed = false
    @State private var showAbout = false
    @State private var subscribing = false

    var body: some View {
        VStack(spacing: 0) {
            topBar.clearOfSideBar()
            if let page = channel.page {
                content(page)
            } else if let error = channel.error {
                VStack(spacing: 12) {
                    ContentUnavailableView("Couldn't load the channel", systemImage: "exclamationmark.triangle", description: Text(error))
                        .frame(maxHeight: 260)
                    Button("Retry") { Task { await channel.load(target, force: true) } }.font(.labelLarge).foregroundStyle(Theme.link)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    HeaderSkeleton()
                    ForEach(0..<2, id: \.self) { _ in SkeletonCard() }
                }
                .scrollDisabled(true)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await channel.load(target) }
        .task(id: "\(channel.page?.id ?? "")|\(account.info?.name ?? "")") {
            if let id = channel.page?.id { await account.checkSubscribed(id) }
        }
        .onChange(of: channel.page?.id) { markShowing() }
        .onAppear { markShowing() }
        .onDisappear { if router.showing == shownTarget { router.showing = nil } }
        .sheet(isPresented: $showAbout) { if let page = channel.page { ChannelAboutSheet(page: page, url: url(page)) } }
        // the first channel page has no page before it to swipe back to: the edge closes it
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { v in
            guard isRoot, v.startLocation.x < 28, v.translation.width > 80, abs(v.translation.height) < v.translation.width else { return }
            router.close()
        })
    }

    private var shownTarget: ChannelTarget {
        guard let page = channel.page else { return target }
        return ChannelTarget(id: page.id, name: page.name, avatar: page.avatar)
    }

    private func markShowing() {
        router.showing = shownTarget
    }

    private func back() {
        if isRoot { router.close() } else { dismiss() }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 4) {
            Button(action: back) {
                Image(systemName: "arrow.left").font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 48, height: 48)
            }
            .accessibilityLabel("Back")
            .accessibilityIdentifier("channelBack")
            // the name once the header has scrolled away (Android's collapsing header)
            Text(channel.page?.name ?? target.name)
                .font(.titleLarge)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .opacity(collapsed || channel.page == nil ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: collapsed)
            Spacer()
            if let page = channel.page { menu(page) }
        }
        .padding(.horizontal, 4)
        .frame(height: 56)
    }

    private func menu(_ page: ChannelPage) -> some View {
        let isBlocked = blockedList.contains { $0.id == page.id }
        return Menu {
            ShareLink(item: url(page)) { Label("Share", systemImage: "arrowshape.turn.up.right") }
            Button { openURL(url(page)) } label: { Label("Open in browser", systemImage: "safari") }
            Button {
                UIPasteboard.general.string = "https://www.youtube.com/feeds/videos.xml?channel_id=\(page.id)"
                Toast.show("RSS feed link copied")
            } label: { Label("Copy RSS feed link", systemImage: "dot.radiowaves.up.forward") }
            Button { toggleBlock(page) } label: { Label(isBlocked ? "Unblock channel" : "Block channel", systemImage: "nosign") }
        } label: {
            Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 18))
                .foregroundStyle(Theme.text).frame(width: 48, height: 48)
        }
        .accessibilityLabel("More")
    }

    private func url(_ page: ChannelPage) -> URL {
        URL(string: page.handle.isEmpty ? "https://www.youtube.com/channel/\(page.id)" : "https://www.youtube.com/\(page.handle)")!
    }

    private var blockedList: [BlockedChannel] { FeedPrefs.decode(blocked) }

    /// Android's "Block channel": its videos leave the feeds (Settings › Feed & content).
    private func toggleBlock(_ page: ChannelPage) {
        var list = blockedList
        if list.contains(where: { $0.id == page.id }) {
            list.removeAll { $0.id == page.id }
            Toast.show("\(page.name) unblocked")
        } else {
            list.append(BlockedChannel(id: page.id, name: page.name))
            Toast.show("Videos from \(page.name) won't be shown")
        }
        blocked = FeedPrefs.encode(list)
    }

    // MARK: header

    private func content(_ page: ChannelPage) -> some View {
        let tabs = shownTabs(page)
        let current = tabs.first { $0.kind == selected } ?? tabs.first
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // outside the lazy stack, so it is measured after it has scrolled away too
                header(page)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .named("channel")).maxY < 40 } action: { collapsed = $0 }
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        // a new identity per tab: the lazy stack would keep the last tab's rows
                        if let current { tabContent(current, page).id(current.kind) }
                    } header: {
                        chips(tabs, current: current)
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .coordinateSpace(.named("channel"))
        .refreshable { await channel.load(target, force: true) }
        .underSideBar()
    }

    private func header(_ page: ChannelPage) -> some View {
        let isBlocked = blockedList.contains { $0.id == page.id }
        let meta = [page.handle, hideSubscribers ? "" : page.subscribers].filter { !$0.isEmpty }.joined(separator: " • ")
        let firstLine = page.description.split(whereSeparator: \.isNewline)
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }).map(String.init) ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            if !page.banner.isEmpty {
                Color.clear
                    .aspectRatio(6.2, contentMode: .fit)
                    .overlay { AsyncImage(url: URL(string: page.banner)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton } }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 16) {
                Avatar(url: page.avatar, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.name)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    if !meta.isEmpty {
                        Text(meta).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            if !firstLine.isEmpty {
                Button { showAbout = true } label: {
                    HStack(spacing: 0) {
                        Text(firstLine).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                        Text(" ›").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .accessibilityIdentifier("channelDescription")
            }
            if account.signedIn {
                subscribeButton(page).padding(16)
            } else {
                Spacer().frame(height: 12)
            }
            if isBlocked {
                Text("You blocked this channel. Its videos are hidden from your feeds.")
                    .font(.bodySmall).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .clearOfSideBar()
    }

    /// Android's wide Subscribe button: red-free like YouTube's, grey once subscribed.
    private func subscribeButton(_ page: ChannelPage) -> some View {
        let on = account.subscribed[page.id] == true
        return Button {
            subscribing = true
            Task {
                defer { subscribing = false }
                do {
                    try await account.setSubscribed(page.id, !on)
                } catch {
                    Toast.show(error.localizedDescription)
                }
            }
        } label: {
            Text(on ? "Subscribed" : "Subscribe")
                .font(.labelLarge)
                .foregroundStyle(on ? Theme.text : Theme.chipSelectedText)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(on ? Theme.chip : Theme.chipSelected, in: RoundedRectangle(cornerRadius: 20))
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: on)
        }
        .buttonStyle(.plain)
        .disabled(subscribing)
        .accessibilityIdentifier("channelSubscribe")
    }

    // MARK: tabs

    /// The tabs the app can show (not Posts, Store, Search or Membership), Home first.
    private static let kinds: Set<String> = ["featured", "videos", "shorts", "streams", "podcasts", "releases", "shows", "courses", "playlists"]

    private func shownTabs(_ page: ChannelPage) -> [ChannelTab] {
        page.tabs.filter { Self.kinds.contains($0.kind) && ($0.kind == "featured" || $0.params != nil) }
    }

    private func chips(_ tabs: [ChannelTab], current: ChannelTab?) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.kind) { t in
                    ChipView(title: t.title, selected: t.kind == current?.kind)
                        .onTapGesture { selected = t.kind }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("channelTab-\(t.kind)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .clipped()
        .background(Theme.bg)
    }

    private func tabContent(_ tab: ChannelTab, _ page: ChannelPage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if tab.kind == "featured" {
                ChannelHome(page: page)
            } else {
                ChannelTabContent(tab: tab, page: page, channel: channel)
                    .task(id: tab.kind) { await channel.loadTab(tab) }
            }
        }
    }
}

/// A channel page's data: the page, then each tab as it is opened, more as it scrolls.
@MainActor
final class ChannelModel: ObservableObject {
    struct TabState {
        var items: ChannelItems?
        var error: String?
        var loadingMore = false
        var moreError: String?
    }

    @Published private(set) var page: ChannelPage?
    @Published private(set) var error: String?
    @Published private(set) var tabs: [String: TabState] = [:]

    func load(_ target: ChannelTarget, force: Bool = false) async {
        guard force || page == nil else { return }
        error = nil
        do {
            var id = target.id
            if id.isEmpty {
                // a Short's player gives only the channel's name
                guard let found = try await Core.channelLookup(target.name) else {
                    throw CoreError(message: "Couldn't find the channel \(target.name)")
                }
                id = found.id
            }
            let loaded = try await Core.channel(id)
            if force { tabs = [:] }
            page = loaded
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
    }

    func loadTab(_ tab: ChannelTab, force: Bool = false) async {
        guard let page, let params = tab.params, force || tabs[tab.kind]?.items == nil else { return }
        tabs[tab.kind, default: TabState()].error = nil
        do {
            tabs[tab.kind] = TabState(items: try await Core.channelTab(page.id, params: params))
        } catch {
            if tabs[tab.kind]?.items == nil { tabs[tab.kind]?.error = error.localizedDescription }
        }
    }

    /// The tab's next page, when there is one and none is loading.
    func more(_ tab: ChannelTab) {
        guard let page, let state = tabs[tab.kind], let token = state.items?.continuation, !state.loadingMore else { return }
        tabs[tab.kind]?.loadingMore = true
        tabs[tab.kind]?.moreError = nil
        Task {
            defer { tabs[tab.kind]?.loadingMore = false }
            do {
                let next = try await Core.channelMore(token, channel: page)
                guard var items = tabs[tab.kind]?.items else { return }
                let videos = Set(items.videos.map(\.id))
                let playlists = Set(items.playlists.map(\.id))
                let channels = Set(items.channels.map(\.id))
                items.videos += next.videos.filter { !videos.contains($0.id) }
                items.playlists += next.playlists.filter { !playlists.contains($0.id) }
                items.channels += next.channels.filter { !channels.contains($0.id) }
                items.continuation = next.continuation
                tabs[tab.kind]?.items = items
            } catch {
                tabs[tab.kind]?.moreError = error.localizedDescription
            }
        }
    }
}

// MARK: a tab

/// A tab's cards: videos in `VideoGrid` (the Feed & content filters, but not hidden Shorts
/// or blocked channels: it is the channel's own page), Shorts in a portrait grid,
/// playlists opening the playlist page, and channels.
private struct ChannelTabContent: View {
    let tab: ChannelTab
    let page: ChannelPage
    @ObservedObject var channel: ChannelModel
    @EnvironmentObject private var model: PlayerModel
    @AppStorage(FeedPrefs.hideLive) private var hideLive = false
    @AppStorage(FeedPrefs.hideUpcoming) private var hideUpcoming = false
    @AppStorage(FeedPrefs.hideWatched) private var hideWatched = false
    @AppStorage(WatchedVideos.key) private var watched = ""
    @AppStorage(FeedPrefs.blockedKeywords) private var keywords = ""

    var body: some View {
        let state = channel.tabs[tab.kind]
        if let items = state?.items {
            let videos = filtered(items.videos)
            if videos.isEmpty && items.playlists.isEmpty && items.channels.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: "play.rectangle", description: Text("This channel has no \(tab.title.lowercased()) yet."))
                    .padding(.top, 24)
            } else {
                if !videos.isEmpty {
                    if tab.kind == "shorts" {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 4)], spacing: 4) {
                            ForEach(videos) { v in
                                Button { model.open(v) } label: { ShortTile(video: v) }
                                    .buttonStyle(.plain)
                                    .onAppear { near(v, in: videos) }
                            }
                        }
                        .padding(8)
                    } else {
                        VideoGrid(videos: videos, onAppear: { near($0, in: videos) })
                            .padding(.top, 8)
                    }
                }
                if !items.playlists.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 0, alignment: .top)], spacing: 0) {
                        ForEach(items.playlists) { p in
                            NavigationLink(value: p) { PlaylistRow(playlist: p) }
                                .buttonStyle(.plain)
                                .onAppear { if p == items.playlists.last { channel.more(tab) } }
                        }
                    }
                    .padding(.top, 8)
                }
                ForEach(items.channels) { c in ChannelRow(channel: c) }
                if state?.loadingMore == true {
                    ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(20)
                } else if let error = state?.moreError {
                    VStack(spacing: 8) {
                        Text(error).font(.bodySmall).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                        Button("Retry") { channel.more(tab) }.font(.labelLarge).foregroundStyle(Theme.link)
                    }
                    .frame(maxWidth: .infinity).padding(16)
                }
            }
        } else if let error = state?.error {
            VStack(spacing: 12) {
                Text(error).font(.system(size: 14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                Button("Retry") { Task { await channel.loadTab(tab, force: true) } }.font(.labelLarge).foregroundStyle(Theme.link)
            }
            .frame(maxWidth: .infinity).padding(24)
        } else {
            ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
        }
    }

    /// Loads more as the last few cards come on screen (a video menu's last card stands
    /// for the hidden ones after it).
    private func near(_ v: Video, in shown: [Video]) {
        guard let i = shown.firstIndex(where: { $0.id == v.id }), i >= shown.count - 4 else { return }
        if channel.tabs[tab.kind]?.moreError == nil { channel.more(tab) }
    }

    /// Android's channel filter: watched videos, blocked words, and live and upcoming ones
    /// (not on the Live tab, which is all of them).
    private func filtered(_ videos: [Video]) -> [Video] {
        let live = tab.kind == "streams"
        let filter = ContentFilter(
            hideLive: hideLive && !live, hideUpcoming: hideUpcoming && !live,
            watched: hideWatched ? WatchedVideos.ids(watched) : [],
            keywords: (FeedPrefs.decode(keywords) as [String]).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        )
        return videos.filter(filter.allows)
    }
}

// MARK: Home

/// The Home tab (Android `ChannelHome`): the featured video, then the shelves in rows.
private struct ChannelHome: View {
    let page: ChannelPage
    @EnvironmentObject private var model: PlayerModel
    @AppStorage(FeedPrefs.hideShorts) private var hideShorts = false

    var body: some View {
        let shelves = page.shelves.filter { !(hideShorts && $0.shorts) }
        if page.featured == nil && shelves.isEmpty {
            ContentUnavailableView("No Home page", systemImage: "play.rectangle", description: Text("This channel hasn't arranged a Home page. Its videos are in the Videos tab."))
                .padding(.top, 24)
        } else {
            if let featured = page.featured {
                VideoCard(video: featured, onTap: { model.open(featured) })
                    .padding(.top, 8)
            }
            ForEach(shelves.indices, id: \.self) { i in
                shelf(shelves[i])
            }
        }
    }

    private func shelf(_ shelf: ChannelShelf) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(shelf.title.isEmpty ? (shelf.shorts ? "Shorts" : "Videos") : shelf.title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
                .clearOfSideBar()
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(shelf.videos) { v in
                        Button { model.open(v) } label: {
                            if shelf.shorts { ShortTile(video: v).frame(width: 150) } else { ShelfVideo(video: v) }
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(shelf.playlists) { p in
                        NavigationLink(value: p) { ShelfPlaylist(playlist: p) }.buttonStyle(.plain)
                    }
                    ForEach(shelf.channels) { c in
                        Button { ChannelRouter.shared.open(id: c.id, name: c.name, avatar: c.avatar) } label: { ShelfChannel(channel: c) }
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

/// A video in a Home shelf (Android `ShelfVideo`): 220pt wide, the title and views • age.
private struct ShelfVideo: View {
    let video: Video
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false

    var body: some View {
        WithBranding(video: video) { b in
            VStack(alignment: .leading, spacing: 2) {
                Thumbnail(video: video, corner: 8, override: b.thumbnail).padding(.bottom, 4)
                Text(b.title ?? video.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text([hideViews ? "" : video.views, video.published].filter { !$0.isEmpty }.joined(separator: " • "))
                    .font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
            }
        }
        .frame(width: 220, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A playlist in a Home shelf (Android `ShelfPlaylist`): 200pt wide.
private struct ShelfPlaylist: View {
    let playlist: Playlist

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PlaylistThumb(url: playlist.thumbnail, count: playlist.count)
            Text(playlist.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                .multilineTextAlignment(.leading)
                .padding(.top, 6)
        }
        .frame(width: 200, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A featured channel in a Home shelf (Android `ShelfChannel`): the avatar and the name.
private struct ShelfChannel: View {
    let channel: ChannelRef

    var body: some View {
        VStack(spacing: 6) {
            Avatar(url: channel.avatar, size: 84)
            Text(channel.name).font(.bodySmall).foregroundStyle(Theme.text).lineLimit(2).multilineTextAlignment(.center)
        }
        .frame(width: 110)
        .padding(4)
        .contentShape(Rectangle())
    }
}

/// A Short in a grid or a shelf (Android `ShortCard`): the portrait picture with the title
/// and views over its bottom.
struct ShortTile: View {
    let video: Video
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false

    var body: some View {
        Color.clear
            .aspectRatio(9 / 16, contentMode: .fit)
            .overlay { AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton } }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.title).font(.system(size: 14, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if !hideViews && !video.views.isEmpty { Text(video.views).font(.bodySmall) }
                }
                .foregroundStyle(.white)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

/// A playlist in the Playlists tab (Android `PlaylistRow`): the thumbnail, title and size.
private struct PlaylistRow: View {
    let playlist: Playlist

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PlaylistThumb(url: playlist.thumbnail, count: playlist.count).frame(width: 160)
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !playlist.count.isEmpty {
                    Text(playlist.count).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

/// A channel in a tab's list (Android `ChannelRow`).
private struct ChannelRow: View {
    let channel: ChannelRef

    var body: some View {
        Button { ChannelRouter.shared.open(id: channel.id, name: channel.name, avatar: channel.avatar) } label: {
            HStack(spacing: 16) {
                Avatar(url: channel.avatar, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    if !channel.subscribers.isEmpty { Text(channel.subscribers).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The header's shape in the skeleton colour while the page loads.
private struct HeaderSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 12).fill(Theme.skeleton).aspectRatio(6.2, contentMode: .fit)
            HStack(spacing: 16) {
                Circle().fill(Theme.skeleton).frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(width: 180, height: 20)
                    RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(width: 120, height: 12)
                }
            }
            RoundedRectangle(cornerRadius: 20).fill(Theme.skeleton).frame(height: 40)
        }
        .padding(16)
    }
}

// MARK: About

/// The whole description and the channel's details (Android's About tab), in a sheet.
private struct ChannelAboutSheet: View {
    let page: ChannelPage
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @AppStorage(FeedPrefs.hideSubscriberCounts) private var hideSubscribers = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page.name).font(.titleMedium).foregroundStyle(Theme.text)
                    Text(linked(page.description.isEmpty ? "This channel has no description." : page.description))
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text)
                        .tint(Theme.link)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 12))
                    Text("More info").font(.titleMedium).foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 12) {
                        info("link", url.absoluteString, color: Theme.link)
                        if !hideSubscribers && !page.subscribers.isEmpty { info("person.2", page.subscribers) }
                        if !page.video_count.isEmpty { info("play.rectangle", page.video_count) }
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button { dismiss() } label: { Image(systemName: "xmark") } }
        }
        .presentationDragIndicator(.visible)
    }

    private func info(_ icon: String, _ text: String, color: Color = Theme.text) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.text2).frame(width: 24)
            Text(text).font(.system(size: 14)).foregroundStyle(color).textSelection(.enabled)
        }
    }

    /// The description with its web links tappable.
    private func linked(_ s: String) -> AttributedString {
        var out = AttributedString(s)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return out }
        for match in detector.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let url = match.url, let range = Range(match.range, in: s),
                  let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { continue }
            out[lower..<upper].link = url
        }
        return out
    }
}
