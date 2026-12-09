import Foundation

/// The Return YouTube Dislike settings (Android's `ryd*` keys).
enum RYDPrefs {
    static let enabled = "rydEnabled"
    static let percentage = "rydPercentage"
    static let shorts = "rydShorts"
}

/// A video's votes from Return YouTube Dislike (Android `Votes`); -1 when unknown.
struct Votes: Decodable {
    var id = ""
    var likes: Int64 = -1
    var dislikes: Int64 = -1

    private enum CodingKeys: String, CodingKey { case id, likes, dislikes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        likes = try c.decodeIfPresent(Int64.self, forKey: .likes) ?? -1
        dislikes = try c.decodeIfPresent(Int64.self, forKey: .dislikes) ?? -1
    }
}

/// The Return YouTube Dislike API (Android `ReturnYouTubeDislike`): a video's estimated
/// likes and dislikes, kept in memory per video. Any failure is silent (nil), as on Android.
enum ReturnDislike {
    private static let cache = NSCache<NSString, Box>()
    private final class Box { let votes: Votes; init(_ v: Votes) { votes = v } }

    static func votes(_ videoId: String) async -> Votes? {
        if let hit = cache.object(forKey: videoId as NSString) { return hit.votes }
        var c = URLComponents(string: "https://returnyoutubedislikeapi.com/votes")!
        c.queryItems = [URLQueryItem(name: "videoId", value: videoId)]
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("StreamTube-iOS", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
              var votes = try? JSONDecoder().decode(Votes.self, from: data) else { return nil }
        votes.id = videoId
        cache.setObject(Box(votes), forKey: videoId as NSString)
        return votes
    }

    /// The dislike count as shown next to the button (Android `LikePill`): compact, or with
    /// "Show as percentage" the share of all votes ("3.2%"). nil when unknown.
    static func label(_ votes: Votes?, percentage: Bool = false, disliked: Bool = false) -> String? {
        guard let votes, votes.dislikes >= 0 else { return nil }
        let d = votes.dislikes + (disliked ? 1 : 0)
        let likes = max(votes.likes, 0)
        if percentage && likes + d > 0 {
            return String(format: "%.1f%%", locale: Locale(identifier: "en_US"), Double(d) * 100 / Double(likes + d))
        }
        return compact(d)
    }

    /// Android `Format.compact`: 999, 1.2K, 12K, 3.4M, 1.1B.
    static func compact(_ n: Int64) -> String {
        if n < 0 { return "" }
        func one(_ x: Double) -> String {
            let s = String(format: "%.1f", locale: Locale(identifier: "en_US"), x)
            return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
        }
        switch n {
        case 1_000_000_000...: return one(Double(n) / 1_000_000_000) + "B"
        case 1_000_000...: return one(Double(n) / 1_000_000) + "M"
        case 10_000...: return "\(n / 1_000)K"
        case 1_000...: return one(Double(n) / 1_000) + "K"
        default: return "\(n)"
        }
    }
}
