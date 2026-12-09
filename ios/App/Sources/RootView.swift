import SwiftUI

/// Settings > General > Layout (Android `generalItems`).
enum LayoutPrefs {
    /// "home", "shorts", "subscriptions" or "library" (You)
    static let startPage = "startPage"
    /// 0: as many as fit (the adaptive grid); else that many
    static let gridColumns = "gridColumns"
    static let showNavLabels = "showNavLabels"

    static let startPages = [("home", "Home"), ("shorts", "Shorts"), ("subscriptions", "Subscriptions"), ("library", "You")]
    static let columns = [(0, "Automatic"), (1, "1 column"), (2, "2 columns"), (3, "3 columns"), (4, "4 columns")]
}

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

    /// The tab Stream Tube opens on (Settings > General > "Start page").
    static var start: Tab {
        switch UserDefaults.standard.string(forKey: LayoutPrefs.startPage) {
        case "shorts": .shorts
        case "subscriptions": .subscriptions
        case "library": .you
        default: .home
        }
    }
}

/// The app shell (Android `StreamTubeRoot`): the current tab, the mini player docked
/// above the bottom navigation, and the watch page over everything.
struct RootView: View {
    @EnvironmentObject private var model: PlayerModel
    @State private var tab = Tab.start
    @State private var searching = false
    @State private var fold = Fold()
    @State private var sideBar = SideBar()
    @AppStorage(FeedPrefs.hideShortsNavButton) private var hideShortsTab = false
    @AppStorage(PlayerPrefs.rotateToFullscreen) private var rotate = true
    @AppStorage(ShortsPrefs.fullscreen) private var shortsFullscreen = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Group {
                    if searching {
                        SearchView(close: { searching = false })
                    } else {
                        switch tab {
                        case .home: HomeView(openSearch: { searching = true })
                        case .shorts: ShortsView(openSearch: { searching = true }, goHome: { tab = .home })
                        case .subscriptions: SubscriptionsView(openSearch: { searching = true })
                        case .you: LibraryView(openSearch: { searching = true })
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .channelPage(closeOn: tab)
                // Settings > Shorts > "Full screen Shorts": neither under Shorts
                if model.video != nil && !model.expanded && !shortsImmersive {
                    MiniPlayer().transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !searching && !shortsImmersive {
                    BottomNav(tab: $tab)
                }
            }
            .background(Theme.bg)

            if model.expanded {
                WatchView()
                    // under fullscreen, a tap that misses the player (the home indicator's
                    // strip) must not open a related video on the page below
                    .allowsHitTesting(!model.fullscreen)
                    .transition(.move(edge: .bottom))
                    .zIndex(1)
            }

            // Android's fullscreen: the player alone, sideways, over everything
            if model.fullscreen && model.video != nil {
                Group {
                    if fold.upright {
                        // the iPhone Duo upright and half open: video above the fold, large
                        // controls below it
                        TabletopPlayer(model: model)
                    } else {
                        // the picture fills the screen; the controls stay inside the safe area,
                        // clear of the camera (the iPhone Duo's front screen has it in the corner)
                        ZStack {
                            Color.black.ignoresSafeArea()
                            PlayerSurface(model: model, fill: model.zoom).ignoresSafeArea()
                            if model.audioOnly, let video = model.video { AudioOnlyArt(video: video).ignoresSafeArea() }
                            PlayerControls(model: model, fullscreen: true)
                        }
                    }
                }
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .transition(.opacity)
                .zIndex(2)
                // swipe down to leave fullscreen: PlayerControls does it itself (Settings >
                // Gestures); the tabletop layout has no PlayerControls, so it is done here
                .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                    guard fold.upright, GesturePrefs.swipeToDismissEnabled else { return }
                    if v.translation.height > 80 && abs(v.translation.width) < v.translation.height { model.setFullscreen(false) }
                })
            }
        }
        .environment(\.fold, fold)
        // fullscreen stays upright on a half open Duo held upright (TabletopPlayer)
        .onChange(of: fold.upright, initial: true) { _, upright in model.stayUpright = upright }
        .environment(\.sideBar, sideBar)
        // the video menu's queue and "Play as audio" (kept apart from other menu actions)
        .environment(\.openVideo, model.openVideo)
        .transformEnvironment(\.videoMenuActions) {
            let actions = model.menuActions
            $0.playNext = actions.playNext
            $0.addToQueue = actions.addToQueue
            $0.playAsAudio = actions.playAsAudio
        }
        .background(HingeReader(halfOpen: $fold.halfOpen))
        .background(SideBarReader(sideBar: $sideBar).ignoresSafeArea())
        .background(
            // turning the phone sideways while watching goes fullscreen (Settings > Player >
            // "Rotate to fullscreen"), upright leaves it; with room for the page beside the
            // video (iPad, the iPhone Duo's inner screen) the watch page goes to two columns
            // instead
            GeometryReader { g in
                Color.clear.onChange(of: g.size, initial: true) { _, size in fold.window = size }
                .onChange(of: g.size.width > g.size.height) { _, landscape in
                    if landscape && rotate && verticalSizeClass == .compact && model.expanded && model.video != nil && !model.fullscreen {
                        withAnimation(.easeInOut(duration: 0.25)) { model.fullscreen = true }
                    } else if !landscape && model.fullscreen {
                        withAnimation(.easeInOut(duration: 0.25)) { model.fullscreen = false }
                    }
                }
            }
            .ignoresSafeArea()
        )
        .onChange(of: scenePhase) { _, phase in
            model.scenePhase(phase)
        }
        // "Hide Shorts button": off the Shorts tab when it goes
        .onChange(of: hideShortsTab, initial: true) { if hideShortsTab && tab == .shorts { tab = .home } }
    }
}

