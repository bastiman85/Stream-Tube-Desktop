import SwiftUI

/// Settings > Network (Android `ipv4Only`, `proxyType`, `proxyHost`, `proxyPort`), handed
/// to the core, which uses them for all its requests.
enum NetworkPrefs {
    static let ipv4Only = "ipv4Only"
    static let proxyType = "proxyType"
    static let proxyHost = "proxyHost"
    static let proxyPort = "proxyPort"
    /// Android's proxy types
    static let types: [(String, String)] = [("none", "No proxy"), ("http", "HTTP"), ("socks", "SOCKS5")]

    static var config: NetworkConfig {
        let d = UserDefaults.standard
        return NetworkConfig(ipv4_only: d.bool(forKey: ipv4Only), proxy_type: d.string(forKey: proxyType) ?? "none",
                             proxy_host: d.string(forKey: proxyHost) ?? "", proxy_port: d.integer(forKey: proxyPort))
    }

    /// Hands the settings to the core; at launch and on every change.
    static func apply() {
        try? Core.setNetwork(config)
    }
}

/// Network settings (Android's "Network" category).
struct NetworkSettings: View {
    @AppStorage(NetworkPrefs.ipv4Only) private var ipv4Only = false
    @AppStorage(NetworkPrefs.proxyType) private var proxyType = "none"
    @AppStorage(NetworkPrefs.proxyHost) private var proxyHost = ""
    @AppStorage(NetworkPrefs.proxyPort) private var proxyPort = 0

    var body: some View {
        PrefToggle(title: "Use IPv4 only", on: "New requests use IPv4. Turn off if YouTube flags your IPv4 address",
                   off: "IPv4 and IPv6 are used", value: $ipv4Only)
        PrefGroup(title: "Proxy")
        PrefChoice(title: "Proxy type", options: NetworkPrefs.types, value: $proxyType)
        PrefInput(title: "Host", placeholder: "127.0.0.1", text: $proxyHost, enabled: proxyType != "none")
            .keyboardType(.URL)
        PrefInput(title: "Port", placeholder: "8080", text: portText, enabled: proxyType != "none")
            .keyboardType(.numberPad)
        PrefNote(text: "These apply to Stream Tube's own requests to YouTube: search, feeds, the player request, comments, captions and downloads. Video playback, thumbnails and SponsorBlock go through iOS and don't use them.")
            .onChange(of: config) { NetworkPrefs.apply() }
    }

    private var config: NetworkConfig {
        NetworkConfig(ipv4_only: ipv4Only, proxy_type: proxyType, proxy_host: proxyHost, proxy_port: proxyPort)
    }

    /// The port as text: empty for none, kept within 0-65535 as on Android.
    private var portText: Binding<String> {
        Binding(
            get: { proxyPort > 0 ? String(proxyPort) : "" },
            set: { proxyPort = Int($0.filter(\.isNumber)).map { min(max($0, 0), 65535) } ?? 0 }
        )
    }
}

/// `PrefItem.Input`: a title over a text field, edited in place.
private struct PrefInput: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var enabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.text2))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(size: 14)).foregroundStyle(Theme.text)
                .padding(10).background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .padding(.horizontal, 20).padding(.vertical, 10)
    }
}
