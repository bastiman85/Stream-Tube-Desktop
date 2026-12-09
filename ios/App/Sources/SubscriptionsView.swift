import SwiftUI

/// The Subscriptions tab: the signed-in account's subscriptions feed, or a sign-in prompt.
struct SubscriptionsView: View {
    var openSearch: () -> Void
    @EnvironmentObject private var account: Account
    @StateObject private var list = SignedInList()
    @AppStorage(ContentLocale.languageKey) private var language = ""
    @AppStorage(ContentLocale.regionKey) private var region = ""

    var body: some View {
        VStack(spacing: 0) {
            MainTopBar(openSearch: openSearch)
            if account.signedIn {
                VideoFeed(list: list, empty: "No new videos from your subscriptions.", filtering: .feed)
            } else {
                ScrollView {
                    SignInPrompt(icon: "play.rectangle.on.rectangle", title: "Don't miss new videos", text: "Sign in to see the latest from the channels you subscribe to.")
                        .padding(.top, 40)
                }
            }
        }
        .task(id: "\(account.info?.name ?? "")|\(language)|\(region)") {
            list.reset()
            guard account.signedIn else { return }
            await list.load(account) { try await Core.subscriptions($0) }
        }
    }
}
