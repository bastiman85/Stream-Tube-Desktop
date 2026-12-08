import AVFoundation
import SwiftUI

@main
struct StreamTubeApp: App {
    @StateObject private var model = PlayerModel()

    init() {
        // a media app's session: plays with the silent switch on and in the background
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(Theme.accent)
        }
    }
}
