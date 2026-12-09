import SwiftUI

/// DeArrow (Android `deArrowItems`): community titles and thumbnails, and their servers.
struct DeArrowSettings: View {
    @AppStorage(DeArrowPrefs.titles) private var titles = false
    @AppStorage(DeArrowPrefs.thumbnails) private var thumbnails = false

    var body: some View {
        PrefToggle(title: "DeArrow titles", on: "Clickbait titles are replaced with community ones", off: "Original video titles", value: $titles)
        PrefToggle(title: "DeArrow thumbnails", on: "Thumbnails are replaced with a frame from the video", off: "Original thumbnails", value: $thumbnails)
        PrefGroup(title: "Servers")
        ServerInput(title: "API server", key: DeArrowPrefs.server, fallback: DeArrowPrefs.defaultServer)
        ServerInput(title: "Thumbnail server", key: DeArrowPrefs.thumbServer, fallback: DeArrowPrefs.defaultThumbServer)
    }
}

/// `PrefItem.Input` for a server, edited in place (as `PrefInput` in NetworkSettings). It is
/// saved as Android saves it when editing ends: blank resets to the default, no trailing `/`.
private struct ServerInput: View {
    let title: String
    let key: String
    let fallback: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
            TextField("", text: $text, prompt: Text(fallback).foregroundColor(Theme.text2))
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .submitLabel(.done).focused($focused).onSubmit(save)
                .font(.system(size: 14)).foregroundStyle(Theme.text)
                .padding(10).background(Theme.chip, in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .onAppear { text = current }
        .onChange(of: focused) { if !focused { save() } }
        .onDisappear(perform: save)
    }

    private var current: String {
        DeArrowPrefs.normalized(UserDefaults.standard.string(forKey: key) ?? "", default: fallback)
    }

    private func save() {
        let value = DeArrowPrefs.normalized(text, default: fallback)
        if value != current { UserDefaults.standard.set(value, forKey: key) }
        text = value
    }
}
