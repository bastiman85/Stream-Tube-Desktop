import SwiftUI

/// The Feed & content settings' keys (Android `K.homeFeed`, `K.hideShorts` ...).
enum FeedPrefs {
    /// "foryou" or "subscriptions"
    static let homeFeed = "homeFeed"
    static let hideExplore = "hideExplore"
    static let hideShorts = "hideShorts"
    static let hideShortsNavButton = "hideShortsNavButton"
    static let hideLive = "hideLive"
    static let hideUpcoming = "hideUpcoming"
    static let hideWatched = "hideWatched"
    static let hideChannelAvatars = "hideChannelAvatars"
    static let hideViewCounts = "hideViewCounts"
    static let hideSubscriberCounts = "hideSubscriberCounts"
    static let hideComments = "hideComments"
    static let hideRelated = "hideRelated"
    static let hideDescription = "hideDescription"
    static let hideChapters = "hideChapters"
    /// a JSON array of strings
    static let blockedKeywords = "blockedKeywords"
    /// a JSON array of `BlockedChannel`
    static let blockedChannels = "blockedChannels"

    static let feeds = [("foryou", "For you"), ("subscriptions", "Subscriptions only")]
    static let feedDescriptions = [
        "foryou": "Related to what you watch, mixed with new uploads from subscriptions",
        "subscriptions": "Only the latest videos from channels you follow",
    ]

    static func decode<T: Decodable>(_ raw: String) -> [T] {
        (try? JSONDecoder().decode([T].self, from: Data(raw.utf8))) ?? []
    }

