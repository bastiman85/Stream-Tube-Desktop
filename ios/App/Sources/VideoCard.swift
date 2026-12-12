import SwiftUI

/// The Android app's `VideoCard` (`ui/components/VideoCards.kt`): a padded 16:9 thumbnail
/// with 12pt corners and the duration badge, then avatar, title and meta line, and ⋮.
struct VideoCard: View, Equatable {
    let video: Video
    var onTap: () -> Void
    /// a list's own "remove" item at the top of ⋮ (History: "Remove from watch history")
    var removal: CardRemoval?
    @AppStorage(FeedPrefs.hideChannelAvatars) private var hideAvatars = false
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false
    @AppStorage(Appearance.roundedThumbnailsKey) private var rounded = true
    @EnvironmentObject private var account: Account
    @State private var saving = false
    @State private var downloading = false

    /// The same video (and list item) is the same card: lists pass a new `onTap` closure on
    /// every redraw (four a second while a video plays), which redrew every card and made
    /// an open ⋮ menu flicker and lose taps. Lists show cards with `.equatable()`.
    static func == (a: Self, b: Self) -> Bool { a.video == b.video && a.removal?.label == b.removal?.label }

    var body: some View {
        // DeArrow's title and thumbnail when they're turned on (Android `rememberBranding`)
        WithBranding(video: video) { branding in card(branding) }
    }

    private func card(_ branding: Branding) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Settings > General > "Rounded thumbnails": off, they reach the screen edges
            Thumbnail(video: video, override: branding.thumbnail)
                .padding(.horizontal, rounded ? 12 : 0)
            HStack(alignment: .top, spacing: 6) {
                if hideAvatars {
                    Color.clear.frame(width: 0, height: 0)
                } else {
                    Avatar(url: video.avatar, size: 36)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                        // the channel page (Android's avatar tap)
                        .onTapGesture { if !video.channel.isEmpty || !video.channel_id.isEmpty { ChannelRouter.shared.open(video) } }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(video.channel)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(branding.title ?? video.title)
                        .font(.system(size: 15, weight: .medium))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(hideViews ? [video.channel, video.published].filter { !$0.isEmpty }.joined(separator: " • ") : video.meta)
                        .font(.bodySmall)
                        .foregroundStyle(Theme.text2)
                        .lineLimit(2)
                }
                .padding(.top, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    VideoMenuItems(video: video, removal: removal, saveToPlaylist: { saving = true }, download: { downloading = true })
                } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40)
                }
            }
            .padding(.leading, 6)
            .padding(.top, 6)
        }
        .padding(.bottom, 20)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .sheet(isPresented: $saving) { SaveToPlaylistSheet(video: video).environmentObject(account) }
        .sheet(isPresented: $downloading) { DownloadSheet(video: video) }
    }
}

/// An item a list adds to its cards' ⋮ menu that takes the video out of the list.
struct CardRemoval {
    let label: String
    let icon: String
    let action: (Video) -> Void
}

struct Thumbnail: View {
    let video: Video
    var corner: CGFloat = 12
    /// another image to show instead (DeArrow's); the original if it fails to load
    var override: String?
    @AppStorage(Appearance.roundedThumbnailsKey) private var rounded = true

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let override {
                    AsyncImage(url: URL(string: override)) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFill()
                        case .failure: original
                        default: Theme.skeleton
                        }
                    }
                } else {
                    original
                }
            }
            .overlay(alignment: .bottomTrailing) { DurationBadge(video: video).padding(6) }
            // YouTube's red bar along the bottom: how much the account has watched
            .overlay(alignment: .bottom) {
                if let p = video.progress, p > 0 {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.4))
                            Rectangle().fill(Theme.accent).frame(width: g.size.width * CGFloat(min(p, 100)) / 100)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: rounded ? corner : 0))
    }

    private var original: some View {
        AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton }
    }
}

