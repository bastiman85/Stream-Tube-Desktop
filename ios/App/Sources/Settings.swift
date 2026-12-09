import SwiftUI

/// The content language and region YouTube answers in (Android Settings > General >
/// Content language). Empty means the device's.
enum ContentLocale {
    static let languageKey = "contentLanguage"
    static let regionKey = "region"

    /// Android's `LANGUAGES`.
    static let languages: [(String, String)] = [
        ("", "Device language"), ("en", "English"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"), ("it", "Italiano"),
        ("pt", "Português"), ("ru", "Русский"), ("uk", "Українська"), ("pl", "Polski"), ("nl", "Nederlands"), ("tr", "Türkçe"),
        ("ar", "العربية"), ("hi", "हिन्दी"), ("ja", "日本語"), ("ko", "한국어"), ("zh-CN", "中文 (简体)"), ("zh-TW", "中文 (繁體)"),
        ("id", "Bahasa Indonesia"), ("vi", "Tiếng Việt"), ("th", "ไทย"), ("sv", "Svenska"),
    ]

    /// Android's `REGIONS`.
    static let regions: [(String, String)] = [
        ("", "Automatic"), ("US", "United States"), ("GB", "United Kingdom"), ("IN", "India"), ("CA", "Canada"), ("AU", "Australia"),
        ("DE", "Germany"), ("FR", "France"), ("ES", "Spain"), ("IT", "Italy"), ("NL", "Netherlands"), ("PL", "Poland"), ("SE", "Sweden"),
        ("BR", "Brazil"), ("MX", "Mexico"), ("AR", "Argentina"), ("JP", "Japan"), ("KR", "South Korea"), ("TW", "Taiwan"),
        ("RU", "Russia"), ("UA", "Ukraine"), ("TR", "Turkey"), ("ID", "Indonesia"), ("PH", "Philippines"), ("VN", "Vietnam"),
        ("TH", "Thailand"), ("EG", "Egypt"), ("SA", "Saudi Arabia"), ("ZA", "South Africa"), ("NG", "Nigeria"),
    ]

    /// The language and region in effect: the chosen ones, else the device's.
    static var resolved: (hl: String, gl: String) {
        let d = UserDefaults.standard
        var hl = d.string(forKey: languageKey) ?? ""
        if hl.isEmpty {
            let lang = Locale.current.language
            hl = lang.languageCode?.identifier ?? "en"
            if hl == "zh" { hl = lang.script?.identifier == "Hant" ? "zh-TW" : "zh-CN" }
        }
        var gl = d.string(forKey: regionKey) ?? ""
        if gl.isEmpty { gl = Locale.current.region?.identifier ?? "US" }
        return (hl, gl)
    }

    /// Hands the language and region to the core; at launch and on every change.
    static func apply() {
        let (hl, gl) = resolved
        Core.setLocale(hl, gl)
    }
}

/// Settings (Android `SettingsScreen`): the account, then a category list, each on its
/// own page.
struct SettingsSheet: View {
    @EnvironmentObject private var account: Account
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NavigationLink {
                        AccountScreen().navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        HStack(spacing: 16) {
                            if let info = account.info {
                                Avatar(url: info.avatar ?? "", size: 40)
                            } else {
                                Image(systemName: "person.crop.circle").font(.system(size: 24)).foregroundStyle(Theme.text2).frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.info?.name ?? "Sign in").font(.system(size: 16)).foregroundStyle(Theme.text)
                                Text(account.signedIn ? (account.info?.handle ?? "Signed in") : "Your home feed, subscriptions and playlists")
                                    .font(.bodySmall).foregroundStyle(Theme.text2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 14)).foregroundStyle(Theme.text2)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("settingsAccount")
                    Theme.divider.frame(height: 1).padding(.vertical, 4)
                    CategoryRow(icon: "paintpalette", title: "General", summary: "Theme, colors, layout, language and region") { GeneralSettings() }
                    CategoryRow(icon: "eye", title: "Feed & content", summary: "Hide Shorts, live, watched videos, channels and keywords") { FeedSettings() }
                    CategoryRow(icon: "play.circle", title: "Player", summary: "Quality, speed, autoplay and background play") { PlayerSettings() }
                    CategoryRow(icon: "hand.draw", title: "Gestures", summary: "Double tap, hold for speed, swipe controls") { GestureSettings() }
                    CategoryRow(icon: "captions.bubble", title: "Captions", summary: "Default language, size and background") { CaptionSettings() }
                    CategoryRow(icon: "play.rectangle.on.rectangle", title: "Shorts", summary: "Auto-advance and how Shorts open") { ShortsSettings() }
                    CategoryRow(icon: "nosign", title: "SponsorBlock", summary: "Skip sponsors, intros, reminders and more") { SponsorBlockSettings() }
                    CategoryRow(icon: "hand.thumbsdown", title: "Return YouTube Dislike", summary: "Show dislike counts") { DislikeSettings() }
                    CategoryRow(icon: "textformat", title: "DeArrow", summary: "Better titles and thumbnails from the community") { DeArrowSettings() }
                    CategoryRow(icon: "arrow.down.circle", title: "Downloads", summary: "Quality, audio only and Wi-Fi only") { DownloadSettings() }
                    CategoryRow(icon: "hand.raised", title: "History & privacy", summary: "Watch and search history") { PrivacySettings() }
                    CategoryRow(icon: "square.and.arrow.up", title: "Import & export", summary: "Backups of your settings and subscriptions") { BackupSettings() }
                    CategoryRow(icon: "network", title: "Network", summary: "IPv4 only and proxy") { NetworkSettings() }
                    CategoryRow(icon: "info.circle", title: "About", summary: "Version, libraries and reset") { AboutSettings() }
                }
            }
            .background(Theme.bg)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark").foregroundStyle(Theme.text) }
                }
            }
        }
    }
}

