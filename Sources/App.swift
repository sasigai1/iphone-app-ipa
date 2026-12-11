import SwiftUI

@main
struct YuqingApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppState()
    @Environment(\.scenePhase) private var phase
    @AppStorage("appearance") private var appearance = 0

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .tint(Theme.cyan)
                .preferredColorScheme(appearance == 1 ? .dark : appearance == 2 ? .light : nil)
        }
        .onChange(of: phase) { p in
            switch p {
            case .background:
                AlertChecker.schedule()
            case .active:
                if app.loggedIn {
                    Task {
                        await AlertChecker.check(notify: false)
                        await app.refreshAlertCount()
                    }
                }
            default: break
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        ZStack {
            if app.loggedIn {
                MainTabView()
                    .transition(.opacity)
            } else {
                LoginView()
                    .transition(.opacity)
            }
            LiveBanner()
            ToastOverlay()
        }
        .animation(.easeInOut(duration: 0.35), value: app.loggedIn)
        .task {
            if app.loggedIn {
                app.startLive()
                await app.verify()
                await app.refreshAlertCount()
            }
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        TabView(selection: $app.selectedTab) {
            NavigationStack { DashboardView() }
                .tabItem { Label("总览", systemImage: "dot.radiowaves.left.and.right") }
                .tag(0)
            KeywordsView()
                .tabItem { Label("关键词", systemImage: "scope") }
                .tag(1)
            NavigationStack { AlertsView() }
                .tabItem { Label("预警", systemImage: "bell.badge.fill") }
                .badge(app.pendingAlertCount)
                .tag(2)
            NavigationStack { SearchHubView() }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(3)
            NavigationStack { MeView() }
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(4)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAlerts)) { _ in app.selectedTab = 2 }
    }
}
