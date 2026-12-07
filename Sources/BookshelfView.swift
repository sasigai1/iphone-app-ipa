import SwiftUI
import UniformTypeIdentifiers

enum ShelfSort: String, CaseIterable, Identifiable {
    case recent = "最近阅读", update = "最近更新", added = "加入时间", name = "书名"
    var id: String { rawValue }
}

struct BookshelfView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var router: AppRouter
    @AppStorage("shelf.grid") private var grid = true
    @AppStorage("shelf.sort") private var sortRaw = ShelfSort.recent.rawValue
    @State private var group = ""
    @State private var checking = false
    @State private var checkProgress = 0
    @State private var toast: String?
    @State private var showImporter = false
    @State private var groupEditBook: Book?
    @State private var groupName = ""
    @State private var detailBook: Book?
    @State private var deleteBook: Book?

    private var sort: ShelfSort { ShelfSort(rawValue: sortRaw) ?? .recent }

    private var shelf: [Book] {
        var list = store.books
        if !group.isEmpty { list = list.filter { $0.group == group } }
        switch sort {
        case .recent: list.sort { ($0.pinned ? 1 : 0, $0.lastReadTime, $0.addedTime) > ($1.pinned ? 1 : 0, $1.lastReadTime, $1.addedTime) }
        case .update: list.sort { ($0.pinned ? 1 : 0, $0.newChapters, $0.lastCheckTime) > ($1.pinned ? 1 : 0, $1.newChapters, $1.lastCheckTime) }
        case .added: list.sort { ($0.pinned ? 1 : 0, $0.addedTime) > ($1.pinned ? 1 : 0, $1.addedTime) }
        case .name: list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return list
    }

    private var lastRead: Book? {
        store.books.filter { $0.hasRead }.max { $0.lastReadTime < $1.lastReadTime }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.books.isEmpty {
                    emptyView
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            searchBar
                            if let b = lastRead, group.isEmpty { ContinueCard(book: b) }
                            if !store.groups.isEmpty { groupChips }
                            if checking {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("正在检查更新 \(checkProgress)/\(store.books.filter { !$0.isLocal }.count)").font(.footnote).foregroundColor(.secondary)
                                }
                            }
                            HStack {
                                Text(group.isEmpty ? "全部书籍" : group).font(.title3.bold())
                                Text("\(shelf.count)").font(.subheadline).foregroundColor(.secondary)
                                Spacer()
                            }
                            if grid { gridView } else { listView }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 30)
                    }
                    .refreshable { await checkUpdates() }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("书架")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { menu }
            }
            .navigationDestination(isPresented: Binding(get: { detailBook != nil }, set: { if !$0 { detailBook = nil } })) { if let b = detailBook { BookDetailView(book: b) } }
            .onChange(of: showImporter) { v in
                guard v else { return }
                showImporter = false
                DocPicker.present(types: [.plainText, .text, .data]) { urls in importLocal(.success(urls)) }
            }
            .alert("设置分组", isPresented: Binding(get: { groupEditBook != nil }, set: { if !$0 { groupEditBook = nil } })) {
                TextField("分组名（留空移出分组）", text: $groupName)
                Button("确定") {
                    if var b = groupEditBook { b.group = groupName.trimmed; store.updateBook(b) }
                    groupEditBook = nil
                }
                Button("取消", role: .cancel) { groupEditBook = nil }
            }
            .confirmationDialog("移出书架？", isPresented: Binding(get: { deleteBook != nil }, set: { if !$0 { deleteBook = nil } }), titleVisibility: .visible) {
                Button("移出并删除缓存", role: .destructive) { if let b = deleteBook { withAnimation { store.removeBook(b) } }; deleteBook = nil }
            } message: { Text(deleteBook?.name ?? "") }
            .toast($toast)
        }
    }

    private var searchBar: some View {
        Button { router.tab = 2 } label: {
            HStack {
                Image(systemName: "magnifyingglass")
                Text("搜索书名或作者")
                Spacer()
            }
            .font(.subheadline)
            .foregroundColor(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var groupChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", selected: group.isEmpty) { group = "" }
                ForEach(store.groups, id: \.self) { g in chip(g, selected: group == g) { group = g } }
            }
        }
    }

    private func chip(_ t: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.easeInOut(duration: 0.2)) { action() } }) {
            Text(t).font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? AnyShapeStyle(LinearGradient.brand) : AnyShapeStyle(Color.cardBG), in: Capsule())
                .foregroundColor(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var gridView: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 98, maximum: 140), spacing: 16)], spacing: 22) {
            ForEach(shelf) { b in
                Button { router.open(b) } label: { ShelfGridItem(book: b) }
                    .buttonStyle(.plain)
                    .contextMenu { contextMenu(b) }
            }
        }
    }

    private var listView: some View {
        LazyVStack(spacing: 10) {
            ForEach(shelf) { b in
                Button { router.open(b) } label: { ShelfListItem(book: b) }
                    .buttonStyle(.plain)
                    .contextMenu { contextMenu(b) }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(_ b: Book) -> some View {
        Button { detailBook = b } label: { Label("书籍详情", systemImage: "info.circle") }
        Button {
            var x = b; x.pinned.toggle(); store.updateBook(x)
        } label: { Label(b.pinned ? "取消置顶" : "置顶", systemImage: b.pinned ? "pin.slash" : "pin") }
        Button { groupName = b.group; groupEditBook = b } label: { Label("设置分组", systemImage: "folder") }
        if !b.isLocal {
            Button { Downloader.shared.download(b, from: b.durChapterIndex, count: nil); toast = "已开始缓存《\(b.name)》" } label: { Label("缓存后续章节", systemImage: "arrow.down.circle") }
        }
        Button {
            var x = b; x.finished.toggle(); store.updateBook(x)
        } label: { Label(b.finished ? "标记为在读" : "标记为读完", systemImage: "checkmark.seal") }
        Button(role: .destructive) { deleteBook = b } label: { Label("移出书架", systemImage: "trash") }
    }

    private var menu: some View {
        Menu {
            Picker("排序", selection: $sortRaw) {
                ForEach(ShelfSort.allCases) { s in Text(s.rawValue).tag(s.rawValue) }
            }
            Button { withAnimation { grid.toggle() } } label: {
                Label(grid ? "列表视图" : "网格视图", systemImage: grid ? "list.bullet" : "square.grid.3x2")
            }
            Button { Task { await checkUpdates() } } label: { Label("检查更新", systemImage: "arrow.triangle.2.circlepath") }
            Button { showImporter = true } label: { Label("导入本地 TXT", systemImage: "doc.badge.plus") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
        }
    }

    private var emptyView: some View {
        VStack(spacing: 26) {
            Spacer()
            EmptyStateView(icon: "books.vertical", title: "书架还空着", message: store.sources.isEmpty ? "先导入书源，再搜索喜欢的小说；也可以直接导入本地 TXT。" : "去搜索或发现页找本好书吧。")
            VStack(spacing: 12) {
                if store.sources.isEmpty {
                    NavigationLink { SourceManagerView() } label: { Label("导入书源", systemImage: "square.and.arrow.down") }
                        .buttonStyle(BrandButtonStyle())
                } else {
                    Button { router.tab = 2 } label: { Label("搜索书籍", systemImage: "magnifyingglass") }
                        .buttonStyle(BrandButtonStyle())
                }
                Button { showImporter = true } label: { Label("导入本地 TXT", systemImage: "doc.text") }
                    .buttonStyle(BrandButtonStyle(filled: false))
            }
            .padding(.horizontal, 50)
            Spacer()
            Spacer()
        }
    }

    private func importLocal(_ res: Result<[URL], Error>) {
        guard case .success(let urls) = res else { return }
        var n = 0
        for u in urls {
            if let b = try? LocalImporter.importTxt(u) { store.addBook(b); n += 1 }
        }
        toast = n > 0 ? "已导入 \(n) 本书" : "导入失败"
    }

    private func checkUpdates() async {
        guard !checking else { return }
        checking = true
        checkProgress = 0
        let list = store.books.filter { !$0.isLocal }
        var updated = 0
        await withTaskGroup(of: (Book, [Chapter])?.self) { groupTask in
            var idx = 0
            while idx < min(4, list.count) {
                let b = list[idx]; let src = store.source(for: b.origin)
                groupTask.addTask { try? await BookLoader.loadToc(b, source: src, refresh: true) }
                idx += 1
            }
            while let r = await groupTask.next() {
                checkProgress += 1
                if let r = r, var cur = store.book(r.0.id) {
                    let nb = r.0, chapters = r.1
                    let old = cur.totalChapters
                    cur.latestChapter = nb.latestChapter
                    cur.totalChapters = chapters.count
                    if chapters.count > old && old > 0 { cur.newChapters += chapters.count - old; updated += 1 }
                    cur.lastCheckTime = Date()
                    if cur.coverUrl.isEmpty { cur.coverUrl = nb.coverUrl }
                    store.updateBook(cur)
                }
                if idx < list.count {
                    let b = list[idx]; let src = store.source(for: b.origin)
                    groupTask.addTask { try? await BookLoader.loadToc(b, source: src, refresh: true) }
                    idx += 1
                }
            }
        }
        checking = false
        toast = updated > 0 ? "\(updated) 本书有更新" : "已是最新"
    }
}

struct ShelfGridItem: View {
    let book: Book
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(url: book.coverUrl, title: book.name, author: book.author)
                .overlay(alignment: .topTrailing) {
                    if book.newChapters > 0 {
                        Text(book.newChapters > 99 ? "99+" : "\(book.newChapters)")
                            .font(.caption2.bold()).foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                            .offset(x: 5, y: -5)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if book.pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundColor(.white)
                            .padding(4).background(Color.brand, in: Circle()).offset(x: -4, y: -4)
                    }
                }
                .overlay(alignment: .bottom) {
                    if book.hasRead && book.totalChapters > 0 {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.35))
                                Rectangle().fill(Color.brand).frame(width: g.size.width * book.progress)
                            }
                        }
                        .frame(height: 3)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            Text(book.name).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(book.finished ? "已读完" : (book.hasRead ? "读到 \(Int(book.progress * 100))%" : (book.isLocal ? "本地 · 未读" : "未读")))
                .font(.caption2).foregroundColor(.secondary).lineLimit(1)
        }
    }
}

