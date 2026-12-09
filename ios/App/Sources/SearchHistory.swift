import Foundation

/// The searches made on this device, newest first (Android's `search_history` table),
/// suggested again in Search while "Save search history" is on (Settings > History &
/// privacy). Links pasted into the field aren't kept.
enum SearchHistory {
    static let key = "searchHistory"
    static let settingKey = "saveSearchHistory"
    private static let limit = 200

    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true else { return }
        let rest = all.filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        UserDefaults.standard.set(Array(([q] + rest).prefix(limit)), forKey: key)
    }

    static func remove(_ query: String) {
        UserDefaults.standard.set(all.filter { $0 != query }, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
