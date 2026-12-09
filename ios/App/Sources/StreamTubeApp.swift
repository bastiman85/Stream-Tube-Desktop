import AVFoundation
import SwiftUI

@main
struct StreamTubeApp: App {
    @StateObject private var model = PlayerModel()
    @StateObject private var account = Account()

    init() {
        // a media app's session: plays with the silent switch on and in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        ContentLocale.apply()
        NetworkPrefs.apply()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(account)
                // the player's time, for the views that show it (PlayerClock)
                .environmentObject(model.clock)
                .tint(Theme.accent)
                .onAppear {
                    model.attach(account)
                    // Settings > General > Theme, pure black and accent on the window
                    Appearance.apply()
                }
        }
    }
}