struct ShelfListItem: View {
    let book: Book
    var body: some View {
        HStack(spacing: 14) {
            CoverView(url: book.coverUrl, title: book.name, author: book.author, corner: 6).frame(width: 58)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(book.name).font(.headline).lineLimit(1)
                    if book.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundColor(.brand) }
                    Spacer()
                    if book.newChapters > 0 { TagChip(text: "更新 \(book.newChapters)", color: .red) }
                }
                Text(book.author.isEmpty ? book.originName : "\(book.author) · \(book.originName)").font(.caption).foregroundColor(.secondary).lineLimit(1)
                Text(book.hasRead ? "读到：\(book.durChapterTitle)" : "未开始阅读").font(.caption).foregroundColor(.secondary).lineLimit(1)
                if !book.latestChapter.isEmpty { Text("最新：\(book.latestChapter)").font(.caption).foregroundColor(.secondary).lineLimit(1) }
                ProgressView(value: book.progress).tint(.brand).scaleEffect(x: 1, y: 0.7)
            }
        }
        .padding(12)
        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct ContinueCard: View {
    let book: Book
    @EnvironmentObject var router: AppRouter
    @State private var image: UIImage?

    var body: some View {
        Button { router.open(book) } label: {
            HStack(spacing: 16) {
                CoverView(url: book.coverUrl, title: book.name, author: book.author, corner: 6).frame(width: 74)
                VStack(alignment: .leading, spacing: 6) {
                    Text("继续阅读").font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.85))
                    Text(book.name).font(.title3.bold()).foregroundColor(.white).lineLimit(1)
                    Text(book.durChapterTitle.isEmpty ? "第 \(book.durChapterIndex + 1) 章" : book.durChapterTitle)
                        .font(.subheadline).foregroundColor(.white.opacity(0.9)).lineLimit(1)
                    HStack {
                        ProgressView(value: book.progress).tint(.white)
                        Text("\(Int(book.progress * 100))%").font(.caption.monospacedDigit()).foregroundColor(.white)
                    }
                    Text("上次阅读 \(relativeTime(book.lastReadTime))").font(.caption2).foregroundColor(.white.opacity(0.75))
                }
                Spacer(minLength: 0)
                Image(systemName: "play.circle.fill").font(.system(size: 34)).foregroundColor(.white)
            }
            .padding(16)
            .background {
                ZStack {
                    LinearGradient.brand
                    if let img = image {
                        Image(uiImage: img).resizable().scaledToFill().blur(radius: 30).opacity(0.45)
                    }
                    LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: Color.brand.opacity(0.35), radius: 14, x: 0, y: 8)
        }
        .buttonStyle(.plain)
        .task(id: book.coverUrl) {
            if !book.coverUrl.isEmpty { image = await ImageCache.shared.load(book.coverUrl) }
        }
    }
}