/// A category in the list (Android `SettingsCategory`): icon, title and summary.
private struct CategoryRow<Page: View>: View {
    let icon: String
    let title: String
    let summary: String
    @ViewBuilder var page: () -> Page

    var body: some View {
        NavigationLink {
            ScrollView { VStack(alignment: .leading, spacing: 0) { page() }.padding(.bottom, 24) }
                .background(Theme.bg)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 20) {
                Image(systemName: icon).font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                    Text(summary).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(2)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
    }
}

// MARK: building blocks (Android `PrefItem`)

/// `PrefItem.Group`: a section title in the accent link colour.
struct PrefGroup: View {
    let title: String
    var body: some View {
        Text(title).font(.labelLarge).foregroundStyle(Theme.link)
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 4)
    }
}

/// `PrefItem.Toggle`: a switch with a summary that follows its state.
struct PrefToggle: View {
    let title: String
    let on: String
    let off: String
    @Binding var value: Bool
    var enabled = true

    var body: some View {
        Toggle(isOn: $value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                Text(value ? on : off).font(.bodySmall).foregroundStyle(Theme.text2)
            }
        }
        .tint(Theme.accent)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .padding(.horizontal, 20).padding(.vertical, 10)
    }
}

/// `PrefItem.Choice`: the current choice under the title; a menu to change it.
struct PrefChoice<Value: Hashable>: View {
    let title: String
    let options: [(Value, String)]
    @Binding var value: Value
    var description: String?
    var leading: Color?
    var enabled = true

