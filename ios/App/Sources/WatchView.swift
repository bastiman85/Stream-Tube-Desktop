import AVKit
import SwiftUI

/// The full watch page (Android `ui/screens/watch/WatchDetails.kt`): the player, then
/// title, channel row, action pills, the comments teaser and related videos. Sideways
/// with room to spare (iPad, the iPhone Duo's inner screen) it has two columns, the
/// player and the details beside the related videos, split at the fold when the Duo is
/// half open; upright on a half open Duo the details start below the fold.
struct WatchView: View {
    @EnvironmentObject private var model: PlayerModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.fold) private var fold
    @Environment(\.sideBar) private var sideBar
    @State private var showDescription = false
    @State private var comments: CommentsTarget?
    @State private var drag: CGFloat = 0
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false
    @AppStorage(FeedPrefs.hideSubscriberCounts) private var hideSubscribers = false
    @AppStorage(FeedPrefs.hideComments) private var hideComments = false
    @AppStorage(FeedPrefs.hideRelated) private var hideRelated = false
    @AppStorage(FeedPrefs.hideDescription) private var hideDescription = false
    @AppStorage(FeedPrefs.hideChapters) private var hideChapters = false
    @AppStorage(RYDPrefs.enabled) private var rydEnabled = true
    @AppStorage(RYDPrefs.percentage) private var rydPercentage = false
    /// Return YouTube Dislike's votes for the video on the page
    @State private var votes: Votes?

    /// the space on each side of the fold
    private static let foldMargin: CGFloat = 16
    /// upright on a half open Duo, the player's bottom edge (and the seek bar on it) stays
    /// this far above the fold
    private static let aboveFold: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: 0).background(Color.black.ignoresSafeArea(edges: .top))
            GeometryReader { g in
                if verticalSizeClass != .compact && g.size.width > g.size.height {
                    twoColumns(g)
                } else {
                    oneColumn(g)
                }
            }
        }
        .onChange(of: model.video?.id) { comments = nil }
        // one panel at a time
        .onChange(of: model.chaptersOpen) { if model.chaptersOpen { comments = nil } }
        .onChange(of: comments?.id) { if comments != nil { model.chaptersOpen = false } }
        .background(Theme.bg)
        .offset(y: max(drag, 0))
        .sheet(isPresented: $showDescription) { DescriptionSheet(watch: model.watch, video: model.video) }
    }

    /// Upright: the player, the details under it (below the fold on a half open Duo).
    private func oneColumn(_ g: GeometryProxy) -> some View {
        let fit = foldLayout(g)
        // under a side status bar the picture is as wide as the screen: 16:9 of that
        let wide: CGFloat? = sideBar.edge != nil && sideBar.inset > 0 ? (g.size.width + sideBar.inset) * 9 / 16 : nil
        return VStack(spacing: 0) {
            playerArea(height: fit.map { min($0.player, wide ?? $0.player) } ?? wide)
            Color.black.frame(height: fit?.gap ?? 0)
            page(related: true)
        }
    }

    /// Sideways: the player and the details on the left, the related videos on the right,
    /// at the fold on a half open Duo, else about 60/40.
    private func twoColumns(_ g: GeometryProxy) -> some View {
        let frame = g.frame(in: .global)
        let split = fold.halfOpen && fold.window.width > 0
            ? fold.window.width / 2 - frame.minX - Self.foldMargin
            : g.size.width * 0.6
        let left = min(max(split, 280), g.size.width - 240)
        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                playerArea(height: nil)
                page(related: false)
            }
            .frame(width: left)
            ScrollView {
                if hideRelated {
                    EmptyView()
                } else if let related = model.watch?.related {
                    relatedList(related)
                } else {
                    ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(.top, 32)
                }
            }
            .scrollIndicators(.hidden)
            .padding(.leading, fold.halfOpen ? Self.foldMargin * 2 : 0)
            .underSideBar()
            .frame(maxWidth: .infinity)
        }
    }

    /// Upright on a half open Duo: the player's height, ending `aboveFold` over the fold
    /// (lower than 16:9 when that would reach the fold; the picture then gets black bars
    /// at the sides), and the black space under it down to `foldMargin` past the fold.
    private func foldLayout(_ g: GeometryProxy) -> (player: CGFloat, gap: CGFloat)? {
        guard fold.halfOpen, fold.window.height > 0 else { return nil }
        let foldY = fold.window.height / 2 - g.frame(in: .global).minY
        let player = min((g.size.width + sideBar.inset) * 9 / 16, foldY - Self.aboveFold)
        // the fold far up (another app's window above?): the usual layout
        guard player > 120 else { return nil }
        return (player, foldY + Self.foldMargin - player)
    }

    /// The scrolling details, with the comments panel over them when open.
    private func page(related: Bool) -> some View {
        ZStack {
            ScrollView {
                if let video = model.video {
                    details(video, related: related)
                }
            }
            .scrollIndicators(.hidden)
            // Android's comments panel: over the page under the player, which goes on playing
            if let comments {
                CommentsPanel(target: comments) { withAnimation(.easeOut(duration: 0.2)) { self.comments = nil } }
                    .id(comments.id)
                    .transition(.move(edge: .bottom))
            }
            if model.chaptersOpen && !hideChapters {
                ChaptersPanel { withAnimation(.easeOut(duration: 0.2)) { model.chaptersOpen = false } }
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.25), value: model.chaptersOpen)
        .clipped()
        .underSideBar()
    }

    private func relatedList(_ related: [Video]) -> some View {
        RelatedList(related: related)
    }

    /// The player: 16:9 at the page's width, or `height` high.
    private func playerArea(height: CGFloat?) -> some View {
        playerBox
            .modifier(PlayerHeight(height: height))
            .zIndex(1)
            // pull the page down to shrink it to the mini player
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { drag = $0.translation.height }
                    .onEnded { value in
                        if value.translation.height > 120 || value.predictedEndTranslation.height > 400 {
                            model.collapse()
                        }
                        withAnimation(.spring(duration: 0.25)) { drag = 0 }
                    }
            )
    }

    private var playerBox: some View {
        ZStack(alignment: .top) {
            // the picture reaches under a side status bar; the controls stay clear of it
            Color.black.underSideBar()
            // in fullscreen the picture and controls are RootView's
            if !model.fullscreen {
                PlayerSurface(model: model, fill: model.zoom).underSideBar()
                if model.audioOnly, let video = model.video { AudioOnlyArt(video: video).underSideBar() }
                PlayerControls(model: model, fullscreen: false, onCollapse: model.collapse)
            }
        }
    }

    @ViewBuilder
    private func details(_ video: Video, related showRelated: Bool) -> some View {
        let w = model.watch
        VStack(alignment: .leading, spacing: 0) {
            // title block: tap for the description
            VStack(alignment: .leading, spacing: 6) {
                DeArrowTitle(video: video, original: w?.title ?? video.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                (Text([hideViews ? "" : w?.views ?? video.views, w?.date ?? video.published].filter { !$0.isEmpty }.joined(separator: " • "))
                    + Text(hideDescription ? "" : "  ...more").fontWeight(.semibold))
                    .font(.bodySmall)
                    .foregroundStyle(Theme.text2)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if !hideDescription { showDescription = true } }

            // channel row
            HStack(spacing: 12) {
                Avatar(url: w?.avatar ?? video.avatar, size: 40)
                HStack(spacing: 8) {
                    Text(w?.channel ?? video.channel).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(1)
                    if let subs = w?.subscribers, !subs.isEmpty, !hideSubscribers {
                        Text(subs.replacingOccurrences(of: " subscribers", with: "")).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text("Subscribe")
                    .font(.labelLarge)
                    .foregroundStyle(Theme.chipSelectedText)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Theme.chipSelected, in: RoundedRectangle(cornerRadius: 18))
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture {
                ChannelRouter.shared.open(id: w?.channel_id ?? video.channel_id, name: w?.channel ?? video.channel, avatar: w?.avatar ?? video.avatar)
            }

            // action pills
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        PillContent(icon: "hand.thumbsup", title: likesLabel(w?.likes, video.id))
                        Rectangle().fill(Theme.divider).frame(width: 1, height: 20)
                        // Settings > Return YouTube Dislike
                        PillContent(icon: "hand.thumbsdown", title: rydEnabled && votes?.id == video.id ? ReturnDislike.label(votes, percentage: rydPercentage) ?? "" : "")
                    }
                    .pillBackground()
                    .task(id: "\(video.id) \(rydEnabled)") {
                        guard rydEnabled, votes?.id != video.id else { return }
                        votes = await ReturnDislike.votes(video.id)
                    }
                    ShareLink(item: URL(string: "https://youtu.be/\(video.id)")!) {
                        PillContent(icon: "arrowshape.turn.up.right", title: "Share").pillBackground()
                    }
                    DownloadPill(video: video)
                    PillContent(icon: "text.badge.plus", title: "Save").pillBackground()
                    PillContent(icon: "clock", title: "Watch later").pillBackground()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area: keep its chips clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()

            // comments teaser
            if let count = w?.comment_count, !count.isEmpty, !hideComments {
                HStack(spacing: 6) {
                    Text("Comments").font(.titleSmall).foregroundStyle(Theme.text)
                    Text(count).font(.bodySmall).foregroundStyle(Theme.text2)
                    Spacer()
                }
                .padding(12)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.25)) {
                        comments = CommentsTarget(id: video.id, token: w?.comments_token, count: count)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }

            // chapters (Android: under the comments teaser)
            if let chapters = w?.chapters, !chapters.isEmpty, !hideChapters {
                ChaptersShelf(chapters: chapters, video: video) { model.chaptersOpen = true }
            }

            // related videos, the same cards as Home (their own column when sideways)
            if !showRelated || hideRelated {
                EmptyView()
            } else if let related = w?.related {
                relatedList(related)
            } else {
                ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(.top, 32)
            }
        }
    }
}

