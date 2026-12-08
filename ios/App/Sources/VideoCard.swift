import SwiftUI

/// The Android app's `VideoCard` (`ui/components/VideoCards.kt`): a padded 16:9 thumbnail
/// with 12pt corners and the duration badge, then avatar, title and meta line, and ⋮.
struct VideoCard: View {
    let video: Video
    var onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Thumbnail(video: video)
                .padding(.horizontal, 12)
            HStack(alignment: .top, spacing: 6) {
                Avatar(url: video.avatar, size: 36)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
                        .font(.system(size: 15, weight: .medium))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(video.meta)
                        .font(.bodySmall)
                        .foregroundStyle(Theme.text2)
                        .lineLimit(2)
                }
                .padding(.top, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    ShareLink(item: URL(string: "https://youtu.be/\(video.id)")!) { Label("Share", systemImage: "arrowshape.turn.up.right") }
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
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .overlay(alignment: .bottomTrailing) { DurationBadge(video: video).padding(6) }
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
    /// a card came on screen (to load more near the end)
    var onAppear: (Video) -> Void = { _ in }
    @EnvironmentObject private var model: PlayerModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 0, alignment: .top)], spacing: 0) {
            ForEach(videos) { v in
                VideoCard(video: v) { model.open(v) }
                    .onAppear { onAppear(v) }
            }
        }
    }
}
