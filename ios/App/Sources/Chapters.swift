import SwiftUI

/// The watch page's chapter row (Android `WatchDetails`' "chapters" item): "Chapters" with
/// "View all", then a sideways row of 150pt cards; a card jumps to its chapter.
struct ChaptersShelf: View {
    @EnvironmentObject private var model: PlayerModel
    let chapters: [Chapter]
    let video: Video
    let onViewAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Chapters").font(.titleSmall).foregroundStyle(Theme.text)
                Spacer()
                Button("View all", action: onViewAll).font(.labelLarge).foregroundStyle(Theme.link)
                    .padding(.vertical, 8)
            }
            .padding(.horizontal, 12)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 8) {
                    ForEach(chapters, id: \.self) { ch in
                        VStack(alignment: .leading, spacing: 0) {
                            ChapterThumbnail(chapter: ch, video: video)
                                .frame(width: 150, height: 150 * 9 / 16)
                            Text(ch.title).font(.bodySmall).foregroundStyle(Theme.text).lineLimit(2)
                                .padding(.top, 4)
                            Text(PlayerControls.time(ch.start)).font(.labelSmall).foregroundStyle(Theme.link)
                        }
                        .frame(width: 150, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.seek(to: ch.start) }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            // a horizontal scroll view draws into the side safe area (the iPhone Duo's front screen)
            .clipped()
        }
        .padding(.top, 4).padding(.bottom, 8)
    }
}

/// The chapters panel (Android `ChaptersPanel`): every chapter with its picture and start
/// time, the one playing highlighted; a tap jumps to it. Over the watch page under the
/// player, or a sheet in fullscreen.
struct ChaptersPanel: View {
    @EnvironmentObject private var model: PlayerModel
    /// closes the panel when it isn't a sheet (the watch page's, under the player)
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chapters = model.watch?.chapters ?? []
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Chapters").font(.titleLarge).foregroundStyle(Theme.text)
                Spacer()
                Button { if let onClose { onClose() } else { dismiss() } } label: {
                    Image(systemName: "xmark").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
            }
            .padding(.leading, 16).padding(.trailing, 4).padding(.top, 12)
            Theme.divider.frame(height: 1)
            if let video = model.video {
                ChapterList(chapters: chapters, video: video)
            }
        }
        .background(Theme.bg)
    }
}

/// The panel's list: the only part that redraws with the time (`PlayerClock`).
private struct ChapterList: View {
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var clock: PlayerClock
    let chapters: [Chapter]
    let video: Video

    var body: some View {
        let current = chapters.lastIndex { $0.start <= clock.position }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { i, ch in
                        HStack(spacing: 12) {
                            ChapterThumbnail(chapter: ch, video: video)
                                .frame(width: 112, height: 63)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ch.title).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(PlayerControls.time(ch.start))
                                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                    .foregroundStyle(Theme.link)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Theme.link.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(i == current ? Theme.accent.opacity(0.12) : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture { model.seek(to: ch.start) }
                        .id(i)
                    }
                }
                .padding(.vertical, 8)
            }
            // Android opens the list one row above the chapter playing
            .onAppear { if let current { proxy.scrollTo(max(current - 1, 0), anchor: .top) } }
        }
    }
}

/// A chapter's picture, else the video's thumbnail, with 8pt corners.
private struct ChapterThumbnail: View {
    let chapter: Chapter
    let video: Video

    var body: some View {
        let url = !chapter.thumbnail.isEmpty ? chapter.thumbnail
            : !video.thumbnail.isEmpty ? video.thumbnail : "https://i.ytimg.com/vi/\(video.id)/hqdefault.jpg"
        Theme.skeleton
            .overlay { AsyncImage(url: URL(string: url)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton } }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The seek bar's gaps where chapters start (Android `Seekbar`: 2dp cuts in the track).
struct ChapterCuts: Shape {
    /// where chapters start, as fractions of the length
    let starts: [Double]
    var gap: CGFloat = 2

    func path(in rect: CGRect) -> Path {
        var p = Path()
        var x = rect.minX
        for f in starts {
            let c = rect.minX + rect.width * f
            if c - gap / 2 > x { p.addRect(CGRect(x: x, y: rect.minY, width: c - gap / 2 - x, height: rect.height)) }
            x = max(x, c + gap / 2)
        }
        if rect.maxX > x { p.addRect(CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: rect.height)) }
        return p
    }
}