    static func encode<T: Encodable>(_ list: [T]) -> String {
        (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

/// A channel whose videos are hidden (Android `BlockedChannel`). Cards without a channel
/// id are matched by name.
struct BlockedChannel: Codable, Hashable {
    let id: String
    let name: String

    func matches(_ v: Video) -> Bool {
        if !id.isEmpty && !v.channel_id.isEmpty { return id == v.channel_id }
        return !name.isEmpty && name.caseInsensitiveCompare(v.channel) == .orderedSame
    }
}

extension Video {
    /// The length in seconds, from `m:ss` or `h:mm:ss`.
    var seconds: Int? {
        let parts = length.split(separator: ":").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count == length.split(separator: ":").count else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// The core leaves out Shorts shelves and Shorts cards; what gets through is told by a
    /// Short's length (a minute at most) or its #shorts tag.
    var isShort: Bool {
        if let s = seconds, s <= 60 { return true }
        return title.localizedCaseInsensitiveContains("#shorts")
    }

    /// Scheduled (an upcoming live stream or a premiere): not live and no length yet.
    var isUpcoming: Bool {
        guard !is_live else { return false }
        if length.isEmpty { return true }
        let meta = "\(views) \(published)".lowercased()
        return meta.contains("waiting") || meta.contains("premiere") || meta.contains("scheduled")
    }
}

/// Which content filters a list of videos gets (Android `ContentFilter`): feeds get all of
/// them, search all but watched videos (as on Android), other lists none.
enum Filtering {
    case off, feed, search
}

/// Android's `ContentFilter`: hidden Shorts, live, upcoming and watched videos, blocked
/// channels and blocked keywords.
struct ContentFilter {
    var hideShorts = false
    var hideLive = false
    var hideUpcoming = false
    var watched: Set<String> = []
    var keywords: [String] = []
    var channels: [BlockedChannel] = []

    func allows(_ v: Video) -> Bool {
        if channels.contains(where: { $0.matches(v) }) { return false }
        if hideShorts && v.isShort { return false }
        if hideLive && v.is_live { return false }
        if hideUpcoming && v.isUpcoming { return false }
        if watched.contains(v.id) { return false }
        if !keywords.isEmpty {
            let t = v.title.lowercased()
            let c = v.channel.lowercased()
            if keywords.contains(where: { t.contains($0) || c.contains($0) }) { return false }
        }
        return true
    }
}

/// Feed & content (Android `contentItems`).
struct FeedSettings: View {
    @AppStorage(FeedPrefs.homeFeed) private var homeFeed = "foryou"
    @AppStorage(FeedPrefs.hideExplore) private var hideExplore = false
    @AppStorage(FeedPrefs.hideShorts) private var hideShorts = false
    @AppStorage(FeedPrefs.hideShortsNavButton) private var hideShortsNavButton = false
    @AppStorage(FeedPrefs.hideLive) private var hideLive = false
    @AppStorage(FeedPrefs.hideUpcoming) private var hideUpcoming = false
    @AppStorage(FeedPrefs.hideWatched) private var hideWatched = false
    @AppStorage(FeedPrefs.hideChannelAvatars) private var hideChannelAvatars = false
    @AppStorage(FeedPrefs.hideViewCounts) private var hideViewCounts = false
    @AppStorage(FeedPrefs.hideSubscriberCounts) private var hideSubscriberCounts = false
    @AppStorage(FeedPrefs.hideComments) private var hideComments = false
    @AppStorage(FeedPrefs.hideRelated) private var hideRelated = false
    @AppStorage(FeedPrefs.hideDescription) private var hideDescription = false
    @AppStorage(FeedPrefs.hideChapters) private var hideChapters = false

    var body: some View {
        PrefGroup(title: "Home")
        PrefChoice(title: "Home feed", options: FeedPrefs.feeds, value: $homeFeed, description: FeedPrefs.feedDescriptions[homeFeed])
        PrefToggle(title: "Hide Explore chips", on: "Home shows only All and Recently uploaded", off: "Home shows Gaming, Music, Podcasts, Live and Movies", value: $hideExplore)
        PrefGroup(title: "Hidden videos")
        PrefToggle(title: "Hide Shorts", on: "Shorts are hidden from feeds, search and the Shorts shelf", off: "Shorts are shown", value: $hideShorts)
        PrefToggle(title: "Hide Shorts button", on: "The Shorts tab is removed from the navigation bar", off: "The Shorts tab is shown", value: $hideShortsNavButton)
        PrefToggle(title: "Hide live streams", on: "Live streams are hidden from feeds", off: "Live streams are shown", value: $hideLive)
        PrefToggle(title: "Hide upcoming / premieres", on: "Scheduled videos are hidden", off: "Scheduled videos are shown", value: $hideUpcoming)
        PrefToggle(title: "Hide watched videos", on: "Videos in your history are hidden from feeds", off: "Watched videos show a progress bar", value: $hideWatched)
        PrefGroup(title: "Video details")
        PrefToggle(title: "Hide channel avatars", on: "Feeds show no channel pictures", off: "Channel pictures are shown", value: $hideChannelAvatars)
        PrefToggle(title: "Hide view counts", on: "View counts are hidden", off: "View counts are shown", value: $hideViewCounts)
        PrefToggle(title: "Hide subscriber counts", on: "Subscriber counts are hidden", off: "Subscriber counts are shown", value: $hideSubscriberCounts)
        PrefGroup(title: "Watch page")
        PrefToggle(title: "Hide comments", on: "The comments section is hidden", off: "Comments are shown", value: $hideComments)
        PrefToggle(title: "Hide related videos", on: "No suggestions under the video", off: "Related videos are shown", value: $hideRelated)
        PrefToggle(title: "Hide description", on: "The description box is hidden", off: "The description box is shown", value: $hideDescription)
        PrefToggle(title: "Hide chapters", on: "Chapters are hidden from the page and the seek bar", off: "Chapters are shown", value: $hideChapters)
        PrefGroup(title: "Filters")
        BlockedKeywords()
        BlockedChannels()
    }
}

/// Android `BlockedKeywords`: a field to add one, and the list as chips that remove it.
private struct BlockedKeywords: View {
    @AppStorage(FeedPrefs.blockedKeywords) private var raw = ""
    @State private var text = ""

    private var keywords: [String] { FeedPrefs.decode(raw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Blocked keywords").font(.system(size: 16)).foregroundStyle(Theme.text)
            Text("Videos whose title or channel contains one of these are hidden.").font(.bodySmall).foregroundStyle(Theme.text2)
            HStack(spacing: 8) {
                TextField("", text: $text, prompt: Text("Add a keyword").foregroundColor(Theme.text2))
                    .font(.system(size: 14)).foregroundStyle(Theme.text)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("blockedKeywordField")
                Button("Add", action: add)
                    .font(.labelLarge)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("blockedKeywordAdd")
            }
            .padding(10).background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 8)
            if !keywords.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(keywords.sorted(), id: \.self) { k in
                        Button { remove(k) } label: {
                            HStack(spacing: 6) {
                                Text(k).font(.labelLarge)
                                Image(systemName: "xmark").font(.system(size: 11))
                            }
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(k)")
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func add() {
        let k = text.trimmingCharacters(in: .whitespaces)
        if !k.isEmpty && !keywords.contains(k) { raw = FeedPrefs.encode(keywords + [k]) }
        text = ""
    }

    private func remove(_ k: String) {
        raw = FeedPrefs.encode(keywords.filter { $0 != k })
    }
}

/// Android `BlockedChannels`: each blocked channel with Unblock.
private struct BlockedChannels: View {
    @AppStorage(FeedPrefs.blockedChannels) private var raw = ""

    var body: some View {
        let blocked: [BlockedChannel] = FeedPrefs.decode(raw)
        VStack(alignment: .leading, spacing: 2) {
            Text("Blocked channels").font(.system(size: 16)).foregroundStyle(Theme.text)
                .padding(.horizontal, 20)
            Text(blocked.isEmpty ? "Block channels from a video's menu or the channel page." : "Their videos are hidden everywhere.")
                .font(.bodySmall).foregroundStyle(Theme.text2)
                .padding(.horizontal, 20)
            ForEach(blocked, id: \.self) { b in
                HStack {
                    Text(b.name).font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer()
                    Button("Unblock") { raw = FeedPrefs.encode(blocked.filter { $0 != b }) }
                        .font(.labelLarge).foregroundStyle(Theme.link)
                }
                .padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 12)
            }
        }
        .padding(.vertical, 8)
    }
}

/// Lays its children out in rows, wrapping to the next when one is full.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            for (i, x) in zip(row.indices, row.xs) {
                subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row { var indices: [Int] = []; var xs: [CGFloat] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !row.indices.isEmpty && row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            row.xs.append(row.indices.isEmpty ? 0 : row.width + spacing)
            row.width = (row.xs.last ?? 0) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
