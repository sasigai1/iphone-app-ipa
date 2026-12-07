import SwiftUI
import Charts
import UniformTypeIdentifiers

struct MineView: View {
    @EnvironmentObject var store: Store
    @State private var cacheSize: Int64 = 0
    @State private var backupURL: URL?
    @State private var showRestore = false
    @State private var showTxt = false
    @State private var toast: String?
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                Section { statsCard.listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                Section { chartCard }
                Section("书源与内容") {
                    NavigationLink { SourceManagerView() } label: {
                        row("square.stack.3d.up.fill", .orange, "书源管理", "\(store.sources.count)")
                    }
                    NavigationLink { ReplaceRulesView() } label: {
                        row("wand.and.stars", .purple, "替换净化", "\(store.replaceRules.filter { $0.enabled }.count) 条启用")
                    }
                    NavigationLink { BookmarksView() } label: {
                        row("bookmark.fill", .red, "书签笔记", "\(store.bookmarks.count)")
                    }
                    Button { showTxt = true } label: { row("doc.text.fill", .blue, "导入本地 TXT", "") }
                }
                Section("阅读") {
                    NavigationLink { ReaderSettingsForm() } label: { row("textformat.size", .teal, "阅读设置", "") }
                    NavigationLink { DownloadsView() } label: { row("arrow.down.circle.fill", .green, "缓存管理", ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file)) }
                }
                Section("数据") {
                    Button {
                        backupURL = store.makeBackup()
                        toast = backupURL == nil ? "备份失败" : "备份已生成"
                    } label: { row("externaldrive.fill.badge.plus", .indigo, "生成备份", "") }
                    if let u = backupURL {
                        ShareLink(item: u) { row("square.and.arrow.up.fill", .indigo, "分享 / 保存备份文件", "") }
                    }
                    Button { showRestore = true } label: { row("arrow.counterclockwise.circle.fill", .indigo, "从备份恢复", "") }
                    Button(role: .destructive) { confirmClear = true } label: { row("trash.fill", .gray, "清除章节缓存", "") }
                }
                Section {
                    VStack(spacing: 6) {
                        Text("拾卷 · 1.0.1").font(.footnote.bold())
                        Text("内容来自你自行导入的书源，请支持正版。").font(.caption2).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的")
            .onAppear { refreshSize() }
            .onChange(of: showRestore) { v in
                guard v else { return }
                showRestore = false
                DocPicker.present(types: [.json, .data], multiple: false) { urls in
                    guard let u = urls.first else { return }
                    if let d = try? Data(contentsOf: u), store.restore(d) { toast = "恢复成功" } else { toast = "不是有效的拾卷备份" }
                }
            }
            .onChange(of: showTxt) { v in
                guard v else { return }
                showTxt = false
                DocPicker.present(types: [.plainText, .text, .data]) { urls in
                    var n = 0
                    for u in urls { if let b = try? LocalImporter.importTxt(u) { store.addBook(b); n += 1 } }
                    toast = n > 0 ? "已导入 \(n) 本" : "导入失败"
                }
            }
            .confirmationDialog("清除所有已缓存的章节？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除（保留本地书）", role: .destructive) {
                    for b in store.books where !b.isLocal { BookCache.clearContent(b.id) }
                    refreshSize()
                    toast = "已清除"
                }
            }
            .toast($toast)
        }
    }

    private func refreshSize() {
        Task.detached {
            let s = BookCache.totalSize()
            await MainActor.run { cacheSize = s }
        }
    }

    private func row(_ icon: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(detail).font(.subheadline).foregroundColor(.secondary)
        }
    }

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("今日阅读").font(.subheadline).foregroundColor(.white.opacity(0.85))
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(store.todaySeconds / 60)").font(.system(size: 44, weight: .bold, design: .rounded)).foregroundColor(.white)
                        Text("分钟").font(.subheadline).foregroundColor(.white.opacity(0.85))
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Image(systemName: "flame.fill").font(.title2).foregroundColor(.yellow)
                    Text("连续 \(store.streakDays) 天").font(.caption.bold()).foregroundColor(.white)
                }
            }
            HStack {
                mini("\(formatDuration(store.totalSeconds))", "累计阅读")
                Divider().frame(height: 30).overlay(Color.white.opacity(0.4))
                mini("\(store.books.count)", "藏书")
                Divider().frame(height: 30).overlay(Color.white.opacity(0.4))
                mini("\(store.books.filter { $0.finished }.count)", "读完")
            }
        }
        .padding(20)
        .background(LinearGradient.brand, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: Color.brand.opacity(0.3), radius: 12, y: 6)
    }

    private func mini(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.headline).foregroundColor(.white)
            Text(l).font(.caption2).foregroundColor(.white.opacity(0.8))
        }
        .frame(maxWidth: .infinity)
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("近 7 天阅读（分钟）").font(.subheadline.bold())
            let data = store.last7Days()
            Chart {
                ForEach(Array(data.enumerated()), id: \.offset) { _, d in
                    BarMark(x: .value("日", d.0), y: .value("分钟", d.1))
                        .foregroundStyle(LinearGradient.brand)
                        .cornerRadius(5)
                }
            }
            .frame(height: 140)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Replace rules

