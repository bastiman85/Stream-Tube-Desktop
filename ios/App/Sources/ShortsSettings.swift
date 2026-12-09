import SwiftUI

/// Shorts setting keys (Android `K.shorts*`). "Hide Shorts" is `FeedPrefs.hideShorts`,
/// "Dislikes on Shorts" `RYDPrefs.shorts`.
enum ShortsPrefs {
    static let autoAdvance = "shortsAutoAdvance"
    static let fullscreen = "shortsFullscreen"
}

/// Shorts (Android `shortsItems`). Not here yet: "Open Shorts in the regular player"
/// (feeds always open Shorts in the regular player; there is no Shorts viewer to open
/// them in).
struct ShortsSettings: View {
    @AppStorage(ShortsPrefs.autoAdvance) private var autoAdvance = false
    @AppStorage(ShortsPrefs.fullscreen) private var fullscreen = false
    @AppStorage(RYDPrefs.enabled) private var rydEnabled = true
    @AppStorage(RYDPrefs.shorts) private var rydShorts = true
    @AppStorage(FeedPrefs.hideShorts) private var hideShorts = false

    var body: some View {
        PrefToggle(title: "Play next automatically", on: "The next Short plays when one ends", off: "Shorts loop until you swipe", value: $autoAdvance)
        PrefToggle(title: "Full screen Shorts", on: "The navigation bar and system bars hide while you watch Shorts; go back to leave", off: "The navigation bar stays below Shorts", value: $fullscreen)
        PrefToggle(title: "Dislikes on Shorts", on: "Return YouTube Dislike counts show on Shorts", off: "Shorts show no dislike count", value: $rydShorts, enabled: rydEnabled)
        PrefToggle(title: "Hide Shorts", on: "Shorts are hidden from feeds and search", off: "Shorts are shown", value: $hideShorts)
    }
}
