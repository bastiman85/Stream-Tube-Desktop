import SwiftUI

/// Return YouTube Dislike (Android `rydItems`): dislike counts on the watch page and,
/// with "Dislikes on Shorts", on the Shorts rail.
struct DislikeSettings: View {
    @AppStorage(RYDPrefs.enabled) private var enabled = true
    @AppStorage(RYDPrefs.percentage) private var percentage = false
    @AppStorage(RYDPrefs.shorts) private var shorts = true
    @Environment(\.openURL) private var openURL

    var body: some View {
        PrefToggle(title: "Show dislikes", on: "Dislike counts appear next to the dislike button", off: "Dislike counts are hidden", value: $enabled)
        PrefToggle(title: "Show as percentage", on: "Dislikes show as a percentage of votes", off: "Dislikes show as a number", value: $percentage, enabled: enabled)
        PrefToggle(title: "Dislikes on Shorts", on: "Shorts show dislike counts", off: "Shorts show no dislike count", value: $shorts, enabled: enabled)
        PrefAction(title: "About", summary: "Dislike counts come from returnyoutubedislikeapi.com. They're estimated from archived data and extension users' votes, so they aren't exact.", icon: "arrow.up.right") {
            openURL(URL(string: "https://returnyoutubedislike.com")!)
        }
    }
}
