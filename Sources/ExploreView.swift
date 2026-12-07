import SwiftUI

/// Caches parsed explore categories so switching tabs / sources never re-runs JS.
@MainActor
final class ExploreKindCache {
    static let shared = ExploreKindCache()
    private var map: [String: [ExploreKind]] = [:]
    func get(_ s: BookSource) -> [ExploreKind]? { map[s.bookSourceUrl + "|" + (s.exploreUrl ?? "").prefix(64)] }
    func set(_ s: BookSource, _ k: [ExploreKind]) { map[s.bookSourceUrl + "|" + (s.exploreUrl ?? "").prefix(64)] = k }
}

struct ExploreView: View {
    @EnvironmentObject var store: Store
    @AppStorage("explore.source") private var sourceUrl = ""
    @AppStorage("explore.grid") private var grid = true
    @State private var kinds: [ExploreKind] = []
    @State private var kindsLoading = false
    @State private var kindsExpanded = false
    @State private var selectedKind: ExploreKind?
    @State private var books: [SearchBook] = []
    @State private var page = 1
    @State private var loading = false
    @State private var noMore = false
    @State private var error: String?
    @State private var showPicker = false
    @State private var generation = 0
    @State private var loadedFor = ""

    private var current: BookSource? {
        let list = store.exploreSources
        if !sourceUrl.isEmpty, let s = store.source(for: sourceUrl), s.enabled, s.hasExplore { return s }
        return list.first
    }

    private let columns = [GridItem(.adaptive(minimum: 98, maximum: 140), spacing: 16, alignment: .top)]

