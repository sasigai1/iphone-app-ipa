import SwiftUI

struct ExploreView: View {
    @EnvironmentObject var store: Store
    @AppStorage("explore.source") private var sourceUrl = ""
    @State private var kinds: [ExploreKind] = []
    @State private var selectedKind: ExploreKind?
    @State private var books: [SearchBook] = []
    @State private var page = 1
    @State private var loading = false
    @State private var noMore = false
    @State private var error: String?

    private var exploreSources: [BookSource] { store.sources.filter { $0.enabled && $0.enabledExplore && $0.hasExplore } }
    private var current: BookSource? { exploreSources.first { $0.bookSourceUrl == sourceUrl } ?? exploreSources.first }

    var body: some View {
        NavigationStack {
            Group {
                if exploreSources.isEmpty {
                    VStack {
                        Spacer()
                        EmptyStateView(icon: "safari", title: "暂无发现内容", message: "导入带「发现」规则的书源后，这里会显示分类、排行和书单。")
                        Spacer()
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            kindsView
                            if let e = error {
                                Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(.orange).padding(.horizontal, 18)
                            }
                            ForEach(books) { b in
                                NavigationLink {
                                    BookDetailView(book: b.toBook(), alternatives: [b])
                                } label: {
                                    SearchBookRow(book: b)
                                        .padding(12)
                                        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 18)
                                .onAppear { if b.id == books.last?.id { Task { await loadMore() } } }
                            }
                            if loading {
                                HStack { Spacer(); ProgressView(); Spacer() }.padding()
                            } else if noMore && !books.isEmpty {
                                Text("— 没有更多了 —").font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity).padding()
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .refreshable { await reload() }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("发现")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !exploreSources.isEmpty {
                        Menu {
                            ForEach(exploreSources) { s in
                                Button {
                                    sourceUrl = s.bookSourceUrl
                                    setup()
                                } label: {
                                    if s.bookSourceUrl == current?.bookSourceUrl { Label(s.bookSourceName, systemImage: "checkmark") } else { Text(s.bookSourceName) }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(current?.bookSourceName ?? "").font(.subheadline.weight(.medium)).lineLimit(1)
                                Image(systemName: "chevron.down").font(.caption2.bold())
                            }
                            .frame(maxWidth: 170)
                        }
                    }
                }
            }
            .onAppear { if kinds.isEmpty { setup() } }
        }
    }

    private var kindsView: some View {
        FlowLayout(spacing: 8) {
            ForEach(kinds) { k in
                if let _ = k.url {
                    Button {
                        selectedKind = k
                        Task { await reload() }
                    } label: {
                        Text(k.title)
                            .font(.subheadline.weight(selectedKind?.id == k.id ? .semibold : .regular))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(selectedKind?.id == k.id ? AnyShapeStyle(LinearGradient.brand) : AnyShapeStyle(Color.cardBG), in: Capsule())
                            .foregroundColor(selectedKind?.id == k.id ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(k.title).font(.caption.bold()).foregroundColor(.secondary).padding(.vertical, 7)
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private func setup() {
        guard let s = current else { kinds = []; return }
        let src = s
        Task {
            let ks = await Task.detached { SourceEngine.exploreKinds(src) }.value
            kinds = ks
            selectedKind = ks.first { $0.url != nil }
            books = []
            await reload()
        }
    }

    private func reload() async {
        page = 1
        noMore = false
        books = []
        await fetch()
    }

    private func loadMore() async {
        guard !loading, !noMore, !books.isEmpty else { return }
        page += 1
        await fetch()
    }

    private func fetch() async {
        guard let s = current, let url = selectedKind?.url else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let list = try await SourceEngine(source: s).explore(url, page: page)
            let fresh = list.filter { n in !books.contains { $0.bookUrl == n.bookUrl } }
            if fresh.isEmpty { noMore = true }
            books += fresh
            if !url.contains("{{page}}") && !url.contains("<") { noMore = true }
        } catch {
            self.error = error.localizedDescription
            noMore = true
        }
    }
}
