import SwiftUI

/// Search (Android `ui/screens/search/SearchScreen.kt`): the field takes the top bar's
/// place and the bottom navigation hides; results use the same cards as Home.
/// A pasted YouTube link opens the video.
struct SearchView: View {
    var close: () -> Void
    @EnvironmentObject private var model: PlayerModel
    @State private var query = ""
    @State private var results: [Video] = []
    @State private var loading = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: close) {
                    Image(systemName: "arrow.left").font(.system(size: 20)).foregroundStyle(Theme.text).frame(width: 48, height: 48)
                }
                HStack(spacing: 8) {
                    TextField("", text: $query, prompt: Text("Search or paste a YouTube link").foregroundColor(Theme.text2))
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.text)
                        .focused($focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { Task { await search() } }
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark").font(.system(size: 14)).foregroundStyle(Theme.text2)
                        }
                    }
                }
                .padding(.leading, 16).padding(.trailing, 12)
                .frame(height: 40)
                .background(Theme.chip, in: RoundedRectangle(cornerRadius: 20))
            }
            .padding(.trailing, 12)
            .frame(height: 56)

            ScrollView {
                if loading {
                    ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
                } else if let error {
                    ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { v in
                            VideoCard(video: v) { model.open(v) }
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Theme.bg)
        .onAppear { focused = true }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if model.open(link: q) { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            results = try await Core.search(q)
        } catch {
            self.error = error.localizedDescription
            results = []
        }
    }
}