    var body: some View {
        NavigationStack {
            Group {
                if store.exploreSources.isEmpty {
                    VStack {
                        Spacer()
                        EmptyStateView(icon: "safari", title: "暂无发现内容", message: "导入带「发现」规则的书源后，这里会显示分类、排行和书单。")
                        Spacer()
                    }
                } else {
                    content
                }
            }
            .background(Color.pageBG)
            .navigationTitle("发现")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { grid.toggle() } label: { Image(systemName: grid ? "list.bullet" : "square.grid.3x2") }
                }
            }
            .sheet(isPresented: $showPicker) {
                SourcePickerSheet(sources: store.exploreSources, selected: current?.bookSourceUrl ?? "") { s in
                    sourceUrl = s.bookSourceUrl
                    setup(force: true)
                }
                .presentationDetents([.medium, .large])
            }
            .onAppear {
                if loadedFor != (current?.bookSourceUrl ?? "") { setup(force: false) }
            }
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18, pinnedViews: []) {
                sourceHeader
                kindsView
                if let e = error {
                    Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(.secondary).padding(.horizontal, 20)
                }
                if grid {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                        ForEach(books) { b in
                            NavigationLink { BookDetailView(book: b.toBook(), alternatives: [b]) } label: { gridCell(b) }
                                .buttonStyle(.plain)
                                .onAppear { if b.id == books.last?.id { Task { await loadMore() } } }
                        }
                    }
                    .padding(.horizontal, 20)
                } else {
                    ForEach(books) { b in
                        NavigationLink { BookDetailView(book: b.toBook(), alternatives: [b]) } label: {
                            SearchBookRow(book: b).padding(.horizontal, 20)
                        }
                        .buttonStyle(.plain)
                        .onAppear { if b.id == books.last?.id { Task { await loadMore() } } }
                        Divider().padding(.leading, 100)
                    }
                }
                if loading {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding()
                } else if noMore && !books.isEmpty {
                    Text("— 没有更多了 —").font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity).padding()
                } else if books.isEmpty && !kindsLoading && error == nil && selectedKind == nil && !kinds.isEmpty {
                    Text("选一个分类开始浏览").font(.footnote).foregroundColor(.secondary).frame(maxWidth: .infinity).padding()
                }
            }
            .padding(.vertical, 8)
        }
        .refreshable { await reload() }
    }

    private var sourceHeader: some View {
        Button { showPicker = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Color.brand, in: Circle())
                    .foregroundColor(.onBrand)
                VStack(alignment: .leading, spacing: 2) {
                    Text(current?.bookSourceName ?? "").font(.headline).lineLimit(1)
                    Text("共 \(store.exploreSources.count) 个可发现书源 · 点此切换").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold()).foregroundColor(.secondary)
            }
            .padding(14)
            .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var kindsView: some View {
        if kindsLoading {
            HStack(spacing: 8) { ProgressView(); Text("正在加载分类…").font(.footnote).foregroundColor(.secondary) }
                .padding(.horizontal, 20)
        } else if !kinds.isEmpty {
            let limit = 18
            let shown = kindsExpanded ? kinds : Array(kinds.prefix(limit))
            VStack(alignment: .leading, spacing: 10) {
                FlowLayout(spacing: 8) {
                    ForEach(shown) { k in
                        if k.url != nil {
                            let on = selectedKind?.id == k.id
                            Button {
                                selectedKind = k
                                Task { await reload() }
                            } label: {
                                Text(k.title)
                                    .font(.subheadline.weight(on ? .semibold : .regular))
                                    .padding(.horizontal, 13).padding(.vertical, 7)
                                    .background(on ? Color.brand : Color.cardBG, in: Capsule())
                                    .overlay(Capsule().stroke(on ? Color.clear : Color.hairline, lineWidth: 0.5))
                                    .foregroundColor(on ? .onBrand : .primary)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(k.title).font(.caption.bold()).foregroundColor(.secondary).padding(.vertical, 7)
                        }
                    }
                }
                if kinds.count > limit {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { kindsExpanded.toggle() } } label: {
                        Label(kindsExpanded ? "收起" : "展开全部 \(kinds.count) 个分类", systemImage: kindsExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.medium)).foregroundColor(.secondary)
                    }
                }
            }
            .padding(.horizontal, 20)
        } else if current != nil {
            Text("这个书源没有可用的发现分类").font(.footnote).foregroundColor(.secondary).padding(.horizontal, 20)
        }
    }

    private func gridCell(_ b: SearchBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(url: b.coverUrl, title: b.name, author: b.author)
            Text(b.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(b.author.isEmpty ? b.kind : b.author).font(.caption2).foregroundColor(.secondary).lineLimit(1)
        }
    }

    private func setup(force: Bool) {
        guard let s = current else { kinds = []; return }
        loadedFor = s.bookSourceUrl
        generation += 1
        let gen = generation
        books = []; error = nil; noMore = false; kindsExpanded = false
        if let cached = ExploreKindCache.shared.get(s), !force || !cached.isEmpty {
            kinds = cached
            selectedKind = cached.first { $0.url != nil }
            Task { await reload() }
            return
        }
        kinds = []; selectedKind = nil; kindsLoading = true
        let src = s
        Task {
            let ks = await Task.detached(priority: .userInitiated) { SourceEngine.exploreKinds(src) }.value
            guard gen == generation else { return }
            ExploreKindCache.shared.set(src, ks)
            kindsLoading = false
            kinds = ks
            selectedKind = ks.first { $0.url != nil }
            await reload()
        }
    }

    private func reload() async {
        generation += 1
        page = 1
        noMore = false
        books = []
        await fetch(generation)
    }

    private func loadMore() async {
        guard !loading, !noMore, !books.isEmpty else { return }
        page += 1
        await fetch(generation)
    }

    private func fetch(_ gen: Int) async {
        guard let s = current, let url = selectedKind?.url else { return }
        loading = true
        error = nil
        let p = page
        do {
            let list = try await Task.detached(priority: .userInitiated) { try await SourceEngine(source: s).explore(url, page: p) }.value
            guard gen == generation else { return }
            var seen = Set(books.map { $0.bookUrl })
            let fresh = list.filter { seen.insert($0.bookUrl).inserted }
            if fresh.isEmpty { noMore = true }
            books += fresh
            if !url.contains("{{page}}") && !url.contains("<") && !url.contains("{{") { noMore = true }
        } catch {
            guard gen == generation else { return }
            self.error = error.localizedDescription
            noMore = true
        }
        loading = false
    }
}

struct SourcePickerSheet: View {
    let sources: [BookSource]
    let selected: String
    let onPick: (BookSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [BookSource] {
        query.isEmpty ? sources : sources.filter { $0.bookSourceName.localizedCaseInsensitiveContains(query) || ($0.bookSourceGroup ?? "").localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { s in
                Button {
                    onPick(s)
                    dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.bookSourceName).foregroundColor(.primary).lineLimit(1)
                            if let g = s.bookSourceGroup, !g.isEmpty { Text(g).font(.caption2).foregroundColor(.secondary).lineLimit(1) }
                        }
                        Spacer()
                        if s.bookSourceUrl == selected { Image(systemName: "checkmark").font(.body.bold()) }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索书源")
            .navigationTitle("切换书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