struct ReplaceRulesView: View {
    @EnvironmentObject var store: Store
    @State private var editing: ReplaceRule?

    var body: some View {
        List {
            Section {
                ForEach(store.replaceRules) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.name.isEmpty ? r.pattern : r.name).font(.subheadline.weight(.medium))
                            Text("\(r.isRegex ? "正则" : "文本")：\(r.pattern) → \(r.replacement.isEmpty ? "（删除）" : r.replacement)")
                                .font(.caption).foregroundColor(.secondary).lineLimit(2)
                            if !r.scope.isEmpty { Text("范围：\(r.scope)").font(.caption2).foregroundColor(.brand) }
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { r.enabled }, set: { v in
                            if let i = store.replaceRules.firstIndex(where: { $0.id == r.id }) { store.replaceRules[i].enabled = v }
                        })).labelsHidden()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { editing = r }
                }
                .onDelete { store.replaceRules.remove(atOffsets: $0) }
            } footer: {
                Text("替换规则会在显示正文前生效，可用于去广告、修正错字或屏蔽词。范围留空表示全部书籍。")
            }
        }
        .navigationTitle("替换净化")
        .toolbar {
            Button { editing = ReplaceRule() } label: { Image(systemName: "plus") }
        }
        .sheet(item: $editing) { r in
            NavigationStack { ReplaceRuleEditor(rule: r) }
        }
    }
}

struct ReplaceRuleEditor: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State var rule: ReplaceRule
    @State private var test = ""

    var body: some View {
        Form {
            Section("规则") {
                TextField("名称", text: $rule.name)
                TextField("要替换的内容", text: $rule.pattern).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("替换为（留空即删除）", text: $rule.replacement).textInputAutocapitalization(.never)
                Toggle("使用正则表达式", isOn: $rule.isRegex)
                TextField("作用范围：书名或书源名，逗号分隔", text: $rule.scope)
            }
            Section("测试") {
                TextField("输入一段文字试试", text: $test, axis: .vertical)
                if !test.isEmpty {
                    Text(preview).foregroundColor(.brand)
                }
            }
        }
        .navigationTitle("编辑规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    if let i = store.replaceRules.firstIndex(where: { $0.id == rule.id }) { store.replaceRules[i] = rule } else { store.replaceRules.append(rule) }
                    dismiss()
                }
                .disabled(rule.pattern.isEmpty)
            }
        }
    }

    private var preview: String {
        rule.isRegex ? test.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: .regularExpression) : test.replacingOccurrences(of: rule.pattern, with: rule.replacement)
    }
}

// MARK: - Bookmarks

struct BookmarksView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var router: AppRouter

    var body: some View {
        List {
            if store.bookmarks.isEmpty {
                Text("阅读时点击菜单里的书签按钮即可添加").foregroundColor(.secondary)
            }
            ForEach(store.bookmarks.sorted { $0.date > $1.date }) { m in
                Button {
                    if var b = store.book(m.bookId) {
                        b.durChapterIndex = m.chapterIndex
                        b.durChapterPos = m.chapterPos
                        store.updateBook(b)
                        router.open(b)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(m.bookName).font(.subheadline.bold())
                            Spacer()
                            Text(relativeTime(m.date)).font(.caption2).foregroundColor(.secondary)
                        }
                        Text(m.chapterTitle).font(.caption).foregroundColor(.brand)
                        Text(m.text).font(.callout).foregroundColor(.primary).lineLimit(3)
                        if !m.note.isEmpty { Text("📝 \(m.note)").font(.caption).foregroundColor(.secondary) }
                    }
                }
            }
            .onDelete { idx in
                let sorted = store.bookmarks.sorted { $0.date > $1.date }
                let ids = idx.map { sorted[$0].id }
                store.bookmarks.removeAll { ids.contains($0.id) }
            }
        }
        .navigationTitle("书签笔记")
    }
}

// MARK: - Downloads

struct DownloadsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var downloader = Downloader.shared

    var body: some View {
        List {
            ForEach(store.books) { b in
                HStack(spacing: 12) {
                    CoverView(url: b.coverUrl, title: b.name, corner: 4).frame(width: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(b.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        if let t = downloader.tasks[b.id] {
                            ProgressView(value: Double(t.done), total: Double(max(t.total, 1))).tint(.brand)
                            Text("缓存中 \(t.done)/\(t.total)").font(.caption2).foregroundColor(.secondary)
                        } else {
                            Text("已缓存 \(BookCache.cachedCount(b.id))/\(b.totalChapters) 章").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    if !b.isLocal {
                        if downloader.isRunning(b.id) {
                            Button { downloader.cancel(b.id) } label: { Image(systemName: "stop.circle.fill").font(.title2) }.buttonStyle(.borderless)
                        } else {
                            Button { downloader.download(b, from: 0, count: nil) } label: { Image(systemName: "arrow.down.circle.fill").font(.title2) }.buttonStyle(.borderless)
                        }
                    }
                }
                .swipeActions {
                    if !b.isLocal {
                        Button(role: .destructive) { BookCache.clearContent(b.id) } label: { Label("清除缓存", systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle("缓存管理")
    }
}
