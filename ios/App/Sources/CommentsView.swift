import SwiftUI

/// What a comments panel opens on: the video, and its first page if the watch page
/// already gave it.
struct CommentsTarget: Identifiable, Equatable {
    let id: String
    var token: String?
    var count: String
}

/// The comments panel (Android `PanelScaffold("Comments")` + `CommentsSection`): a
/// header with the count and a close button, then the comments, more as you scroll,
/// each with its replies a tap away. Read only for now: no reactions or replying.
struct CommentsPanel: View {
    let target: CommentsTarget
    /// closes the panel when it isn't a sheet (the watch page's, under the player)
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [Comment] = []
    @State private var count = ""
    @State private var next: String?
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Comments").font(.titleLarge).foregroundStyle(Theme.text)
                let shown = count.isEmpty ? target.count : count
                if !shown.isEmpty { Text(shown).font(.system(size: 14)).foregroundStyle(Theme.text2) }
                Spacer()
                Button { if let onClose { onClose() } else { dismiss() } } label: {
                    Image(systemName: "xmark").font(.system(size: 18)).foregroundStyle(Theme.text).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
            }
            .padding(.leading, 16).padding(.trailing, 4).padding(.top, 12)
            Theme.divider.frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(comments) { CommentRow(comment: $0) }
                    footer
                }
                .padding(.bottom, 16)
            }
        }
        .background(Theme.bg)
        .task { if !loaded { await loadFirst() } }
    }

    @ViewBuilder private var footer: some View {
        if let error {
            VStack(spacing: 8) {
                Text(error).font(.system(size: 14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                Button("Try again") { Task { comments.isEmpty ? await loadFirst() : await loadMore() } }.font(.labelLarge)
            }
            .frame(maxWidth: .infinity).padding(24)
        } else if loaded && comments.isEmpty {
            Text("Comments are turned off").font(.system(size: 14)).foregroundStyle(Theme.text2).frame(maxWidth: .infinity).padding(32)
        } else if !loaded || next != nil {
            ProgressView().frame(maxWidth: .infinity).padding(24)
                .onAppear { if loaded { Task { await loadMore() } } }
        }
    }

    private func loadFirst() async {
        error = nil
        do {
            // a Short opened before its watch page came in: ask for it now
            var token = target.token
            if token == nil { token = try await Core.watch(target.id).comments_token }
            guard let token else { loaded = true; return }
            let page = try await Core.comments(token)
            comments = page.comments
            count = page.count
            next = page.continuation
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadMore() async {
        guard let token = next, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await Core.comments(token)
            let known = Set(comments.map(\.id))
            comments += page.comments.filter { !known.contains($0.id) }
            next = page.continuation
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One comment (Android `CommentRow`): avatar, author • age, the text (five lines,
/// tap for all), likes and the creator's heart, then its replies on demand.
private struct CommentRow: View {
    let comment: Comment
    var small = false
    @State private var expanded = false
    @State private var replies: [Comment] = []
    @State private var repliesNext: String?
    @State private var showReplies = false
    @State private var loadingReplies = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(url: comment.author_avatar, size: small ? 24 : 32)
            VStack(alignment: .leading, spacing: 2) {
                if comment.is_pinned {
                    Label("Pinned", systemImage: "pin.fill").font(.labelSmall).foregroundStyle(Theme.text2).labelStyle(PinLabel())
                }
                HStack(spacing: 0) {
                    if !comment.author.isEmpty {
                        Text(comment.author)
                            .foregroundStyle(comment.is_creator ? Theme.text : Theme.text2)
                            .padding(.horizontal, comment.is_creator ? 6 : 0)
                            .background(comment.is_creator ? Theme.text2.opacity(0.25) : .clear, in: Capsule())
                    }
                    if !comment.published.isEmpty {
                        Text((comment.author.isEmpty ? "" : " • ") + comment.published).foregroundStyle(Theme.text2)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                Text(comment.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .lineLimit(expanded ? nil : 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } }
                HStack(spacing: 6) {
                    Image(systemName: "hand.thumbsup").font(.system(size: 14))
                    if !comment.likes.isEmpty { Text(comment.likes).font(.system(size: 12, weight: .medium)) }
                    Image(systemName: "hand.thumbsdown").font(.system(size: 14)).padding(.leading, 10)
                    if comment.hearted {
                        Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(Theme.accent).padding(.leading, 10)
                    }
                }
                .foregroundStyle(Theme.text2)
                .padding(.top, 6)
                if let token = comment.replies_token {
                    repliesSection(token)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.top, 12).padding(.bottom, 2)
    }

    @ViewBuilder private func repliesSection(_ token: String) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { showReplies.toggle() }
            if showReplies && replies.isEmpty { Task { await loadReplies(token) } }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showReplies ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .semibold))
                Text(repliesLabel).font(.labelLarge)
            }
            .foregroundStyle(Theme.link)
            .padding(.vertical, 6)
        }
        if showReplies {
            ForEach(replies) { CommentRow(comment: $0, small: true).padding(.leading, -12) }
            if loadingReplies {
                ProgressView().padding(.vertical, 8)
            } else if let more = repliesNext {
                Button("Show more replies") { Task { await loadReplies(more) } }
                    .font(.labelLarge).foregroundStyle(Theme.link).padding(.vertical, 6)
            }
        }
    }

    private var repliesLabel: String {
        switch comment.reply_count {
        case "": "Replies"
        case "1": "1 reply"
        default: "\(comment.reply_count) replies"
        }
    }

    private func loadReplies(_ token: String) async {
        guard !loadingReplies else { return }
        loadingReplies = true
        defer { loadingReplies = false }
        guard let page = try? await Core.comments(token) else { return }
        let known = Set(replies.map(\.id))
        replies += page.comments.filter { !known.contains($0.id) }
        repliesNext = page.continuation
    }
}

/// A small pin before "Pinned".
private struct PinLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 10))
            configuration.title
        }
    }
}
