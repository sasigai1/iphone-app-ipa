import SwiftUI
import UniformTypeIdentifiers

struct SourceManagerView: View {
    @EnvironmentObject var store: Store
    @State private var query = ""
    @State private var group = ""
    @State private var showURLImport = false
    @State private var importURL = ""
    @State private var importing = false
    @State private var showFileImport = false
    @State private var toast: String?
    @State private var checking = false
    @State private var checkDone = 0
    @State private var checkTask: Task<Void, Never>?
    @State private var editing: BookSource?
    @State private var creating = false
    @State private var exportURL: URL?
    @State private var debugSource: BookSource?

    private var filtered: [BookSource] {
        store.sources.filter { s in
            (group.isEmpty || s.groupList.contains(group)) &&
            (query.isEmpty || s.bookSourceName.localizedCaseInsensitiveContains(query) || s.bookSourceUrl.localizedCaseInsensitiveContains(query) || (s.bookSourceGroup ?? "").localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    stat("\(store.sources.count)", "书源")
                    stat("\(store.sources.filter { $0.enabled }.count)", "已启用")
                    stat("\(store.sources.filter { $0.hasExplore }.count)", "含发现")
                    stat("\(store.sources.filter { $0.checkStatus == 2 }.count)", "失效")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                if checking {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("正在校验 \(checkDone)/\(filtered.count)").font(.subheadline)
                            Spacer()
                            Button("停止") { checkTask?.cancel(); checking = false }.font(.caption.bold()).buttonStyle(.borderless)
                        }
                        ProgressView(value: Double(checkDone), total: Double(max(filtered.count, 1))).tint(.brand)
                    }
                }
            }
            if !store.sourceGroups.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            groupChip("全部", "")
                            ForEach(store.sourceGroups, id: \.self) { groupChip($0, $0) }
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
            }
            Section {
                if store.sources.isEmpty {
                    VStack(spacing: 10) {
                        Text("还没有书源").font(.headline)
                        Text("点右上角「+」，可以从网络链接、剪贴板或文件导入阅读（Legado）3.0 格式的书源 JSON。").font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button { showURLImport = true } label: { Text("从网络链接导入") }.buttonStyle(BrandButtonStyle()).padding(.horizontal, 40)
                    }
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
                ForEach(filtered) { s in
                    SourceRow(source: s)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { store.sources.removeAll { $0.id == s.id } } label: { Label("删除", systemImage: "trash") }
                            Button { editing = s } label: { Label("编辑", systemImage: "pencil") }.tint(.blue)
                        }
                        .swipeActions(edge: .leading) {
                            Button { debugSource = s } label: { Label("调试", systemImage: "ladybug") }.tint(.orange)
                        }
                        .contextMenu {
                            Button { editing = s } label: { Label("编辑", systemImage: "pencil") }
                            Button { debugSource = s } label: { Label("调试", systemImage: "ladybug") }
                            Button { moveToTop(s) } label: { Label("置顶", systemImage: "arrow.up.to.line") }
                            Button(role: .destructive) { store.sources.removeAll { $0.id == s.id } } label: { Label("删除", systemImage: "trash") }
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索书源")
        .navigationTitle("书源管理")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { showURLImport = true } label: { Label("网络导入", systemImage: "link") }
                    Button { importClipboard() } label: { Label("剪贴板导入", systemImage: "doc.on.clipboard") }
                    Button { showFileImport = true } label: { Label("文件导入", systemImage: "folder") }
                    Button { creating = true } label: { Label("新建书源", systemImage: "plus.square") }
                } label: { Image(systemName: "plus.circle.fill").font(.title3) }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { checkAll() } label: { Label("校验\(group.isEmpty && query.isEmpty ? "全部" : "筛选的")书源", systemImage: "checkmark.shield") }
                    Button { setAll(true) } label: { Label("全部启用", systemImage: "checkmark.circle") }
                    Button { setAll(false) } label: { Label("全部禁用", systemImage: "xmark.circle") }
                    Button { disableFailed() } label: { Label("禁用失效书源", systemImage: "nosign") }
                    Button(role: .destructive) { store.sources.removeAll { $0.checkStatus == 2 }; toast = "已删除失效书源" } label: { Label("删除失效书源", systemImage: "trash") }
                    Divider()
                    if let u = exportURL {
                        ShareLink(item: u) { Label("分享导出的文件", systemImage: "square.and.arrow.up") }
                    }
                    Button { exportURL = store.exportSourcesJSON(filtered); toast = exportURL == nil ? "导出失败" : "已生成，点「分享导出的文件」" } label: { Label("导出书源", systemImage: "square.and.arrow.up.on.square") }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            }
        }
        .alert("网络导入", isPresented: $showURLImport) {
            TextField("书源链接 https://…", text: $importURL)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            Button("导入") { importFromURL() }
            Button("取消", role: .cancel) {}
        } message: { Text("支持阅读 3.0 书源 JSON 链接，也支持 yuedu:// 导入链接") }
        .fileImporter(isPresented: $showFileImport, allowedContentTypes: [.json, .plainText, .text], allowsMultipleSelection: true) { res in
            guard case .success(let urls) = res else { return }
            var n = 0
            for u in urls {
                let ok = u.startAccessingSecurityScopedResource()
                if let d = try? Data(contentsOf: u), let t = String(data: d, encoding: .utf8) { n += store.importSources(text: t) }
                if ok { u.stopAccessingSecurityScopedResource() }
            }
            toast = n > 0 ? "导入 \(n) 个书源" : "未识别到书源"
        }
        .sheet(item: $editing) { s in
            NavigationStack { SourceEditView(source: s) }
        }
        .navigationDestination(isPresented: Binding(get: { debugSource != nil }, set: { if !$0 { debugSource = nil } })) {
            if let d = debugSource { SourceDebugView(source: d) }
        }
        .sheet(isPresented: $creating) {
            NavigationStack { SourceEditView(source: nil) }
        }
        .overlay {
            if importing {
                ProgressView("正在导入…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .toast($toast)
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title3.bold().monospacedDigit())
            Text(l).font(.caption2).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.cardBG, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func groupChip(_ t: String, _ v: String) -> some View {
        Button { group = v } label: {
            Text(t).font(.caption.weight(group == v ? .bold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(group == v ? AnyShapeStyle(LinearGradient.brand) : AnyShapeStyle(Color.cardBG), in: Capsule())
                .foregroundColor(group == v ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func moveToTop(_ s: BookSource) {
        guard let i = store.sources.firstIndex(where: { $0.id == s.id }) else { return }
        let x = store.sources.remove(at: i)
        store.sources.insert(x, at: 0)
    }

    private func importClipboard() {
        let t = UIPasteboard.general.string ?? ""
        if t.trimmed.hasPrefix("http") || t.trimmed.hasPrefix("yuedu://") || t.trimmed.hasPrefix("legado://") {
            importURL = t.trimmed
            importFromURL()
            return
        }
        let n = store.importSources(text: t)
        toast = n > 0 ? "导入 \(n) 个书源" : "剪贴板里没有书源 JSON"
    }

    private func importFromURL() {
        let u = importURL.trimmed
        guard !u.isEmpty else { return }
        importing = true
        Task {
            do {
                let n = try await store.importSources(fromURL: u)
                toast = "导入 \(n) 个书源"
                importURL = ""
            } catch {
                toast = "导入失败：\(error.localizedDescription)"
            }
            importing = false
        }
    }

    private func setAll(_ on: Bool) {
        let ids = Set(filtered.map { $0.id })
        var list = store.sources
        for i in list.indices where ids.contains(list[i].id) { list[i].enabled = on }
        store.sources = list
    }

    private func disableFailed() {
        var list = store.sources
        for i in list.indices where list[i].checkStatus == 2 { list[i].enabled = false }
        store.sources = list
        toast = "已禁用失效书源"
    }

    private func checkAll() {
        let targets = filtered.filter { $0.hasSearch }
        guard !targets.isEmpty else { return }
        checking = true
        checkDone = 0
        let keyword = UserDefaults.standard.string(forKey: "check.keyword") ?? "我的"
        checkTask = Task {
            await withTaskGroup(of: (String, Bool, Int).self) { group in
                var idx = 0
                while idx < min(12, targets.count) {
                    let s = targets[idx]
                    group.addTask { await SourceManagerView.check(s, keyword) }
                    idx += 1
                }
                while let r = await group.next() {
                    let (id, ok, ms) = r
                    if Task.isCancelled { group.cancelAll(); break }
                    checkDone += 1
                    if let i = store.sources.firstIndex(where: { $0.id == id }) {
                        store.sources[i].checkStatus = ok ? 1 : 2
                        store.sources[i].checkMillis = ms
                    }
                    if idx < targets.count {
                        let s = targets[idx]
                        group.addTask { await SourceManagerView.check(s, keyword) }
                        idx += 1
                    }
                }
            }
            checking = false
            let bad = store.sources.filter { $0.checkStatus == 2 }.count
            toast = "校验完成，\(bad) 个失效"
        }
    }

    nonisolated static func check(_ s: BookSource, _ keyword: String) async -> (String, Bool, Int) {
        let start = Date()
        let list = (try? await SourceEngine(source: s).search(keyword)) ?? []
        return (s.id, !list.isEmpty, Int(Date().timeIntervalSince(start) * 1000))
    }
}

struct SourceRow: View {
    @EnvironmentObject var store: Store
    let source: BookSource
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.bookSourceName).font(.subheadline.weight(.medium)).lineLimit(1)
                    if source.checkStatus == 1 {
                        Text("\(source.checkMillis ?? 0)ms").font(.caption2.monospacedDigit()).foregroundColor(.green)
                    } else if source.checkStatus == 2 {
                        Text("失效").font(.caption2.bold()).foregroundColor(.red)
                    }
                }
                Text([source.bookSourceGroup ?? "", source.bookSourceUrl].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2).foregroundColor(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    if source.hasSearch { TagChip(text: "搜索", color: .blue) }
                    if source.hasExplore { TagChip(text: "发现", color: .purple) }
                    if !source.isTextSource { TagChip(text: "非文字", color: .gray) }
                }
            }
            Spacer()
            Toggle("", isOn: Binding(get: { source.enabled }, set: { v in
                if let i = store.sources.firstIndex(where: { $0.id == source.id }) { store.sources[i].enabled = v }
            }))
            .labelsHidden()
        }
    }
}

struct SourceEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    let source: BookSource?
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if let e = error {
                Text(e).font(.footnote).foregroundColor(.red).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            TextEditor(text: $text)
                .font(.system(.footnote, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 8)
        }
        .navigationTitle(source == nil ? "新建书源" : "编辑书源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.bold() }
        }
        .onAppear {
            if text.isEmpty {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
                if let s = source, let d = try? enc.encode(s), let t = String(data: d, encoding: .utf8) {
                    text = t
                } else {
                    text = SourceEditView.template
                }
            }
        }
    }

    private func save() {
        guard let d = text.data(using: .utf8) else { return }
        do {
            let s = try JSONDecoder().decode(BookSource.self, from: d)
            store.updateSource(s, oldUrl: source?.bookSourceUrl)
            dismiss()
        } catch {
            self.error = "JSON 格式有误：\(error.localizedDescription)"
        }
    }

    static let template = """
    {
      "bookSourceName": "示例书源",
      "bookSourceUrl": "https://example.com",
      "bookSourceGroup": "自定义",
      "enabled": true,
      "searchUrl": "/search?q={{key}}&page={{page}}",
      "exploreUrl": "玄幻::/sort/1_{{page}}.html\\n都市::/sort/2_{{page}}.html",
      "ruleSearch": {
        "bookList": "class.result-item",
        "name": "tag.h3@text",
        "author": "class.author@text",
        "coverUrl": "tag.img@src",
        "intro": "class.intro@text",
        "bookUrl": "tag.a.0@href"
      },
      "ruleBookInfo": {
        "name": "tag.h1@text",
        "author": "class.author@text",
        "intro": "id.intro@html",
        "coverUrl": "id.fmimg@tag.img@src",
        "tocUrl": ""
      },
      "ruleToc": {
        "chapterList": "id.list@tag.dd@tag.a",
        "chapterName": "text",
        "chapterUrl": "href"
      },
      "ruleContent": {
        "content": "id.content@html",
        "nextContentUrl": "text.下一页@href"
      }
    }
    """
}

