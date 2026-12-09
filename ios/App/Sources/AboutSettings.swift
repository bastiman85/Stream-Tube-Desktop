import SwiftUI

/// "Reset all settings" (Android `Settings.resetAll`, which clears its settings store and
/// puts the SponsorBlock ID back). The settings are the keys `SettingsBackup.isSetting`
/// accepts, so system keys, test switches (`STMuted`) and secrets (the SponsorBlock private
/// ID) stay. The sign-in is in the Keychain and the downloads in Application Support.
enum SettingsReset {
    /// Data in the app's defaults that isn't a setting: Android keeps the watched videos,
    /// the resume positions and the blocked channels in its database, which a reset leaves.
    static let kept: Set<String> = [WatchedVideos.key, PlayerPrefs.resumePositions, FeedPrefs.blockedChannels]

    static func resets(_ key: String) -> Bool {
        SettingsBackup.isSetting(key) && !kept.contains(key)
    }

    /// Puts every setting back to its default; returns how many there were.
    @MainActor
    @discardableResult
    static func resetAll() -> Int {
        guard let id = Bundle.main.bundleIdentifier,
              let domain = UserDefaults.standard.persistentDomain(forName: id) else { return 0 }
        let keys = domain.keys.filter(resets)
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        // the settings that are handed on rather than read when used
        ContentLocale.apply()
        NetworkPrefs.apply()
        DownloadStore.shared.applyNetworkRule()
        return keys.count
    }
}

/// About (Android `aboutItems`): the logo and version, where updates come from, what the
/// app is built with, and "Reset all settings".
struct AboutSettings: View {
    /// Android's `RELEASES_PAGE`; a release carries the iOS IPA and its AltStore source.
    private static let releases = "https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop/releases"
    private static let altStoreSource = releases + "/latest/download/altstore-source.json"

    @Environment(\.openURL) private var openURL
    @State private var copied = false
    @State private var confirmReset = false
    @State private var resetDone = false

    var body: some View {
        header
        PrefGroup(title: "Updates")
        PrefAction(title: "Releases on GitHub", summary: "New versions come out there as an IPA for AltStore, SideStore or Xcode", icon: "arrow.up.right") {
            openURL(URL(string: Self.releases)!)
        }
        .accessibilityIdentifier("aboutReleases")
        PrefAction(title: copied ? "Copied" : "AltStore source",
                   summary: "Tap to copy. Added as a source in AltStore or SideStore, it offers each new version.", icon: "doc.on.doc") {
            UIPasteboard.general.string = Self.altStoreSource
            copied = true
        }
        PrefNote(text: "The Android app's update check and its APK options aren't here: an iPhone app can't install a new version of itself, so AltStore, SideStore or Xcode does.")
        PrefGroup(title: "Built with")
        PrefAction(title: "SponsorBlock", summary: "sponsor.ajay.app", icon: "arrow.up.right") { openURL(URL(string: "https://sponsor.ajay.app")!) }
        PrefAction(title: "Return YouTube Dislike", summary: "returnyoutubedislike.com", icon: "arrow.up.right") { openURL(URL(string: "https://returnyoutubedislike.com")!) }
        PrefAction(title: "DeArrow", summary: "dearrow.ajay.app", icon: "arrow.up.right") { openURL(URL(string: "https://dearrow.ajay.app")!) }
        InfoRow(title: "SwiftUI and AVKit; a Rust core with ureq and serde", summary: "ureq and serde: MIT or Apache License 2.0")
        PrefGroup(title: "Reset")
        PrefAction(title: "Reset all settings", summary: "Your sign-in, subscriptions, history and playlists are kept", icon: "arrow.counterclockwise", destructive: true) {
            confirmReset = true
        }
        .accessibilityIdentifier("resetSettings")
        .confirmationDialog("Every setting goes back to its default. Your sign-in is kept, and your subscriptions, history and playlists are in your YouTube account.",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset all settings", role: .destructive) {
                SettingsReset.resetAll()
                resetDone = true
            }
        }
        .alert("Settings reset", isPresented: $resetDone) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Every setting is back to its default. Downloads, watched videos, resume positions, blocked channels and your SponsorBlock ID are kept.")
        }
    }

    /// Android `AboutHeader`: the logo, the version and a line about the app.
    private var header: some View {
        VStack(spacing: 10) {
            AppLogo()
            VStack(spacing: 4) {
                Text("Version \(Self.version)").font(.system(size: 14)).foregroundStyle(Theme.text2)
                Text("A YouTube client without ads. Use it signed out, or sign in for your feed, subscriptions and playlists.")
                    .font(.bodySmall).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .accessibilityElement(children: .combine)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(name) (build \(build))"
    }
}

/// A row that only informs (Android's "Built with" library line, an action that does nothing).
private struct InfoRow: View {
    let title: String
    let summary: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
            Text(summary).font(.bodySmall).foregroundStyle(Theme.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