/// Black 80%, 4pt corners, white 12pt; LIVE in `#CC0000`.
struct DurationBadge: View {
    let video: Video
    var body: some View {
        if video.is_live {
            Label("LIVE", systemImage: "sensor.tag.radiowaves.forward")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Theme.live, in: RoundedRectangle(cornerRadius: 4))
        } else if !video.length.isEmpty {
            Text(video.length)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
        }
    }
}

/// Video cards in as many columns as fit (YouTube's tablet grid): one on a phone, two on
/// the iPhone Duo's inner screen, two or three on an iPad; or as many as Settings >
/// General > "Grid columns" says.
struct VideoGrid: View {
    let videos: [Video]
    /// the Feed & content filters it applies
    var filtering = Filtering.off
    /// a card came on screen (to load more near the end)
    var onAppear: (Video) -> Void = { _ in }
    /// the list's own "remove" item in each card's ⋮
    var removal: CardRemoval?
    @Environment(\.openVideo) private var openVideo
    private var filters = FeedFilters()
    @AppStorage(LayoutPrefs.gridColumns) private var columns = 0

    var body: some View {
        let shown = filters.apply(videos, filtering)
        let grid = columns > 0
            ? Array(repeating: GridItem(.flexible(), spacing: 0, alignment: .top), count: columns)
            : [GridItem(.adaptive(minimum: 300), spacing: 0, alignment: .top)]
        LazyVGrid(columns: grid, spacing: 0) {
            ForEach(shown) { v in
                VideoCard(video: v, onTap: { openVideo(v) }, removal: removal).equatable()
                    // the last card shown stands for the hidden ones after it (loading more)
                    .onAppear { onAppear(v == shown.last ? videos.last ?? v : v) }
            }
        }
    }
}

/// Settings > Feed & content as one property: a view holding it redraws when they change,
/// and `apply` keeps the videos they allow (a `VideoGrid`, the subscriptions shelves).
struct FeedFilters: DynamicProperty {
    @AppStorage(FeedPrefs.hideShorts) var hideShorts = false
    @AppStorage(FeedPrefs.hideLive) private var hideLive = false
    @AppStorage(FeedPrefs.hideUpcoming) private var hideUpcoming = false
    @AppStorage(FeedPrefs.hideWatched) private var hideWatched = false
    @AppStorage(WatchedVideos.key) private var watched = ""
    @AppStorage(FeedPrefs.blockedKeywords) private var keywords = ""
    @AppStorage(FeedPrefs.blockedChannels) private var channels = ""

    func apply(_ videos: [Video], _ filtering: Filtering) -> [Video] {
        guard filtering != .off else { return videos }
        let filter = ContentFilter(
            hideShorts: hideShorts, hideLive: hideLive, hideUpcoming: hideUpcoming,
            watched: hideWatched && filtering == .feed ? WatchedVideos.ids(watched) : [],
            keywords: (FeedPrefs.decode(keywords) as [String]).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty },
            channels: FeedPrefs.decode(channels)
        )
        return videos.filter(filter.allows)
    }
}

/// Opens a video in the player. A grid takes it from the environment instead of observing
/// the whole PlayerModel, which redrew every card and its menu four times a second while
/// a video played (menus flickered and lost their taps).
/// Equal when it is the same player: SwiftUI can't compare closures, so a closure here
/// counted as a new value each time RootView redrew, and every card's ⋮ under it flickered.
struct OpenVideo: Equatable {
    weak var player: PlayerModel?
    @MainActor func callAsFunction(_ video: Video) { player?.open(video) }
    static func == (a: Self, b: Self) -> Bool { a.player === b.player }
}

extension EnvironmentValues {
    @Entry var openVideo = OpenVideo()
}

/// The watch page's related videos, apart from the page so the player's progress doesn't
/// redraw them.
struct RelatedList: View {
    let related: [Video]
    @Environment(\.openVideo) private var openVideo

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(related) { v in
                VideoCard(video: v) { openVideo(v) }.equatable()
            }
        }
        .padding(.top, 8)
    }
}

