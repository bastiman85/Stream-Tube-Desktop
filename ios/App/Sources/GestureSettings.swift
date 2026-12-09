import SwiftUI

/// The gesture settings' keys and Android's defaults (`AppSettings`: `doubleTapSeekSec`,
/// `holdForSpeed`, `holdSpeed`, `swipeBrightness`, `swipeVolume`, `swipeToDismissFullscreen`).
enum GesturePrefs {
    static let doubleTapSeek = "doubleTapSeekSec"
    static let holdForSpeed = "holdForSpeed"
    static let holdSpeed = "holdSpeed"
    static let swipeBrightness = "swipeBrightness"
    static let swipeVolume = "swipeVolume"
    static let swipeToDismiss = "swipeToDismissFullscreen"

    static let defaultSeek = 10
    static let defaultHoldSpeed = 2.0
    /// Android's double-tap steps and `HOLD_SPEEDS`
    static let seeks = [5, 10, 15, 20, 30]
    static let holdSpeeds: [Double] = [1.5, 2, 2.5, 3, 4]

    /// For code outside a view (the fullscreen layer's swipe down).
    static var swipeToDismissEnabled: Bool { UserDefaults.standard.object(forKey: swipeToDismiss) as? Bool ?? true }
}

/// Gestures (Android `gestureItems`): the player's taps, and the swipes in fullscreen.
struct GestureSettings: View {
    @AppStorage(GesturePrefs.doubleTapSeek) private var seek = GesturePrefs.defaultSeek
    @AppStorage(GesturePrefs.holdForSpeed) private var holdForSpeed = true
    @AppStorage(GesturePrefs.holdSpeed) private var holdSpeed = GesturePrefs.defaultHoldSpeed
    @AppStorage(GesturePrefs.swipeBrightness) private var swipeBrightness = true
    @AppStorage(GesturePrefs.swipeVolume) private var swipeVolume = true
    @AppStorage(GesturePrefs.swipeToDismiss) private var swipeToDismiss = true

    var body: some View {
        PrefGroup(title: "Taps")
        PrefChoice(title: "Double-tap to seek", options: GesturePrefs.seeks.map { ($0, "\($0) seconds") }, value: $seek,
                   description: "Double-tap the left or right side of the player to jump back or ahead. Tap again to add more.")
        PrefToggle(title: "Hold for speed", on: "Touch and hold the player to play faster", off: "Holding does nothing", value: $holdForSpeed)
        PrefChoice(title: "Hold speed", options: GesturePrefs.holdSpeeds.map { ($0, PlayerSettingsSheet.speed(Float($0))) }, value: $holdSpeed,
                   enabled: holdForSpeed)
        PrefGroup(title: "Swipe controls (fullscreen)")
        PrefToggle(title: "Swipe for brightness", on: "Swipe up or down on the left side to change brightness",
                   off: "Swiping on the left side does nothing", value: $swipeBrightness)
        PrefToggle(title: "Swipe for volume", on: "Swipe up or down on the right side to change volume",
                   off: "Swiping on the right side does nothing", value: $swipeVolume)
        PrefToggle(title: "Swipe down to exit fullscreen", on: "Swiping down in the middle leaves fullscreen",
                   off: "Use the button to leave fullscreen", value: $swipeToDismiss)
    }
}