    var body: some View {
        Menu {
            Picker(title, selection: $value) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
        } label: {
            HStack(spacing: 14) {
                if let leading { Circle().fill(leading).frame(width: 12, height: 12) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
                    Text(options.first { $0.0 == value }?.1 ?? "").font(.bodySmall).foregroundStyle(Theme.link)
                    if let description { Text(description).font(.bodySmall).foregroundStyle(Theme.text2).multilineTextAlignment(.leading) }
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// `PrefItem.Action`: a tappable row; `destructive` in the error colour, `confirm` asks first.
struct PrefAction: View {
    let title: String
    var summary: String?
    var icon: String?
    var destructive = false
    var confirm: String?
    let action: () -> Void
    @State private var confirming = false

    var body: some View {
        Button { if confirm != nil { confirming = true } else { action() } } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16)).foregroundStyle(destructive ? Theme.error : Theme.text)
                    if let summary { Text(summary).font(.bodySmall).foregroundStyle(Theme.text2).multilineTextAlignment(.leading) }
                }
                Spacer()
                if let icon { Image(systemName: icon).font(.system(size: 16)).foregroundStyle(destructive ? Theme.error : Theme.text2) }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .alert(title, isPresented: $confirming) {
            Button(destructive ? "Delete" : "OK", role: destructive ? .destructive : nil, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirm ?? "")
        }
    }
}

/// A short paragraph under a setting.
struct PrefNote: View {
    let text: String
    var body: some View {
        Text(text).font(.bodySmall).foregroundStyle(Theme.text2)
            .padding(.horizontal, 20).padding(.vertical, 6)
    }
}

// MARK: pages

/// General (Android `generalItems`): appearance, layout, and the content language and
/// region. Left out: "Material You colors" (Android only: colours from the wallpaper).
struct GeneralSettings: View {
    @AppStorage(Appearance.themeKey) private var theme = "system"
    @AppStorage(Appearance.pureBlackKey) private var pureBlack = false
    @AppStorage(Appearance.accentKey) private var accent = Int(Appearance.defaultAccent)
    @AppStorage(Appearance.roundedThumbnailsKey) private var rounded = true
    @AppStorage(LayoutPrefs.startPage) private var startPage = "home"
    @AppStorage(LayoutPrefs.gridColumns) private var columns = 0
    @AppStorage(LayoutPrefs.showNavLabels) private var navLabels = true
    @AppStorage(ContentLocale.languageKey) private var language = ""
    @AppStorage(ContentLocale.regionKey) private var region = ""

    var body: some View {
        PrefGroup(title: "Appearance")
        PrefChoice(title: "Theme", options: Appearance.themes, value: $theme)
        PrefToggle(title: "Pure black dark theme", on: "Uses true black backgrounds, which saves power on OLED screens",
                   off: "Uses YouTube's dark gray", value: $pureBlack, enabled: theme != "light")
        AccentPicker(selected: $accent)
        PrefToggle(title: "Rounded thumbnails", on: "Thumbnails have rounded corners", off: "Thumbnails reach the screen edges", value: $rounded)
            .onChange(of: theme) { Appearance.apply() }
            .onChange(of: pureBlack) { Appearance.apply() }
            .onChange(of: accent) { Appearance.apply() }
        PrefGroup(title: "Layout")
        PrefChoice(title: "Start page", options: LayoutPrefs.startPages, value: $startPage, description: "The tab Stream Tube opens on.")
        PrefChoice(title: "Grid columns", options: LayoutPrefs.columns, value: $columns,
                   description: "Automatic fits as many columns as the screen width allows.")
        PrefToggle(title: "Navigation bar labels", on: "Labels are shown under the icons", off: "Only icons are shown", value: $navLabels)
        PrefGroup(title: "Content language")
        PrefChoice(title: "YouTube language", options: ContentLocale.languages, value: $language,
                   description: "Language of titles, dates and YouTube's text.")
        PrefChoice(title: "Region", options: ContentLocale.regions, value: $region,
                   description: "Changes trending, Explore and search results.")
            .onChange(of: language) { ContentLocale.apply() }
            .onChange(of: region) { ContentLocale.apply() }
    }
}

/// Android's `AccentPicker`: the accent colours as a row of circles, a check on the chosen one.
private struct AccentPicker: View {
    @Binding var selected: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Accent color").font(.system(size: 16)).foregroundStyle(Theme.text)
            Text(Appearance.accents.first { Int($0.0) == selected }?.1 ?? "Custom").font(.bodySmall).foregroundStyle(Theme.text2)
            HStack(spacing: 12) {
                ForEach(Appearance.accents, id: \.0) { hex, name in
                    let chosen = Int(hex) == selected
                    Button { selected = Int(hex) } label: {
                        Circle().fill(Color(hex: hex))
                            .padding(4)
                            .overlay(Circle().strokeBorder(chosen ? Theme.text : .clear, lineWidth: 2))
                            .overlay { if chosen { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.onAccent(hex)) } }
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(.top, 10)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}

/// SponsorBlock (Android `sponsorBlockItems`).
struct SponsorBlockSettings: View {
    @AppStorage(SBPrefs.enabled) private var enabled = true
    @AppStorage(SBPrefs.showToast) private var showToast = true
    @AppStorage(SBPrefs.minDuration) private var minDuration = 0.0
    @AppStorage(SBPrefs.userId) private var userId = ""
    @AppStorage(SBPrefs.server) private var server = ""
    @State private var stats: SponsorBlock.UserInfo?
    @State private var statsError = false
    @State private var confirmNewId = false
    @State private var copied = false

    var body: some View {
        PrefToggle(title: "Enable SponsorBlock", on: "Segments are skipped or shown as you choose below", off: "SponsorBlock is off", value: $enabled)
        PrefNote(text: "SponsorBlock is a crowdsourced database of sponsor segments, intros and other parts of videos you may want to skip. Videos are looked up by a short hash prefix, so the server never learns what you watch.")
        PrefGroup(title: "Segments")
        ForEach(SbCategory.allCases) { cat in
            CategoryChoice(category: cat, enabled: enabled)
        }
        PrefGroup(title: "Behavior")
        PrefToggle(title: "Show skip notifications", on: "A message with Undo appears after a skip", off: "Segments are skipped silently", value: $showToast, enabled: enabled)
        PrefChoice(title: "Minimum segment duration", options: [0.0, 1, 2, 3, 5, 10].map { ($0, $0 == 0 ? "No minimum" : "\(Int($0)) seconds") },
                   value: $minDuration, description: "Shorter segments are ignored.", enabled: enabled)
        PrefGroup(title: "Your contributions")
        statsView
        PrefAction(title: copied ? "Copied" : "Private user ID", summary: "Tap to copy. Keep it secret: it lets anyone submit as you.", icon: "doc.on.doc") {
            UIPasteboard.general.string = userId
            copied = true
        }
        PrefAction(title: "Generate a new ID", summary: "Starts fresh stats", icon: "arrow.clockwise") { confirmNewId = true }
            .confirmationDialog("Your current ID will be replaced. Copy it first if you want to keep your stats.", isPresented: $confirmNewId, titleVisibility: .visible) {
                Button("Generate a new ID", role: .destructive) { userId = SponsorBlock.newUserId(); stats = nil }
            }
        VStack(alignment: .leading, spacing: 4) {
            Text("Server").font(.system(size: 16)).foregroundStyle(Theme.text)
            TextField(SBPrefs.defaultServer, text: $server)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .font(.system(size: 14)).foregroundStyle(Theme.text)
                .padding(10).background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .task {
            if userId.isEmpty { userId = SponsorBlock.newUserId() }
            await loadStats()
        }
    }

    @ViewBuilder private var statsView: some View {
        Group {
            if let s = stats {
                if s.segmentCount == 0 {
                    Text("No submissions yet for this ID. Segments you submit will count here.").font(.system(size: 14)).foregroundStyle(Theme.text2)
                } else {
                    HStack(spacing: 8) {
                        StatTile(label: "Segments", value: "\(s.segmentCount)")
                        StatTile(label: "Skips by others", value: "\(s.viewCount)")
                        StatTile(label: "Time saved", value: s.minutesSaved >= 60 ? String(format: "%.1f h", s.minutesSaved / 60) : "\(Int(s.minutesSaved)) min")
                    }
                }
            } else if statsError {
                HStack {
                    Text("Couldn't load stats").font(.system(size: 14)).foregroundStyle(Theme.text)
                    Spacer()
                    Button("Retry") { Task { await loadStats() } }.font(.labelLarge)
                }
            } else {
                Text("Loading your stats…").font(.system(size: 14)).foregroundStyle(Theme.text2)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func loadStats() async {
        statsError = false
        do { stats = try await SponsorBlock.userInfo(userId) } catch { statsError = true }
    }
}

/// One category's action, with its colour (Android: `PrefItem.Choice` with `leading`).
private struct CategoryChoice: View {
    let category: SbCategory
    let enabled: Bool
    @AppStorage private var action: String

    init(category: SbCategory, enabled: Bool) {
        self.category = category
        self.enabled = enabled
        _action = AppStorage(wrappedValue: category.defaultAction.rawValue, "sb_\(category.rawValue)")
    }

    var body: some View {
        PrefChoice(title: category.label, options: SegmentAction.allCases.map { ($0.rawValue, $0.label) }, value: $action,
                   description: category.description, leading: category.color, enabled: enabled)
    }
}

private struct StatTile: View {
    let label: String
    let value: String
    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.text)
            Text(label).font(.bodySmall).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(Theme.chip, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// History & privacy (Android `privacyItems`). The watch history list is the account's on
/// YouTube; what this device keeps is which videos were watched (for "Hide watched videos")
/// and where they were left.
struct PrivacySettings: View {
    @AppStorage(HistoryReporter.settingKey) private var saveHistory = true
    @AppStorage(SearchHistory.settingKey) private var saveSearches = true

    var body: some View {
        PrefGroup(title: "Watch history")
        PrefToggle(title: "Save watch history", on: "Signed in, what you watch goes to your YouTube history",
                   off: "Watch history is paused", value: $saveHistory)
        PrefAction(title: "Clear watch history", summary: "Removes every watched video and resume position kept on this device",
                   icon: "trash", destructive: true,
                   confirm: "The watched videos and resume positions on this device will be deleted. This can't be undone. Your YouTube account's watch history isn't changed: remove videos from it in You > History.") {
            WatchedVideos.clear()
            Toast.show("Watch history cleared")
        }
        PrefGroup(title: "Search history")
        PrefToggle(title: "Save search history", on: "Searches are suggested again later", off: "Searches aren't saved", value: $saveSearches)
        PrefAction(title: "Clear search history", icon: "trash", destructive: true, confirm: "All saved searches will be deleted.") {
            SearchHistory.clear()
            Toast.show("Search history cleared")
        }
        PrefNote(text: "Your watch and search history, settings and downloads stay on this device. Signed in, the account's history, subscriptions and playlists are YouTube's. Video pages are fetched straight from YouTube; SponsorBlock and DeArrow use hash prefixes so they don't learn what you watch.")
            .padding(.vertical, 10)
    }
}

/// Downloads (Android `downloadItems`): the default quality, audio only, Wi-Fi only, and
/// the Downloads page.
struct DownloadSettings: View {
    @AppStorage(DownloadPrefs.quality) private var quality = DownloadPrefs.defaultQuality
    @AppStorage(DownloadPrefs.audioOnly) private var audioOnly = false
    @AppStorage(DownloadPrefs.wifiOnly) private var wifiOnly = false
    @State private var showDownloads = false

    var body: some View {
        PrefChoice(title: "Default quality", options: DownloadPrefs.qualities, value: $quality,
                   description: "Video and audio are downloaded separately and joined into one MP4.")
        PrefToggle(title: "Audio only by default", on: "Downloads save just the audio (M4A)", off: "Downloads save video with audio", value: $audioOnly)
        PrefToggle(title: "Download on Wi-Fi only", on: "Downloads wait for an unmetered network", off: "Downloads use any network", value: $wifiOnly)
            .onChange(of: wifiOnly) { DownloadStore.shared.applyNetworkRule() }
        PrefAction(title: "Open downloads", icon: "arrow.right") { showDownloads = true }
            .accessibilityIdentifier("openDownloads")
            .navigationDestination(isPresented: $showDownloads) { DownloadsView() }
    }
}