extension RootView {
    /// the Shorts tab on screen with "Full screen Shorts" on
    private var shortsImmersive: Bool { shortsFullscreen && tab == .shorts && !searching }
}

struct BottomNav: View {
    @Binding var tab: Tab
    @AppStorage(FeedPrefs.hideShortsNavButton) private var hideShortsTab = false
    @AppStorage(LayoutPrefs.showNavLabels) private var labels = true

    var body: some View {
        VStack(spacing: 0) {
            Theme.divider.frame(height: 1)
            HStack(spacing: 0) {
                ForEach(Tab.allCases.filter { !(hideShortsTab && $0 == .shorts) }, id: \.self) { t in
                    Button { tab = t } label: {
                        VStack(spacing: 2) {
                            Image(systemName: t == tab ? t.icon.1 : t.icon.0)
                                .font(.system(size: labels ? 20 : 22))
                                .frame(height: labels ? 24 : 26)
                                .contentTransition(.symbolEffect(.replace))
                            if labels { Text(t.title).font(.labelSmall) }
                        }
                        .accessibilityLabel(t.title)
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
                .accessibilityIdentifier("settingsButton")
        }
        .font(.system(size: 20))
        .foregroundStyle(Theme.text)
        .padding(.leading, 14).padding(.trailing, 4)
        .frame(height: 56)
        .sheet(isPresented: $showSettings) { SettingsSheet() }
    }
}

/// Where the iPhone Duo's inner screen folds: half open (on a table, or held like a laptop
/// or a book) or not, and the window's size, whose middle the fold runs through.
struct Fold: Equatable {
    var halfOpen = false
    var window: CGSize = .zero

    /// half open and held upright: the fold runs across, like a small laptop
    var upright: Bool { halfOpen && window.height > window.width }
}

extension EnvironmentValues {
    @Entry var fold = Fold()
}

/// Reads the hinge with `UIHingeInteraction` (iOS 27.1; earlier systems and devices
/// without a hinge never report it half open).
struct HingeReader: UIViewRepresentable {
    @Binding var halfOpen: Bool

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        if #available(iOS 27.1, *) {
            v.addInteraction(UIHingeInteraction { _, update in
                halfOpen = update.hinge?.status == .partiallyOpen
            })
        }
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {}
}

/// The system's vertical status bar (iOS 27.1: the iPhone Duo's front screen, and its
/// inner screen sideways): the edge it is on and how wide it is. Video and feeds reach
/// under it; buttons stay clear of it, and of the camera in it.
struct SideBar: Equatable {
    var edge: HorizontalEdge?
    var inset: CGFloat = 0
}

extension EnvironmentValues {
    @Entry var sideBar = SideBar()
}

extension View {
    /// Reaches under the vertical status bar, where there is one.
    func underSideBar() -> some View {
        modifier(UnderSideBar())
    }
}

extension View {
    /// Keeps a row's buttons clear of the vertical status bar, inside a view that reaches
    /// under it (`underSideBar`).
    func clearOfSideBar() -> some View {
        modifier(ClearOfSideBar())
    }
}

private struct ClearOfSideBar: ViewModifier {
    @Environment(\.sideBar) private var sideBar

    func body(content: Content) -> some View {
        content.padding(sideBar.edge == .leading ? .leading : .trailing, sideBar.edge == nil ? 0 : sideBar.inset)
    }
}

private struct UnderSideBar: ViewModifier {
    @Environment(\.sideBar) private var sideBar

    func body(content: Content) -> some View {
        content.ignoresSafeArea(.container, edges: sideBar.edge == .leading ? .leading : sideBar.edge == .trailing ? .trailing : [])
    }
}

/// Reads the vertical bar's edge (`verticalBarEdge`) and the window's inset on that edge
/// from a view spanning the window.
struct SideBarReader: UIViewRepresentable {
    @Binding var sideBar: SideBar

    final class Probe: UIView {
        var report: (SideBar) -> Void = { _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            if #available(iOS 27.1, *) {
                registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (self: Probe, _) in self.update() }
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            update()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            update()
        }

        func update() {
            var bar = SideBar()
            if #available(iOS 27.1, *) {
                let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
                switch traitCollection.verticalBarEdge {
                case .leading:
                    bar = SideBar(edge: .leading, inset: rtl ? safeAreaInsets.right : safeAreaInsets.left)
                case .trailing:
                    bar = SideBar(edge: .trailing, inset: rtl ? safeAreaInsets.left : safeAreaInsets.right)
                default:
                    break
                }
            }
            report(bar)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.report = { bar in
            DispatchQueue.main.async { if sideBar != bar { sideBar = bar } }
        }
        return v
    }

    func updateUIView(_ v: Probe, context: Context) {}
}
