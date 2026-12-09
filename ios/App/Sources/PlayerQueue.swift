import Foundation

/// The videos queued to play after the one playing (Android `PlayerState.queue` past
/// `queueIndex`): "Play next in queue" puts one first, "Add to queue" last. When a video
/// ends the queue goes on before Autoplay's related video, and opening a video directly
/// starts over without it.
struct PlayerQueue {
    private(set) var items: [Video] = []

    var isEmpty: Bool { items.isEmpty }
    var first: Video? { items.first }

    /// Android `addToQueue(video, next = true)`: right after the video playing.
    mutating func playNext(_ v: Video) {
        items.removeAll { $0.id == v.id }
        items.insert(v, at: 0)
    }

    /// Android `addToQueue(video, next = false)`: at the end.
    mutating func add(_ v: Video) {
        items.removeAll { $0.id == v.id }
        items.append(v)
    }

    /// The next video to play, taken off the queue.
    mutating func pop() -> Video? {
        items.isEmpty ? nil : items.removeFirst()
    }

    mutating func clear() {
        items = []
    }
}
