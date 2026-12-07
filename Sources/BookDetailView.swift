import SwiftUI

struct BookDetailView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var router: AppRouter
    @State var book: Book
    var alternatives: [SearchBook] = []
    var searchHtml: String? = nil

    @State private var chapters: [Chapter] = []
    @State private var loading = false
    @State private var error: String?
    @State private var expanded = false
    @State private var cover: UIImage?
    @State private var toast: String?

    init(book: Book, alternatives: [SearchBook] = [], searchHtml: String? = nil) {
        let shelf = Store.shared.shelfBook(matching: book)
        _book = State(initialValue: shelf ?? book)
        self.alternatives = alternatives
        self.searchHtml = searchHtml
    }

    private var onShelf: Bool { store.isOnShelf(book) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 18) {
                    actionRow
                    if let e = error {
                        Label(e, systemImage: "exclamationmark.triangle").font(.footnote).foregroundColor(.orange)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                    introCard
                    tocCard
                    if alternatives.count > 1 { sourcesCard }
                }
                .padding(18)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { Task { await load(refresh: true) } } label: { Label("刷新目录", systemImage: "arrow.clockwise") }
                    if onShelf && !book.isLocal {
                        Button { Downloader.shared.download(book, from: 0, count: nil); toast = "开始缓存全本" } label: { Label("缓存全本", systemImage: "arrow.down.circle") }
                    }
                    if let u = URL(string: book.bookUrl), u.scheme?.hasPrefix("http") == true {
                        Link(destination: u) { Label("浏览器打开", systemImage: "safari") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task { if chapters.isEmpty { await load(refresh: false) } }
        .toast($toast)
    }

    private var header: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { g in
                ZStack {
                    LinearGradient.brand
                    if let img = cover {
                        Image(uiImage: img).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height).blur(radius: 26).opacity(0.75)
                    }
                    LinearGradient(colors: [.clear, Color(uiColor: .systemGroupedBackground)], startPoint: .center, endPoint: .bottom)
                }
            }
            .frame(height: 300)
            HStack(alignment: .bottom, spacing: 16) {
                CoverView(url: book.coverUrl, title: book.name, author: book.author).frame(width: 110)
                VStack(alignment: .leading, spacing: 6) {
                    Text(book.name).font(.title2.bold()).lineLimit(2)
                    if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundColor(.secondary) }
                    HStack(spacing: 4) {
                        ForEach(Array(book.kind.split(separator: ",").prefix(3).enumerated()), id: \.offset) { _, k in TagChip(text: String(k)) }
                        if !book.wordCount.isEmpty { TagChip(text: book.wordCount, color: .secondary) }
                    }
                    Label(book.originName, systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundColor(.brand)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
        }
        .task(id: book.coverUrl) { if !book.coverUrl.isEmpty { cover = await ImageCache.shared.load(book.coverUrl) } }
    }

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button {
                if onShelf {
                    if let b = store.shelfBook(matching: book) { store.removeBook(b) }
                    toast = "已移出书架"
                } else {
                    persistNew()
                    toast = "已加入书架"
                }
            } label: {
                Label(onShelf ? "已在书架" : "加入书架", systemImage: onShelf ? "checkmark" : "plus")
            }
            .buttonStyle(BrandButtonStyle(filled: false))

            Button {
                persistNew()
                router.open(store.shelfBook(matching: book) ?? book, chapter: nil)
            } label: {
                Label(book.hasRead ? "继续阅读" : "开始阅读", systemImage: "book.fill")
            }
            .buttonStyle(BrandButtonStyle())
            .disabled(loading && chapters.isEmpty)
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("简介").font(.headline)
            Text(book.intro.isEmpty ? (loading ? "加载中…" : "暂无简介") : book.intro)
                .font(.subheadline).foregroundColor(.secondary)
                .lineLimit(expanded ? nil : 5)
                .lineSpacing(4)
            if book.intro.count > 120 {
                Button(expanded ? "收起" : "展开全部") { withAnimation { expanded.toggle() } }.font(.caption.bold())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var tocCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("目录").font(.headline)
                Spacer()
                if loading { ProgressView() } else { Text("共 \(chapters.count) 章").font(.caption).foregroundColor(.secondary) }
            }
            if !book.latestChapter.isEmpty {
                HStack {
                    Text("最新").font(.caption.bold()).foregroundColor(.brand)
                    Text(book.latestChapter).font(.subheadline).lineLimit(1)
                }
            }
            if !chapters.isEmpty {
                NavigationLink {
                    ChapterListView(book: book, chapters: chapters) { idx in
                        persistNew()
                        router.open(store.shelfBook(matching: book) ?? book, chapter: idx)
                    }
                } label: {
                    HStack {
                        Text("查看全部章节").font(.subheadline)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }
                    .foregroundColor(.primary)
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("其他来源（\(alternatives.count)）").font(.headline)
            ForEach(alternatives) { alt in
                Button {
                    switchTo(alt)
                } label: {
                    HStack {
                        Image(systemName: alt.origin == book.origin ? "largecircle.fill.circle" : "circle")
                            .foregroundColor(.brand)
                        VStack(alignment: .leading) {
                            Text(alt.originName).font(.subheadline)
                            if !alt.latestChapter.isEmpty { Text(alt.latestChapter).font(.caption).foregroundColor(.secondary).lineLimit(1) }
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func switchTo(_ alt: SearchBook) {
        guard alt.origin != book.origin else { return }
        var nb = alt.toBook()
        nb.id = book.id
        nb.durChapterIndex = book.durChapterIndex
        nb.durChapterTitle = book.durChapterTitle
        nb.lastReadTime = book.lastReadTime
        nb.addedTime = book.addedTime
        nb.group = book.group
        book = nb
        chapters = []
        BookCache.delete(book.id)
        Task { await load(refresh: true) }
    }

    private func persistNew() {
        if let existing = store.shelfBook(matching: book) {
            var e = existing
            if e.coverUrl.isEmpty { e.coverUrl = book.coverUrl }
            if e.intro.isEmpty { e.intro = book.intro }
            e.totalChapters = max(e.totalChapters, chapters.count)
            if e.origin != book.origin || e.bookUrl != book.bookUrl {
                e.origin = book.origin; e.originName = book.originName; e.bookUrl = book.bookUrl; e.tocUrl = book.tocUrl
            }
            store.updateBook(e)
            book = e
        } else {
            book.totalChapters = chapters.count
            store.addBook(book)
        }
    }

    private func load(refresh: Bool) async {
        loading = true
        error = nil
        defer { loading = false }
        if book.isLocal {
            chapters = BookCache.loadToc(book.id) ?? []
            return
        }
        guard let src = store.source(for: book.origin) else { error = "书源不存在或已删除"; return }
        do {
            if !refresh, let cached = BookCache.loadToc(book.id), !cached.isEmpty, !book.intro.isEmpty {
                chapters = cached
                return
            }
            let engine = SourceEngine(source: src)
            let (info, html) = try await engine.bookInfo(book)
            var b = info
            if b.tocUrl == b.bookUrl, html == nil, let sh = searchHtml { _ = sh }
            let list = try await engine.toc(b, html: html)
            if list.isEmpty { error = "目录为空，可能书源已失效" }
            b.totalChapters = list.count
            if let l = list.last { b.latestChapter = l.title }
            book = b
            chapters = list
            BookCache.saveToc(list, b.id)
            if store.isOnShelf(b) { store.updateBook(b) }
        } catch {
            self.error = "加载失败：\(error.localizedDescription)"
            if let cached = BookCache.loadToc(book.id) { chapters = cached }
        }
    }
}

struct ChapterListView: View {
    let book: Book
    let chapters: [Chapter]
    var onSelect: (Int) -> Void
    @State private var query = ""
    @State private var reversed = false

    var filtered: [Chapter] {
        var l = query.isEmpty ? chapters : chapters.filter { $0.title.localizedCaseInsensitiveContains(query) }
        if reversed { l.reverse() }
        return l
    }

    var body: some View {
        ScrollViewReader { proxy in
            List(filtered) { c in
                Button { onSelect(c.index) } label: {
                    HStack {
                        Text(c.title).font(c.isVolume ? .headline : .subheadline)
                            .foregroundColor(c.index == book.durChapterIndex ? .brand : .primary)
                        Spacer()
                        if BookCache.hasContent(book.id, c.index) {
                            Image(systemName: "arrow.down.circle.fill").font(.caption).foregroundColor(.green.opacity(0.7))
                        }
                    }
                }
                .id(c.index)
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "搜索章节")
            .navigationTitle("目录（\(chapters.count)）")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { reversed.toggle() } label: { Image(systemName: "arrow.up.arrow.down") }
                }
            }
            .onAppear { proxy.scrollTo(book.durChapterIndex, anchor: .center) }
        }
    }
}