extension WatchView {
    /// YouTube's like count, else Return YouTube Dislike's (as on Android).
    private func likesLabel(_ likes: String?, _ id: String) -> String {
        if let likes, !likes.isEmpty { return likes }
        guard rydEnabled, let votes, votes.id == id, votes.likes >= 0 else { return "" }
        return ReturnDislike.compact(votes.likes)
    }
}

/// 16:9, or a set height at full width.
private struct PlayerHeight: ViewModifier {
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(maxWidth: .infinity).frame(height: height)
        } else {
            content.aspectRatio(16 / 9, contentMode: .fit)
        }
    }
}

/// An action pill's icon and label (36pt high, 14pt padding, 6pt gap).
struct PillContent: View {
    let icon: String
    let title: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 16))
            if !title.isEmpty { Text(title).font(.labelLarge) }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 14)
        .frame(height: 36)
    }
}

extension View {
    /// 18pt corners on the chip colour.
    func pillBackground() -> some View {
        background(Theme.chip, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// The description panel: likes / views / date, then the text in a chip box.
struct DescriptionSheet: View {
    let watch: Watch?
    let video: Video?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViews = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(watch?.title ?? video?.title ?? "").font(.titleMedium).foregroundStyle(Theme.text)
                    HStack {
                        stat(watch?.likes ?? "", "Likes")
                        if !hideViews { stat(watch?.views ?? video?.views ?? "", "Views") }
                        stat(watch?.date ?? video?.published ?? "", "")
                    }
                    Text(watch?.description ?? "")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("Description")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button { dismiss() } label: { Image(systemName: "xmark") } }
        }
        .presentationDragIndicator(.visible)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.titleSmall).foregroundStyle(Theme.text)
            if !label.isEmpty { Text(label).font(.bodySmall).foregroundStyle(Theme.text2) }
        }
        .frame(maxWidth: .infinity)
    }
}

