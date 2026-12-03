import SwiftUI
import UserNotifications
import Observation

@main
struct EaseaApp: App {
    @State private var store: ProjectStore
    @State private var settings: AppSettings
    @State private var queue: CutQueue
    @State private var router = Router()
    @State private var library = VideoLibrary()
    @State private var account: CloudAccount
    @State private var sync: CloudSync
    @Environment(\.scenePhase) private var scenePhase
    private static let notificationRouter = NotificationRouter()

    init() {
        let store = ProjectStore()
        let settings = AppSettings()
        _store = State(initialValue: store)
        _settings = State(initialValue: settings)
        _queue = State(initialValue: CutQueue(store: store, settings: settings))
        let account = CloudAccount()
        _account = State(initialValue: account)
        _sync = State(initialValue: CloudSync(store: store, account: account))
        UNUserNotificationCenter.current().delegate = Self.notificationRouter
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(settings)
                .environment(queue)
                .environment(router)
                .environment(account)
                .environment(library)
                .preferredColorScheme(.dark)
                .tint(Theme.brand)
                .environment(sync)
                .onAppear {
                    Self.notificationRouter.onOpenProject = { router.open($0) }
                }
                .onChange(of: scenePhase) { _, phase in
                    // Pick up cuts made on other devices whenever the app comes back.
                    if phase == .active { Task { await sync.sync() } }
                }
                #if os(macOS)
                .frame(minWidth: 900, minHeight: 640)
                #endif
        }
        #if os(macOS)
        .windowToolbarStyle(.unified)
        #endif
    }
}

/// App-wide navigation state, so notifications can deep-link to an edit.
@MainActor
@Observable
final class Router {
    enum Tab: Hashable { case library, search, you }
    var tab: Tab = .library
    var libraryPath: [LibraryRoute] = []

    func open(_ projectID: UUID) {
        tab = .library
        libraryPath = [.edit(projectID)]
    }
}

/// Library first, with a floating Library / Search / You bar.
struct RootView: View {
    @Environment(Router.self) private var router

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch router.tab {
                case .library: LibraryView()
                case .search: SearchView()
                case .you: YouView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if router.tab != .library || router.libraryPath.isEmpty {
                TabBar()
                    .padding(.bottom, 8)
            }
        }
        .background(Theme.background)
    }
}

private struct TabBar: View {
    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 4) {
            item(.library, "Library", "square.grid.2x2")
            item(.search, "Search", "magnifyingglass")
            item(.you, "You", "person")
        }
        .padding(.horizontal, 6)
        .frame(height: 64)
        .background(Color(red: 0.11, green: 0.118, blue: 0.133).opacity(0.92), in: Capsule())
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.06)))
        .shadow(color: .black.opacity(0.6), radius: 24, y: 8)
    }

    private func item(_ tab: Router.Tab, _ title: String, _ icon: String) -> some View {
        let selected = router.tab == tab
        return Button { router.tab = tab } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19, weight: .light))
                Text(title).font(.system(size: 11, weight: selected ? .medium : .regular))
            }
            .frame(width: 88, height: 52)
            .background(selected ? Color.white.opacity(0.08) : .clear, in: Capsule())
            .foregroundStyle(selected ? Theme.brand : Theme.secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
