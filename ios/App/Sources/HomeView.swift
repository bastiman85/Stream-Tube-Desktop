import SwiftUI

/// Home (Android `ui/screens/home/HomeScreen.kt`): the top bar, the topic chips and a
/// feed of video cards. Signed in, "All" is the account's own home feed. Signed out
/// with nothing watched yet, the Android app ends up at video searches for each chip;
/// that is all the prototype has then, so it does the same.
struct HomeView: View {
    var openSearch: () -> Void
    @EnvironmentObject private var model: PlayerModel
    @EnvironmentObject private var account: Account
    @AppStorage(ContentLocale.languageKey) private var language = ""
    @AppStorage(ContentLocale.regionKey) private var region = ""
    @StateObject private var home = SignedInList()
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
            // a horizontal scroll view draws into the side safe area: keep its chips clear of
            // the camera and a side status bar (the iPhone Duo's front screen)
            .clipped()
            .padding(.bottom, 8)

            if chip == 0 && account.signedIn {
                VideoFeed(list: home, empty: "Your home feed is empty.")
            } else {
                searchFeed
            }
        }
        .task(id: chip) { await load(force: false) }
        // a new account, content language or region: everything loads again
        .task(id: "\(account.info?.name ?? "")|\(language)|\(region)") {
            feeds = [:]
            home.reset()
            // signed out again: "All" goes back to its search
            guard account.signedIn else { return await load(force: false) }
            await home.load(account) { try await Core.home($0) }
        }
    }

    private var searchFeed: some View {
        ScrollView {
            if let videos = feeds[chip] {
                VideoGrid(videos: videos)
            } else if let error {
                ContentUnavailableView("Couldn't load", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
            }
        }
        .refreshable { await load(force: true) }
        .underSideBar()
    }

    private func load(force: Bool) async {
        let i = chip
        guard force || feeds[i] == nil, !(i == 0 && account.signedIn) else { return }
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