extension Font {
    static let titleMedium = Font.system(size: 16, weight: .medium)
}

/// Audio only (Settings > Player, or the settings sheet): the video's thumbnail where the
/// picture would be, as on Android.
struct AudioOnlyArt: View {
    let video: Video

    var body: some View {
        Color.black
            .overlay {
                AsyncImage(url: URL(string: video.thumbnail.isEmpty ? "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg" : video.thumbnail)) {
                    $0.resizable().scaledToFill()
                } placeholder: { Color.black }
            }
            .clipped()
            .allowsHitTesting(false)
    }
}

/// The classic mini player: a 64pt bar above the bottom navigation with the video,
/// title and channel, play/pause and close, and a 2pt progress line.
/// The mini player's red bar: how far the video is. A view of its own, the only part of
/// the mini player that redraws with the time (`PlayerClock`).
private struct MiniProgress: View {
    @EnvironmentObject private var clock: PlayerClock

    var body: some View {
        GeometryReader { g in
            Theme.accent.frame(width: g.size.width * clock.progress, height: 2)
        }
        .frame(height: 2)
    }
}

struct MiniPlayer: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        if let video = model.video {
            HStack(spacing: 0) {
                PlayerSurface(model: model)
                    .overlay { if model.audioOnly { AudioOnlyArt(video: video) } }
                    .frame(width: 113.8, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    DeArrowTitle(video: video, original: model.watch?.title ?? video.title).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(1)
                    Text(model.watch?.channel ?? video.channel).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: model.togglePlay) {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 44, height: 44)
                }
                Button(action: model.close) {
                    Image(systemName: "xmark").font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .padding(.trailing, 4)
            }
            .foregroundStyle(Theme.text)
            .frame(height: 64)
            .background(Theme.container)
            .overlay(alignment: .bottomLeading) { MiniProgress() }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.spring(duration: 0.3)) { model.expanded = true } }
            .gesture(DragGesture(minimumDistance: 15).onEnded { value in
                if value.translation.height < -30 {
                    withAnimation(.spring(duration: 0.3)) { model.expanded = true }
                } else if value.translation.height > 32 {
                    model.close()
                }
            })
        }
    }
}
