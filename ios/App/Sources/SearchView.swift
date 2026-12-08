import SwiftUI

struct SearchView: View {
    @State private var query = ""
    @State private var results: [Video] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(results) { video in
                NavigationLink(value: video) {
                    VideoRow(video: video)
                }
                .listRowBackground(Theme.bg)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .overlay {
                if loading {
                    ProgressView().tint(Theme.text2)
                } else if let error {
                    ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if results.isEmpty {
                    ContentUnavailableView("Search YouTube", systemImage: "magnifyingglass")
                }
            }
            .navigationTitle("Stream Tube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.bg, for: .navigationBar)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationDestination(for: Video.self) { PlayerView(video: $0) }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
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

struct VideoRow: View {
    let video: Video

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: URL(string: video.thumbnail)) { image in
                image.resizable().aspectRatio(16 / 9, contentMode: .fill)
            } placeholder: {
                Theme.surface
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottomTrailing) {
                if !video.length.isEmpty {
                    Text(video.length)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                }
            }
            Text(video.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)
                .lineLimit(2)
            Text([video.channel, video.views].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(Theme.text2)
        }
        .padding(.vertical, 6)
    }
}
