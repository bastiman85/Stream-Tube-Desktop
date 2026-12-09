import SwiftUI
import UniformTypeIdentifiers

/// The settings backup (Android `FullBackup`, settings only): the app's own UserDefaults
/// as JSON, each value with its type, `{ "name": { "t": "b", "v": true } }`, as Android
/// writes them. Subscriptions, playlists and history belong to the YouTube account on
/// iOS, so the file has no lists; the sign-in stays in the Keychain and is never in it.
enum SettingsBackup {
    static let version = 1
    static let platform = "ios"

    enum Failure: LocalizedError {
        case notABackup, newer, otherPlatform(String), empty

        var errorDescription: String? {
            switch self {
            case .notABackup: "This isn't a Stream Tube backup"
            case .newer: "This backup was made by a newer version of Stream Tube"
            case .otherPlatform(let p):
                "This backup is from Stream Tube for \(p == "android" || p.isEmpty ? "Android" : p). Its settings don't match the iPhone app's, so they can't be restored here."
            case .empty: "This backup has no settings"
            }
        }
    }

    /// A backup read from a file and checked, waiting for the user to confirm.
    struct Pending {
        let settings: [String: Any]
        let created: Date?
    }

    /// Names that never go in a backup: caches, debug switches and anything secret
    /// (the SponsorBlock private ID, tokens).
    private static let excluded = ["cache", "debug", "token", "secret", "password", "cookie", "session", "userid", "apikey"]

    /// Whether a key in the app's defaults is a setting of the user's. Keys that start
    /// with a capital (Apple's `AppleLanguages`, `NS…`, `AK…`; the `STMuted` test switch)
    /// or are reverse-DNS (`com.apple.…`) belong to the system or to tests; the app's own
    /// settings are camelCase.
    static func isSetting(_ key: String) -> Bool {
        guard let first = key.first, !first.isUppercase, !key.contains(".") else { return false }
        let lower = key.lowercased()
        return !excluded.contains { lower.contains($0) }
    }

    /// The settings as they are now: the app's persistent domain, filtered.
    static func current() -> [String: Any] {
        guard let id = Bundle.main.bundleIdentifier,
              let domain = UserDefaults.standard.persistentDomain(forName: id) else { return [:] }
        return domain.filter { isSetting($0.key) && encode($0.value) != nil }
    }

