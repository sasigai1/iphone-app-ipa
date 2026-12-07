import SwiftUI

@main
struct ShijuanApp: App {
    @StateObject private var store = Store.shared
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(.brand)
        }
    }
}

final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    @Published var readingBook: Book?
    @Published var readingStartChapter: Int?
    @Published var tab: Int = 0

    func open(_ book: Book, chapter: Int? = nil) {
        readingStartChapter = chapter
        readingBook = book
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @StateObject private var router = AppRouter.shared

    var body: some View {
        TabView(selection: $router.tab) {
            BookshelfView()
                .tabItem { Label("书架", systemImage: "books.vertical.fill") }.tag(0)
            ExploreView()
                .tabItem { Label("发现", systemImage: "safari.fill") }.tag(1)
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }.tag(2)
            MineView()
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }.tag(3)
        }
        .environmentObject(router)
        .fullScreenCover(item: $router.readingBook) { book in
            ReaderView(book: book, startChapter: router.readingStartChapter)
                .environmentObject(store)
        }
    }
}
