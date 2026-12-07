import SwiftUI

struct SearchGroup: Identifiable, Hashable {
    var id: String { name + "|" + author }
    var name: String
    var author: String
    var books: [SearchBook]
    var best: SearchBook {
        books.first(where: { !$0.coverUrl.isEmpty && !$0.intro.isEmpty }) ?? books.first(where: { !$0.coverUrl.isEmpty }) ?? books[0]
    }
}

@MainActor
final class SearchModel: ObservableObject {
    @Published var results: [SearchGroup] = []
    @Published var running = false
    @Published var done = 0
    @Published var total = 0
    @Published var failed = 0
    @Published var keyword = ""
    private var task: Task<Void, Never>?

    func start(_ key: String, sources: [BookSource], precise: Bool) {
        task?.cancel()
        let k = key.trimmed
        guard !k.isEmpty else { return }
        keyword = k
        results = []
        done = 0
        failed = 0
        total = sources.count
        running = true
        task = Task { [weak self] in
            await withTaskGroup(of: [SearchBook]?.self) { group in
                var idx = 0
                let limit = 10
                while idx < min(limit, sources.count) {
                    let s = sources[idx]
                    group.addTask { try? await SourceEngine(source: s).search(k) }
                    idx += 1
                }
                while let r = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    self?.merge(r, key: k, precise: precise)
                    if idx < sources.count {
                        let s = sources[idx]
                        group.addTask { try? await SourceEngine(source: s).search(k) }
                        idx += 1
                    }
                }
            }
            self?.running = false
        }
    }

    func stop() {
        task?.cancel()
        running = false
    }

    private func merge(_ list: [SearchBook]?, key: String, precise: Bool) {
        done += 1
        guard let list = list else { failed += 1; return }
        var res = results
        for b in list {
            if precise && !(b.name.contains(key) || b.author.contains(key)) { continue }
            if let i = res.firstIndex(where: { $0.name == b.name && ($0.author == b.author || $0.author.isEmpty || b.author.isEmpty) }) {
                if !res[i].books.contains(where: { $0.origin == b.origin }) { res[i].books.append(b) }
                if res[i].author.isEmpty { res[i].author = b.author }
            } else {
                res.append(SearchGroup(name: b.name, author: b.author, books: [b]))
            }
        }
        // rank: exact name first, then by source count
        res.sort { a, b in
            let ea = a.name == key ? 2 : (a.name.hasPrefix(key) || a.author == key ? 1 : 0)
            let eb = b.name == key ? 2 : (b.name.hasPrefix(key) || b.author == key ? 1 : 0)
            if ea != eb { return ea > eb }
            return a.books.count > b.books.count
        }
        results = res
    }
}

struct SearchView: View {
    @EnvironmentObject var store: Store
    @StateObject private var model = SearchModel()
    @State private var text = ""
    @State private var group = ""
    @AppStorage("search.precise") private var precise = true

    var body: some View {
        NavigationStack {
            List {
                if model.results.isEmpty && !model.running {
                    idleSection
                } else {
                    if model.running || model.total > 0 {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(model.running ? "正在搜索…" : "搜索完成").font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text("\(model.done)/\(model.total) 书源 · \(model.results.count) 本").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                                    if model.running {
                                        Button("停止") { model.stop() }.font(.caption.bold()).buttonStyle(.borderless)
                                    }
                                }
                                ProgressView(value: Double(model.done), total: Double(max(model.total, 1))).tint(.brand)
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                    Section {
                        ForEach(model.results) { g in
                            NavigationLink {
                                BookDetailView(book: g.best.toBook(), alternatives: g.books, searchHtml: g.best.tocHtml)
                            } label: {
                                SearchBookRow(book: g.best, sourcesCount: g.books.count)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("搜索")
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "书名 / 作者")
            .onSubmit(of: .search) { run(text) }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Toggle("精准搜索", isOn: $precise)
                        Picker("书源分组", selection: $group) {
                            Text("全部书源").tag("")
                            ForEach(store.sourceGroups, id: \.self) { Text($0).tag($0) }
                        }
                    } label: { Image(systemName: "slider.horizontal.3") }
                }
            }
        }
    }

    @ViewBuilder
    private var idleSection: some View {
        if store.enabledSources.filter({ $0.hasSearch }).isEmpty {
            Section {
                VStack(spacing: 12) {
                    EmptyStateView(icon: "square.stack.3d.up.slash", title: "还没有可用书源", message: "在「我的 → 书源管理」里导入阅读 3.0 格式的书源后即可搜索。")
                    NavigationLink { SourceManagerView() } label: { Text("去导入书源") }
                        .buttonStyle(BrandButtonStyle())
                        .padding(.horizontal, 40)
                }
                .padding(.vertical, 30)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
        } else {
            if !store.searchHistory.isEmpty {
                Section {
                    FlowLayout(spacing: 8) {
                        ForEach(store.searchHistory, id: \.self) { h in
                            Button { text = h; run(h) } label: {
                                Text(h).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    HStack {
                        Text("搜索历史")
                        Spacer()
                        Button("清空") { store.searchHistory = [] }.font(.caption)
                    }
                }
            }
            Section("书源") {
                Label("\(store.enabledSources.filter { $0.hasSearch }.count) 个书源可用于搜索", systemImage: "checkmark.seal")
                    .foregroundColor(.secondary)
            }
        }
    }

    private func run(_ k: String) {
        guard !k.trimmed.isEmpty else { return }
        store.addHistory(k)
        var sources = store.enabledSources.filter { $0.hasSearch }
        if !group.isEmpty { sources = sources.filter { $0.groupList.contains(group) } }
        sources.sort { ($0.weight ?? 0) > ($1.weight ?? 0) }
        model.start(k, sources: sources, precise: precise)
    }
}
