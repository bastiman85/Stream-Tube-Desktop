import SwiftUI

enum Tab: CaseIterable {
    case home, shorts, subscriptions, you

    var title: String {
        switch self {
        case .home: "Home"
        case .shorts: "Shorts"
        case .subscriptions: "Subscriptions"
        case .you: "You"
        }
    }

    /// outlined / filled, like the Android bottom navigation
    var icon: (String, String) {
        switch self {
        case .home: ("house", "house.fill")
        case .shorts: ("film.stack", "film.stack.fill")
        case .subscriptions: ("play.rectangle.on.rectangle", "play.rectangle.on.rectangle.fill")
        case .you: ("play.square.stack", "play.square.stack.fill")
        }
    }
}

/// The app shell (Android `StreamTubeRoot`): the current tab, the mini player docked
/// above the bottom navigation, and the watch page over everything.
struct RootView: View {
    @EnvironmentObject private var model: PlayerModel
    @State private var tab = Tab.home
    @State private var searching = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Group {
                    if searching {
                        SearchView(close: { searching = false })
                    } else {
                        switch tab {
                        case .home: HomeView(openSearch: { searching = true })
                        default: Placeholder(tab: tab, openSearch: { searching = true })
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                if model.video != nil && !model.expanded {
                    MiniPlayer().transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !searching {
                    BottomNav(tab: $tab)
                }
            }
            .background(Theme.bg)

            if model.expanded {
                WatchView()
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.setBackground(phase == .background)
        }
    }
}

struct BottomNav: View {
    @Binding var tab: Tab

    var body: some View {
        VStack(spacing: 0) {
            Theme.divider.frame(height: 1)
            HStack(spacing: 0) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button { tab = t } label: {
                        VStack(spacing: 2) {
                            Image(systemName: t == tab ? t.icon.1 : t.icon.0)
                                .font(.system(size: 20))
                                .frame(height: 24)
                                .contentTransition(.symbolEffect(.replace))
                            Text(t.title).font(.labelSmall)
                        }
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity, minHeight: 56)
                    }
                }
            }
        }
        .background(Theme.bg)
    }
}

/// `MainTopBar`: the logo, then Search and Settings.
struct MainTopBar: View {
    var openSearch: () -> Void
    @State private var showSettings = false

    var body: some View {
        HStack(spacing: 0) {
            AppLogo()
            Spacer()
            Button(action: openSearch) { Image(systemName: "magnifyingglass").frame(width: 48, height: 48) }
            Button { showSettings = true } label: { Image(systemName: "gearshape").frame(width: 48, height: 48) }
        }
        .font(.system(size: 20))
        .foregroundStyle(Theme.text)
        .padding(.leading, 14).padding(.trailing, 4)
        .frame(height: 56)
        .sheet(isPresented: $showSettings) {
            ContentUnavailableView("Settings", systemImage: "gearshape", description: Text("Not in the prototype yet."))
                .presentationDetents([.medium])
        }
    }
}

struct Placeholder: View {
    let tab: Tab
    var openSearch: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            MainTopBar(openSearch: openSearch)
            ContentUnavailableView(tab.title, systemImage: tab.icon.0, description: Text("Not in the prototype yet."))
                .frame(maxHeight: .infinity)
        }
    }
}
