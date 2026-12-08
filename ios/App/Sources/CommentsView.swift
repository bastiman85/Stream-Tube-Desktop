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
/// each with its replies a tap away. Signed in: like and dislike them, reply, and a box
/// at the bottom for a new comment (the TV sign-in on youtube.com's WEB client).
struct CommentsPanel: View {
    let target: CommentsTarget
    /// closes the panel when it isn't a sheet (the watch page's, under the player)
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var account: Account
    @State private var comments: [Comment] = []
    @State private var createParams: String?
    @State private var notice: String?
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
                    ForEach(comments) { CommentRow(comment: $0, notify: { notice = $0 }) }
                    footer
                }
                .padding(.bottom, 16)
            }
            if let notice {
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.chipSelectedText)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Theme.chipSelected, in: Capsule())
                    .padding(.vertical, 6)
                    .transition(.opacity)
            }
            if account.signedIn, let params = createParams {
                Theme.divider.frame(height: 1)
                CommentComposer(placeholder: "Add a comment...", avatar: account.info?.avatar) { text in
                    await post(text, params: params)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(Theme.bg)
        .task { if !loaded { await loadFirst() } }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { notice = nil }
        }
    }


    /// Posts a new comment; on top of the list once YouTube has it.
    private func post(_ text: String, params: String) async -> Bool {
        do {
            let posted = try await Core.commentPost(try await account.token(), params: params, text: text, reply: false)
            withAnimation { comments.insert(contentsOf: posted, at: 0) }
            if posted.isEmpty { notice = "Comment posted" }
            return true
        } catch {
            withAnimation { notice = error.localizedDescription }
            return false
        }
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
            let page = try await CommentPages.load(token, account: account)
            comments = page.comments
            count = page.count
            next = page.continuation
            createParams = page.create_params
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
            let page = try await CommentPages.load(token, account: account)
            let known = Set(comments.map(\.id))
            comments += page.comments.filter { !known.contains($0.id) }
            next = page.continuation
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// One comment (Android `CommentRow`): avatar, author • age, the text (five lines,
/// tap for all), like and dislike (on the account, signed in), the creator's heart,
/// Reply (signed in), then its replies on demand.
private struct CommentRow: View {
    let comment: Comment
    var small = false
    /// a reply to a reply goes into the thread above (set on the replies' rows)
    var onReplied: ((Comment) -> Void)?
    /// shows a message under the comments
    let notify: (String) -> Void
    @EnvironmentObject private var account: Account
    /// the reaction set here, over the one the comment came with
    @State private var reaction: String?
    @State private var replying = false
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
                toolbar
                if replying, let params = comment.reply_params {
                    CommentComposer(placeholder: "Add a reply...", avatar: account.info?.avatar, autofocus: true) { text in
                        await reply(text, params: params)
                    }
                    .padding(.vertical, 6)
                }
                if let token = comment.replies_token {
                    repliesSection(token)
                } else if !replies.isEmpty {
                    ForEach(replies) { CommentRow(comment: $0, small: true, onReplied: { append($0) }, notify: notify).padding(.leading, -12) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.top, 12).padding(.bottom, 2)
    }

    private var current: String { reaction ?? comment.reaction }

    /// Like (with the count), Dislike, the heart, Reply. The buttons act only signed in,
    /// when YouTube gave their commands.
    private var toolbar: some View {
        HStack(spacing: 6) {
            let liked = current == "like", disliked = current == "dislike"
            Button { react(liked ? "" : "like") } label: {
                HStack(spacing: 6) {
                    Image(systemName: liked ? "hand.thumbsup.fill" : "hand.thumbsup").font(.system(size: 14))
                    let count = liked && !comment.likes_liked.isEmpty ? comment.likes_liked : comment.likes
                    if !count.isEmpty { Text(count).font(.system(size: 12, weight: .medium)) }
                }
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            Button { react(disliked ? "" : "dislike") } label: {
                Image(systemName: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown").font(.system(size: 14))
                    .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
            }
            .padding(.leading, 4)
            if comment.hearted {
                Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(Theme.accent).padding(.leading, 6)
            }
            if comment.reply_params != nil {
                Button { withAnimation(.easeOut(duration: 0.2)) { replying.toggle() } } label: {
                    Text("Reply").font(.system(size: 12, weight: .medium)).frame(minHeight: 32).contentShape(Rectangle())
                }
                .padding(.leading, 10)
            }
        }
        .buttonStyle(.plain)
        // signed out the buttons do nothing (no commands) and look as before
        .foregroundStyle(Theme.text2)
        .padding(.top, 2)
    }

    /// Sets the account's reaction ("like", "dislike" or "" to take it back): shown at
    /// once, undone if YouTube refuses.
    private func react(_ to: String) {
        let before = current
        let actions = switch to {
        case "like": comment.like_actions
        case "dislike": comment.dislike_actions
        default: before == "dislike" ? comment.undislike_actions : comment.unlike_actions
        }
        guard !actions.isEmpty else { return }
        reaction = to
        Task {
            do {
                try await Core.commentReact(try await account.token(), actions: actions)
            } catch {
                reaction = before
                notify(error.localizedDescription)
            }
        }
    }

    /// Posts a reply: shown under the thread once YouTube has it.
    private func reply(_ text: String, params: String) async -> Bool {
        do {
            let posted = try await Core.commentPost(try await account.token(), params: params, text: text, reply: true)
            withAnimation { replying = false }
            if posted.isEmpty { notify("Reply posted") }
            for c in posted { if let onReplied { onReplied(c) } else { append(c) } }
            return true
        } catch {
            notify(error.localizedDescription)
            return false
        }
    }

    /// A reply posted here: under this thread's replies, which open.
    private func append(_ c: Comment) {
        withAnimation(.easeOut(duration: 0.2)) {
            replies.append(c)
            showReplies = true
        }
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
            ForEach(replies) { CommentRow(comment: $0, small: true, onReplied: { append($0) }, notify: notify).padding(.leading, -12) }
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
        guard let page = try? await CommentPages.load(token, account: account) else { return }
        let known = Set(replies.map(\.id))
        replies += page.comments.filter { !known.contains($0.id) }
        repliesNext = page.continuation
    }
}

/// Loads comment pages as the account, so they carry its reactions and the commands to
/// react, reply and post; signed out once YouTube refuses the TV sign-in on its WEB
/// client (HTTP 400), for as long as the app runs.
@MainActor
enum CommentPages {
    private static var refused = false

    static func load(_ token: String, account: Account) async throws -> CommentPage {
        if account.signedIn, !refused, let access = try? await account.token() {
            do {
                return try await Core.comments(token, as: access)
            } catch {
                refused = true
                print("[st] signed-in comments refused (\(error.localizedDescription)): signed out from now on")
            }
        }
        return try await Core.comments(token)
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

/// The box for a new comment or a reply (Android's `CommentComposer`): the account's
/// picture, the text (up to four lines) and a send button while there is text.
private struct CommentComposer: View {
    let placeholder: String
    let avatar: String?
    var autofocus = false
    /// posts the text; true clears the box
    let send: (String) async -> Bool
    @State private var text = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Avatar(url: avatar ?? "", size: 28)
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.container, in: RoundedRectangle(cornerRadius: 18))
            let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button {
                Task {
                    sending = true
                    if await send(text) { text = ""; focused = false }
                    sending = false
                }
            } label: {
                if sending {
                    ProgressView().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .foregroundStyle(empty ? Theme.text2 : Theme.link)
                        .frame(width: 32, height: 32)
                }
            }
            .disabled(empty || sending)
            .accessibilityLabel("Send")
        }
        .onAppear { if autofocus { focused = true } }
    }
}