struct SourceDebugView: View {
    let source: BookSource
    @State private var keyword = "我的"
    @State private var logs: [String] = []
    @State private var running = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("搜索关键字", text: $keyword).textFieldStyle(.roundedBorder)
                Button(running ? "运行中" : "开始调试") { run() }.buttonStyle(.borderedProminent).disabled(running)
            }
            .padding()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { i, l in
                            Text(l).font(.system(.caption, design: .monospaced))
                                .foregroundColor(l.hasPrefix("✗") ? .red : (l.hasPrefix("✓") ? .green : .primary))
                                .textSelection(.enabled)
                                .id(i)
                        }
                    }
                    .padding(.horizontal)
                }
                .onChange(of: logs.count) { n in proxy.scrollTo(n - 1, anchor: .bottom) }
            }
        }
        .navigationTitle("调试：\(source.bookSourceName)")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func run() {
        logs = []
        running = true
        let s = source
        let k = keyword
        Task {
            let sink: (String) -> Void = { msg in Task { @MainActor in logs.append(msg) } }
            let engine = SourceEngine(source: s, log: sink)
            do {
                sink("━━ 搜索「\(k)」")
                let list = try await engine.search(k)
                guard let first = list.first else { sink("✗ 搜索没有结果"); running = false; return }
                for b in list.prefix(5) { sink("  · \(b.name) / \(b.author) → \(b.bookUrl)") }
                sink("━━ 书籍详情：\(first.name)")
                let (info, html) = try await engine.bookInfo(first.toBook())
                sink("  作者：\(info.author)  分类：\(info.kind)")
                sink("  封面：\(info.coverUrl)")
                sink("  简介：\(String(info.intro.prefix(80)))")
                sink("━━ 目录")
                let toc = try await engine.toc(info, html: html)
                for c in toc.prefix(5) { sink("  · \(c.title) → \(c.url)") }
                guard let c0 = toc.first else { sink("✗ 目录为空"); running = false; return }
                sink("━━ 正文：\(c0.title)")
                let content = try await engine.content(c0, nextChapterUrl: toc.count > 1 ? toc[1].url : nil)
                sink(String(content.prefix(300)))
                sink("✓ 调试完成，书源可用")
            } catch {
                sink("✗ 出错：\(error.localizedDescription)")
            }
            running = false
        }
    }
}
