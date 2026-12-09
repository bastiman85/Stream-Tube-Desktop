import SwiftUI

/// Search (Android `ui/screens/search/SearchScreen.kt`): the field takes the top bar's
/// place and the bottom navigation hides; results use the same cards as Home.
/// A pasted YouTube link opens the video. While the field is being edited (or before the
/// first search) the saved searches that match it are listed (Android's `Suggestions`,
/// without YouTube's own suggestions: the core has no call for them).
struct SearchView: View {
    var close: () -> Void
    @EnvironmentObject private var model: PlayerModel
    @State private var query = ""
    @State private var results: [Video] = []
    @State private var loading = false
    @State private var error: String?
    /// the search whose results are shown
    @State private var submitted: String?
    @State private var editing = true
    @State private var history = SearchHistory.all
    @State private var removing: String?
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
                        .onChange(of: focused) { if focused { editing = true } }
                        .accessibilityIdentifier("searchField")
                    if !query.isEmpty {
                        Button { query = ""; editing = true; focused = true } label: {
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

            if editing || submitted == nil {
                suggestions
            } else {
                resultsList
            }
        }
        .background(Theme.bg)
        .onAppear { focused = true }
        .alert(removing ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove") {
                if let q = removing { SearchHistory.remove(q); history = SearchHistory.all }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Remove from search history?")
        }
    }

    /// The saved searches matching the field: all (up to 20) while it is empty, else 4.
    private var suggestions: some View {
        let typed = query.trimmingCharacters(in: .whitespaces)
        let matching = history.filter { typed.isEmpty || $0.localizedCaseInsensitiveContains(typed) }.prefix(typed.isEmpty ? 20 : 4)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(matching), id: \.self) { q in
                    SuggestionRow(query: q, typed: typed, pick: { go(q) }, fill: { query = q + " "; editing = true; focused = true }, remove: { removing = q })
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var resultsList: some View {
        ScrollView {
            if loading {
                ForEach(0..<3, id: \.self) { _ in SkeletonCard() }
            } else if let error {
                ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                VideoGrid(videos: results, filtering: .search)
                .padding(.top, 8)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .underSideBar()
    }

    private func go(_ q: String) {
        query = q
        Task { await search() }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if model.open(link: q) { return }
        editing = false
        focused = false
        submitted = q
        SearchHistory.add(q)
        history = SearchHistory.all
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

/// A saved search (Android `SuggestionRow`): the clock, the query with what follows the
/// typed text in bold, and the arrow that puts it in the field. Hold to remove it.
private struct SuggestionRow: View {
    let query: String
    let typed: String
    let pick: () -> Void
    let fill: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 18)).foregroundStyle(Theme.text2).frame(width: 24)
            label.font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: fill) {
                Image(systemName: "arrow.up.left").font(.system(size: 16)).foregroundStyle(Theme.text2).frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Use")
        }
        .padding(.leading, 16).padding(.trailing, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .onLongPressGesture(perform: remove)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Remove from search history", remove)
        .accessibilityAction(named: "Use", fill)
    }

    private var label: Text {
        guard !typed.isEmpty, query.lowercased().hasPrefix(typed.lowercased()), query.count >= typed.count else { return Text(query) }
        let cut = query.index(query.startIndex, offsetBy: typed.count)
        return Text(query[..<cut]) + Text(query[cut...]).bold()
    }
}
