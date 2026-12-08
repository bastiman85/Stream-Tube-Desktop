import AVKit
import SwiftUI

/// The full watch page (Android `ui/screens/watch/WatchDetails.kt`): the player, then
/// title, channel row, action pills, the comments teaser and related videos.
struct WatchView: View {
    @EnvironmentObject private var model: PlayerModel
    @State private var showDescription = false
    @State private var comments: CommentsTarget?
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: 0).background(Color.black.ignoresSafeArea(edges: .top))
            playerArea
            ZStack {
                ScrollView {
                    if let video = model.video {
                        details(video)
                    }
                }
                .scrollIndicators(.hidden)
                // Android's comments panel: over the page under the player, which goes on playing
                if let comments {
                    CommentsPanel(target: comments) { withAnimation(.easeOut(duration: 0.2)) { self.comments = nil } }
                        .id(comments.id)
                        .transition(.move(edge: .bottom))
                }
            }
            .clipped()
        }
        .onChange(of: model.video?.id) { comments = nil }
        .background(Theme.bg)
        .offset(y: max(drag, 0))
        .sheet(isPresented: $showDescription) { DescriptionSheet(watch: model.watch, video: model.video) }
    }

    private var playerArea: some View {
        ZStack(alignment: .top) {
            Color.black
            // in fullscreen the picture and controls are RootView's
            if !model.fullscreen {
                PlayerSurface(model: model, fill: model.zoom)
                PlayerControls(model: model, fullscreen: false, onCollapse: model.collapse)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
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

    @ViewBuilder
    private func details(_ video: Video) -> some View {
        let w = model.watch
        VStack(alignment: .leading, spacing: 0) {
            // title block: tap for the description
            VStack(alignment: .leading, spacing: 6) {
                Text(w?.title ?? video.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                (Text([w?.views ?? video.views, w?.date ?? video.published].filter { !$0.isEmpty }.joined(separator: " • "))
                    + Text("  ...more").fontWeight(.semibold))
                    .font(.bodySmall)
                    .foregroundStyle(Theme.text2)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { showDescription = true }

            // channel row
            HStack(spacing: 12) {
                Avatar(url: w?.avatar ?? video.avatar, size: 40)
                HStack(spacing: 8) {
                    Text(w?.channel ?? video.channel).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(1)
                    if let subs = w?.subscribers, !subs.isEmpty {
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

            // action pills
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    HStack(spacing: 0) {
                        PillContent(icon: "hand.thumbsup", title: w?.likes ?? "")
                        Rectangle().fill(Theme.divider).frame(width: 1, height: 20)
                        PillContent(icon: "hand.thumbsdown", title: "")
                    }
                    .pillBackground()
                    ShareLink(item: URL(string: "https://youtu.be/\(video.id)")!) {
                        PillContent(icon: "arrowshape.turn.up.right", title: "Share").pillBackground()
                    }
                    PillContent(icon: "arrow.down.to.line", title: "Download").pillBackground()
                    PillContent(icon: "text.badge.plus", title: "Save").pillBackground()
                    PillContent(icon: "clock", title: "Watch later").pillBackground()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)

            // comments teaser
            if let count = w?.comment_count, !count.isEmpty {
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

            // related videos, the same cards as Home
            if let related = w?.related {
                LazyVStack(spacing: 0) {
                    ForEach(related) { v in
                        VideoCard(video: v) { model.open(v) }
                    }
                }
                .padding(.top, 8)
            } else {
                ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(.top, 32)
            }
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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(watch?.title ?? video?.title ?? "").font(.titleMedium).foregroundStyle(Theme.text)
                    HStack {
                        stat(watch?.likes ?? "", "Likes")
                        stat(watch?.views ?? video?.views ?? "", "Views")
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

/// The classic mini player: a 64pt bar above the bottom navigation with the video,
/// title and channel, play/pause and close, and a 2pt progress line.
struct MiniPlayer: View {
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        if let video = model.video {
            HStack(spacing: 0) {
                PlayerSurface(model: model)
                    .frame(width: 113.8, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.watch?.title ?? video.title).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(1)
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
            .overlay(alignment: .bottomLeading) {
                GeometryReader { g in
                    Theme.accent.frame(width: g.size.width * model.progress, height: 2)
                }
                .frame(height: 2)
            }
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
