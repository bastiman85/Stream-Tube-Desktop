import AVKit
import SwiftUI

struct PlayerView: View {
    let video: Video
    @State private var player: AVPlayer?
    @State private var playback: Playback?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Color.black
                if let player {
                    VideoPlayer(player: player)
                } else if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Theme.text2)
                        .multilineTextAlignment(.center)
                        .padding()
                } else {
                    ProgressView().tint(Theme.text2)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)

            VStack(alignment: .leading, spacing: 4) {
                Text(playback?.title ?? video.title)
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                Text(playback?.channel ?? video.channel)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text2)
            }
            .padding(.horizontal)
            Spacer()
        }
        .background(Theme.bg)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        guard player == nil else { return }
        do {
            let p = try await Core.playback(video.id)
            guard let url = URL(string: p.hls_url) else { throw CoreError(message: "Bad manifest URL") }
            playback = p
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
