import SwiftUI

/// Home (Android `ui/screens/home/HomeScreen.kt`): the top bar, the topic chips and a
/// feed of video cards. Signed out with nothing watched yet, the Android app ends up
/// at video searches for each chip; that is all the prototype has, so it does the same.
struct HomeView: View {
    var openSearch: () -> Void
    @EnvironmentObject private var model: PlayerModel
    @State private var chip = 0
    @State private var feeds: [Int: [Video]] = [:]
    @State private var error: String?

    /// chip title and the search the Android app falls back to for it
    private let chips = [
        ("All", "popular videos"),
        ("Gaming", "gaming"),
        ("Music", "music"),
        ("Podcasts", "podcast"),
        ("Live", "live now"),
        ("Movies & trailers", "official trailer"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            MainTopBar(openSearch: openSearch)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(chips.indices, id: \.self) { i in
                        ChipView(title: chips[i].0, selected: i == chip)
                            .onTapGesture { chip = i }
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            .padding(.bottom, 8)

            ScrollView {
                if let videos = feeds[chip] {
                    LazyVStack(spacing: 0) {
                        ForEach(videos) { v in
                            VideoCard(video: v) { model.open(v) }
                        }
                    }
                } else if let error {
                    ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
                }
            }
            .refreshable { await load(force: true) }
        }
        .task(id: chip) { await load(force: false) }
    }

    private func load(force: Bool) async {
        let i = chip
        guard force || feeds[i] == nil else { return }
        error = nil
        do {
            feeds[i] = try await Core.search(chips[i].1)
        } catch {
            if feeds[i] == nil { self.error = error.localizedDescription }
        }
    }
}

/// A card's shape in the skeleton colour while the feed loads.
struct SkeletonCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 12).fill(Theme.skeleton).aspectRatio(16 / 9, contentMode: .fit).padding(.horizontal, 12)
            HStack(alignment: .top, spacing: 6) {
                Circle().fill(Theme.skeleton).frame(width: 36, height: 36).frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(height: 14)
                    RoundedRectangle(cornerRadius: 4).fill(Theme.skeleton).frame(width: 160, height: 12)
                }
                .padding(.top, 10).padding(.trailing, 40)
            }
            .padding(.leading, 6).padding(.top, 6)
        }
        .padding(.bottom, 20)
    }
}
