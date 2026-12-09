import SwiftUI

/// The Android app's `VideoCard` (`ui/components/VideoCards.kt`): a padded 16:9 thumbnail
/// with 12pt corners and the duration badge, then avatar, title and meta line, and ⋮.
struct VideoCard: View {
    let video: Video
    var onTap: () -> Void
    /// a list's own "remove" item at the top of ⋮ (History: "Remove from watch history")
    var removal: CardRemoval?
    @AppStorage(FeedPrefs.hideChannelAvatars) private var hideAvatars = false
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false
    @AppStorage(FeedPrefs.blockedChannels) private var blocked = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Thumbnail(video: video)
                .padding(.horizontal, 12)
            HStack(alignment: .top, spacing: 6) {
                if hideAvatars {
                    Color.clear.frame(width: 0, height: 0)
                } else {
                    Avatar(url: video.avatar, size: 36)
                        .frame(width: 48, height: 48)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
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
                    if let removal {
                        Button(role: .destructive) { removal.action(video) } label: { Label(removal.label, systemImage: removal.icon) }
                    }
                    ShareLink(item: URL(string: "https://youtu.be/\(video.id)")!) { Label("Share", systemImage: "arrowshape.turn.up.right") }
                    if !video.channel.isEmpty {
                        // Android's "Don't recommend channel": its videos leave the feeds
                        Button { block() } label: { Label("Don't recommend channel", systemImage: "nosign") }
                    }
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
    }

    private func block() {
        var list: [BlockedChannel] = FeedPrefs.decode(blocked)
        let channel = BlockedChannel(id: video.channel_id, name: video.channel)
        guard !list.contains(where: { $0.matches(video) }) else { return }
        list.append(channel)
        blocked = FeedPrefs.encode(list)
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

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: URL(string: video.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton }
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
            .clipShape(RoundedRectangle(cornerRadius: corner))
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
/// the iPhone Duo's inner screen, two or three on an iPad.
struct VideoGrid: View {
    let videos: [Video]
    /// the Feed & content filters it applies
    var filtering = Filtering.off
    /// a card came on screen (to load more near the end)
    var onAppear: (Video) -> Void = { _ in }
    /// the list's own "remove" item in each card's ⋮
    var removal: CardRemoval?
    @EnvironmentObject private var model: PlayerModel
    @AppStorage(FeedPrefs.hideShorts) private var hideShorts = false
    @AppStorage(FeedPrefs.hideLive) private var hideLive = false
    @AppStorage(FeedPrefs.hideUpcoming) private var hideUpcoming = false
    @AppStorage(FeedPrefs.hideWatched) private var hideWatched = false
    @AppStorage(WatchedVideos.key) private var watched = ""
    @AppStorage(FeedPrefs.blockedKeywords) private var keywords = ""
    @AppStorage(FeedPrefs.blockedChannels) private var channels = ""

    private var shown: [Video] {
        guard filtering != .off else { return videos }
        let filter = ContentFilter(
            hideShorts: hideShorts, hideLive: hideLive, hideUpcoming: hideUpcoming,
            watched: hideWatched && filtering == .feed ? WatchedVideos.ids(watched) : [],
            keywords: (FeedPrefs.decode(keywords) as [String]).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty },
            channels: FeedPrefs.decode(channels)
        )
        return videos.filter(filter.allows)
    }

    var body: some View {
        let shown = shown
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 0, alignment: .top)], spacing: 0) {
            ForEach(shown) { v in
                VideoCard(video: v, onTap: { model.open(v) }, removal: removal)
                    // the last card shown stands for the hidden ones after it (loading more)
                    .onAppear { onAppear(v == shown.last ? videos.last ?? v : v) }
            }
        }
    }
}