    /// One value with its type; nil for what isn't a setting (dates, data blobs).
    private static func encode(_ value: Any) -> [String: Any]? {
        switch value {
        case let s as String: return ["t": "s", "v": s]
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return ["t": "b", "v": n.boolValue] }
            if CFNumberIsFloatType(n) { return ["t": "f", "v": n.doubleValue] }
            return ["t": "i", "v": n.int64Value]
        case let a as [String]: return ["t": "ss", "v": a]
        case is Date, is Data: return nil
        default:
            // lists and dictionaries of plain values
            return (value is [Any] || value is [String: Any]) && JSONSerialization.isValidJSONObject(value) ? ["t": "j", "v": value] : nil
        }
    }

    private static func decode(_ entry: Any) -> Any? {
        guard let o = entry as? [String: Any], let t = o["t"] as? String, let v = o["v"] else { return nil }
        switch t {
        case "b": return (v as? NSNumber)?.boolValue
        case "i": return (v as? NSNumber).map { Int($0.int64Value) }
        case "f": return (v as? NSNumber)?.doubleValue
        case "s": return v as? String
        case "ss": return v as? [String]
        case "j": return v is [Any] || v is [String: Any] ? v : nil
        default: return nil
        }
    }

    /// The backup file of the settings now.
    static func export() throws -> (data: Data, count: Int) {
        let settings = current().compactMapValues(encode)
        let file: [String: Any] = [
            "streamtube_backup": version,
            "platform": platform,
            "createdAt": Int64(Date().timeIntervalSince1970 * 1000),
            "settings": settings,
        ]
        return (try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys]), settings.count)
    }

    /// Reads and checks a backup. Entries that aren't settings (secrets, system keys) or
    /// have an unknown type are left out, so a file can't write them.
    static func parse(_ data: Data) throws -> Pending {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = root["streamtube_backup"] as? NSNumber else { throw Failure.notABackup }
        guard v.intValue <= version else { throw Failure.newer }
        let from = root["platform"] as? String ?? ""
        guard from == platform else { throw Failure.otherPlatform(from) }
        let raw = root["settings"] as? [String: Any] ?? [:]
        var settings: [String: Any] = [:]
        for (key, entry) in raw where isSetting(key) {
            if let value = decode(entry) { settings[key] = value }
        }
        guard !settings.isEmpty else { throw Failure.empty }
        let created = (root["createdAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return Pending(settings: settings, created: created)
    }

    /// Replaces the settings with the backup's: settings missing from it go back to their
    /// defaults. Returns how many settings it holds and how many of them changed.
    @MainActor
    static func restore(_ backup: Pending) -> (restored: Int, changed: Int) {
        let d = UserDefaults.standard
        let now = current()
        var changed = 0
        for key in now.keys where backup.settings[key] == nil {
            d.removeObject(forKey: key)
            changed += 1
        }
        for (key, value) in backup.settings {
            if !same(now[key], value) { changed += 1 }
            d.set(value, forKey: key)
        }
        // the settings that are handed on rather than read when used
        ContentLocale.apply()
        DownloadStore.shared.applyNetworkRule()
        return (backup.settings.count, changed)
    }

    private static func same(_ a: Any?, _ b: Any) -> Bool {
        guard let a else { return false }
        return (a as? NSObject)?.isEqual(b) ?? false
    }
}

/// The backup as a file for `fileExporter`.
private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Import & export (Android `backupItems`). On iOS the backup is the app's settings:
/// subscriptions, playlists and history are the signed-in YouTube account's.
struct BackupSettings: View {
    @State private var exporting = false
    @State private var document: BackupDocument?
    @State private var exportCount = 0
    @State private var importing = false
    @State private var pending: SettingsBackup.Pending?
    @State private var confirmRestore = false
    @State private var message: (title: String, text: String)?

    var body: some View {
        PrefGroup(title: "Import")
        PrefAction(title: "Restore full backup", summary: "Your Stream Tube settings from a backup file", icon: "arrow.counterclockwise") { importing = true }
            .accessibilityIdentifier("restoreBackup")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { read($0) }
            .confirmationDialog(confirmTitle, isPresented: $confirmRestore, titleVisibility: .visible, presenting: pending) { backup in
                Button("Restore", role: .destructive) { restore(backup) }
                Button("Cancel", role: .cancel) { pending = nil }
            } message: { _ in
                Text("Your current settings will be replaced.")
            }
        PrefGroup(title: "Export")
        PrefAction(title: "Export full backup", summary: "Everything Stream Tube stores, in one file", icon: "square.and.arrow.up") { export() }
            .accessibilityIdentifier("exportBackup")
            .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "streamtube_backup") { result in
                switch result {
                case .success(let url): message = ("Backup saved", "\(settingsCount(exportCount)) saved to \(url.lastPathComponent).")
                case .failure(let error): message = ("Export failed", error.localizedDescription)
                }
                document = nil
            }
        PrefNote(text: "The backup holds every setting you've changed in Stream Tube. It leaves out your sign-in (kept in this device's Keychain), your SponsorBlock private ID (copy it from SponsorBlock settings), downloaded videos and caches.")
        PrefGroup(title: "Subscriptions")
        PrefNote(text: "Your subscriptions, playlists and watch history belong to your YouTube account, so they aren't in the backup: sign in on another device and they're there. Exporting them as OPML or a YouTube CSV isn't available here yet; Google Takeout gives you the CSV. To add channels, subscribe on YouTube.")
            .alert(message?.title ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message?.text ?? "")
            }
    }

    private var confirmTitle: String {
        guard let pending else { return "Restore backup?" }
        let date = pending.created.map { " from \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        return "Restore \(settingsCount(pending.settings.count))\(date)?"
    }

    private func settingsCount(_ n: Int) -> String { n == 1 ? "1 setting" : "\(n) settings" }

    private func export() {
        do {
            let (data, count) = try SettingsBackup.export()
            document = BackupDocument(data: data)
            exportCount = count
            exporting = true
        } catch {
            message = ("Export failed", error.localizedDescription)
        }
    }

    private func read(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            pending = try SettingsBackup.parse(Data(contentsOf: url))
            confirmRestore = true
        } catch {
            message = ("Restore failed", error.localizedDescription)
        }
    }

    private func restore(_ backup: SettingsBackup.Pending) {
        let (restored, changed) = SettingsBackup.restore(backup)
        pending = nil
        message = ("Backup restored", "Restored \(settingsCount(restored)); \(changed == 0 ? "none were different" : "\(changed) changed"). A few, like autoplay, apply the next time Stream Tube starts.")
    }
}
