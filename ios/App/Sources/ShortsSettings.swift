import SwiftUI

/// Shorts setting keys (Android `K.shorts*`). "Hide Shorts" is `FeedPrefs.hideShorts`.
enum ShortsPrefs {
    static let autoAdvance = "shortsAutoAdvance"
}

/// Shorts (Android `shortsItems`). Not here yet: "Full screen Shorts" (the bottom
/// navigation is RootView's), "Open Shorts in the regular player" (feeds always open
/// Shorts in the regular player; there is no Shorts viewer to open them in) and
/// "Dislikes on Shorts" (needs Return YouTube Dislike).
struct ShortsSettings: View {
    @AppStorage(ShortsPrefs.autoAdvance) private var autoAdvance = false
    @AppStorage(FeedPrefs.hideShorts) private var hideShorts = false

    var body: some View {
        PrefToggle(title: "Play next automatically", on: "The next Short plays when one ends", off: "Shorts loop until you swipe", value: $autoAdvance)
        PrefToggle(title: "Hide Shorts", on: "Shorts are hidden from feeds and search", off: "Shorts are shown", value: $hideShorts)
    }
}
