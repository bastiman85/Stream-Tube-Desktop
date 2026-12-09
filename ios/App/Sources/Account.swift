import Foundation
import Security

/// The sign-in kept in the Keychain: the refresh token and the account it belongs to.
/// Only on this device, readable after the first unlock (so background playback can
/// refresh), never in a backup.
enum Keychain {
    struct Saved: Codable {
        let refreshToken: String
        var info: AccountInfo?
    }

    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.bundleIdentifier ?? "StreamTube",
        kSecAttrAccount as String: "youtube-sign-in",
    ]

    static func load() -> Saved? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    static func save(_ saved: Saved) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(base as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            SecItemAdd(base.merging(attrs) { $1 } as CFDictionary, nil)
        }
    }

    static func clear() {
        SecItemDelete(base as CFDictionary)
    }
}

/// The signed-in YouTube account (TV device sign-in, like the desktop and Android apps).
/// The refresh token lives in the Keychain; the access token only in memory, renewed
/// when it runs out.
@MainActor
final class Account: ObservableObject {
    @Published private(set) var info: AccountInfo?
    var signedIn: Bool { info != nil }

    /// The account's subscription to each channel looked at since launch (`checkSubscribed`),
    /// for the channel page and the watch page to agree.
    @Published private(set) var subscribed: [String: Bool] = [:]

    private var refreshToken: String?
    private var accessToken: String?
    private var expires = Date.distantPast
    private var refreshing: Task<String, Error>?

    init() {
        if let saved = Keychain.load() {
            refreshToken = saved.refreshToken
            info = saved.info ?? AccountInfo(name: "YouTube account", handle: nil, avatar: nil)
            // the name and picture may have changed since
            Task { await reloadInfo() }
        }
    }

    /// A valid access token, renewed a minute before it runs out.
    func token() async throws -> String {
        if let accessToken, expires > Date() { return accessToken }
        if let refreshing { return try await refreshing.value }
        guard let refreshToken else { throw CoreError(message: "Not signed in") }
        let task = Task { () throws -> String in
            do {
                let t = try await Core.refresh(refreshToken)
                guard self.refreshToken == refreshToken else { throw CoreError(message: "Signed out") }
                self.accessToken = t.access_token
                self.expires = Date().addingTimeInterval(Double(t.expires_in) - 60)
                return t.access_token
            } catch let e as CoreError where e.message == "revoked" {
                // removed from the Google account page: this sign-in is over
                if self.refreshToken == refreshToken { self.signOut() }
                throw CoreError(message: "Signed out: the sign-in was removed from your Google account")
            }
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    /// Keeps an approved sign-in and loads the account's name and picture.
    func signedIn(_ grant: LoginPoll) async {
        guard let refresh = grant.refresh_token, let access = grant.access_token else { return }
        refreshToken = refresh
        accessToken = access
        expires = Date().addingTimeInterval(Double(grant.expires_in ?? 3600) - 60)
        let fetched = try? await Core.account(access)
        let info = fetched ?? AccountInfo(name: "YouTube account", handle: nil, avatar: nil)
        Keychain.save(.init(refreshToken: refresh, info: info))
        self.info = info
    }

    private func reloadInfo() async {
        guard let token = try? await token(), let fresh = try? await Core.account(token), let refreshToken, fresh != info else { return }
        info = fresh
        Keychain.save(.init(refreshToken: refreshToken, info: fresh))
    }

    /// Asks YouTube whether the account is subscribed to a channel (`subscribed`).
    func checkSubscribed(_ channelId: String) async {
        guard signedIn, !channelId.isEmpty, let token = try? await token(),
              let on = try? await Core.subscribed(token, channelId: channelId) else { return }
        subscribed[channelId] = on
    }

    /// Subscribes to a channel or unsubscribes: shown at once, put back if YouTube says no.
    func setSubscribed(_ channelId: String, _ on: Bool) async throws {
        let before = subscribed[channelId]
        subscribed[channelId] = on
        do {
            try await Core.subscribe(try await token(), channelId: channelId, on)
        } catch {
            subscribed[channelId] = before
            throw error
        }
    }

    /// Forgets the account on this device (the Keychain item too).
    func signOut() {
        Keychain.clear()
        subscribed = [:]
        refreshToken = nil
        accessToken = nil
        expires = .distantPast
        info = nil
    }
}
