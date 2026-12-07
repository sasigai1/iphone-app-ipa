import SwiftUI
import AVFoundation

enum ReaderSheet: String, Identifiable {
    case toc, style, tts, source, more
    var id: String { rawValue }
}

struct ReaderView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ReaderModel
    @State private var sheet: ReaderSheet?
    @State private var sliderValue: Double = 0
    @State private var dragging = false
    @State private var toast: String?
    @State private var askAdd = false
    @AppStorage("reader.lastDayTheme") private var lastDayTheme = 1

    init(book: Book, startChapter: Int?) {
        _model = StateObject(wrappedValue: ReaderModel(book: book, startChapter: startChapter))
    }

    private var theme: ReaderTheme { model.theme }

    var body: some View {
        ZStack {
            Color(uiColor: theme.bg).ignoresSafeArea()
            if model.config.pageMode == .scroll {
                ScrollReaderView(model: model)
            } else {
                PagerView(model: model, mode: model.config.pageMode)
                    .id(model.config.pageMode)
                    .ignoresSafeArea()
            }
            if let t = model.loadingText {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(t).font(.footnote)
                }
                .padding(22)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
            if let e = model.errorText {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                    Text(e).font(.subheadline).multilineTextAlignment(.center)
                    HStack {
                        Button("重试") { Task { await model.loadToc(refresh: true) } }.buttonStyle(.borderedProminent)
                        Button("换源") { sheet = .source }.buttonStyle(.bordered)
                        Button("返回") { close() }.buttonStyle(.bordered)
                    }
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                .padding(30)
            }
            if model.showMenu { menuOverlay.transition(.opacity) }
            if model.speaking && !model.showMenu { ttsBadge }
        }
        .foregroundColor(Color(uiColor: theme.text))
        .animation(.easeInOut(duration: 0.2), value: model.showMenu)
        .statusBarHidden(!model.showMenu)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .toc: TocSheet(model: model)
                case .style: StyleSheet(model: model)
                case .tts: TTSSheet(model: model)
                case .source: ChangeSourceSheet(model: model)
                case .more: StyleSheet(model: model)
                }
            }
            .environmentObject(store)
        }
        .alert("加入书架？", isPresented: $askAdd) {
            Button("加入") { var b = model.book; b.lastReadTime = Date(); store.addBook(b); model.saveProgress(); dismiss() }
            Button("不了", role: .cancel) { dismiss() }
        } message: { Text("方便下次继续阅读《\(model.book.name)》") }
        .toast($toast)
    }

    private func close() {
        model.saveProgress()
        if !store.isOnShelf(model.book) && !model.chapters.isEmpty { askAdd = true } else { dismiss() }
    }

    private var ttsBadge: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Button { sheet = .tts } label: {
                    Image(systemName: model.speakPaused ? "pause.circle.fill" : "waveform.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.white, Color.brand)
                        .shadow(radius: 6)
                }
                .padding(.trailing, 20).padding(.bottom, 50)
            }
        }
    }

    // MARK: menu

    private var menuOverlay: some View {
        VStack(spacing: 0) {
            topBar
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture { model.showMenu = false }
            bottomBar
        }
        .ignoresSafeArea(edges: .bottom)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button { close() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)) }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.book.name).font(.headline).lineLimit(1)
                Text("\(model.chapterTitle) · \(model.book.originName)").font(.caption).opacity(0.7).lineLimit(1)
            }
            Spacer()
            Button {
                if model.addBookmark() { toast = "已添加书签" }
            } label: { Image(systemName: "bookmark") }
            Button { sheet = .source } label: { Image(systemName: "arrow.triangle.swap") }
                .disabled(model.book.isLocal)
            Menu {
                Button { model.reloadChapter() } label: { Label("刷新本章", systemImage: "arrow.clockwise") }
                Button { Task { await model.loadToc(refresh: true) } } label: { Label("刷新目录", systemImage: "list.bullet") }
                if !model.book.isLocal {
                    Button {
                        Downloader.shared.download(model.book, from: model.current.chapter, count: 50)
                        toast = "开始缓存后面 50 章"
                    } label: { Label("缓存后 50 章", systemImage: "arrow.down.circle") }
                    Button {
                        Downloader.shared.download(model.book, from: model.current.chapter, count: nil)
                        toast = "开始缓存剩余章节"
                    } label: { Label("缓存剩余全部", systemImage: "arrow.down.to.line.circle") }
                }
                if let u = URL(string: model.current.chapter < model.chapters.count ? model.chapters[model.current.chapter].url : ""), u.scheme?.hasPrefix("http") == true {
                    Link(destination: u) { Label("浏览器打开本章", systemImage: "safari") }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var bottomBar: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button("上一章") { model.jump(toChapter: model.current.chapter - 1) }
                    .disabled(model.current.chapter <= 0)
                Slider(value: Binding(get: { dragging ? sliderValue : Double(model.current.chapter) }, set: { sliderValue = $0 }),
                       in: 0...Double(max(model.chapters.count - 1, 1)), step: 1, onEditingChanged: { editing in
                    dragging = editing
                    if !editing { model.jump(toChapter: Int(sliderValue)) }
                })
                .tint(.brand)
                Button("下一章") { model.jump(toChapter: model.current.chapter + 1) }
                    .disabled(model.current.chapter >= model.chapters.count - 1)
            }
            .font(.subheadline)
            if dragging, Int(sliderValue) < model.chapters.count {
                Text(model.chapters[Int(sliderValue)].title).font(.caption).lineLimit(1)
            } else {
                Text(String(format: "全书进度 %.1f%%", model.bookProgress * 100)).font(.caption.monospacedDigit()).opacity(0.7)
            }
            HStack {
                barButton("list.bullet", "目录") { sheet = .toc }
                barButton("headphones", "听书") {
                    if !model.speaking { model.startSpeaking() }
                    sheet = .tts
                }
                barButton("textformat.size", "界面") { sheet = .style }
                barButton(model.autoPaging ? "pause.circle" : "play.circle", model.autoPaging ? "停止" : "自动") {
                    model.toggleAutoPage()
                    model.showMenu = false
                    toast = model.autoPaging ? "自动翻页已开启" : "自动翻页已关闭"
                }
                .disabled(model.config.pageMode == .scroll)
                barButton(theme.isDark ? "sun.max" : "moon", theme.isDark ? "日间" : "夜间") {
                    if theme.isDark { model.config.theme = lastDayTheme } else { lastDayTheme = model.config.theme; model.config.theme = 6 }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 34)
        .background(.ultraThinMaterial)
    }

    private func barButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Scroll mode

struct ScrollReaderView: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        let theme = model.theme
        let ch = model.current.chapter
        let fs = CGFloat(model.config.fontSize)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: fs * CGFloat(model.config.paragraphSpacing)) {
                    Color.clear.frame(height: 1).id("top")
                    Text(model.chapterTitle)
                        .font(Font(ReaderFont.uiFont(model.config.font, size: fs * 1.32, bold: true)))
                        .padding(.bottom, fs)
                    if let text = model.texts[ch] {
                        ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, p in
                            Text("\u{3000}\u{3000}" + p)
                                .font(Font(ReaderFont.uiFont(model.config.font, size: fs, bold: model.config.boldText)))
                                .lineSpacing(fs * CGFloat(model.config.lineSpacing))
                                .kerning(CGFloat(model.config.letterSpacing))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 14) {
                            Button("上一章") { model.jump(toChapter: ch - 1) }.disabled(ch <= 0)
                            Button("下一章") { model.jump(toChapter: ch + 1) }.disabled(ch >= model.chapters.count - 1)
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 80)
                            .onAppear { model.ensureLoadedAsync(ch) }
                    }
                }
                .foregroundColor(Color(uiColor: theme.text))
                .padding(.horizontal, CGFloat(model.config.marginH))
                .padding(.vertical, 40)
                .id("\(ch)-\(model.layoutVersion)")
            }
            .contentShape(Rectangle())
            .onTapGesture { model.showMenu.toggle() }
            .onChange(of: model.current.chapter) { _ in proxy.scrollTo("top", anchor: .top) }
        }
    }
}

// MARK: - TOC sheet

struct TocSheet: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var tab = 0
    @State private var query = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("目录 \(model.chapters.count)").tag(0)
                    Text("书签 \(store.bookmarks.filter { $0.bookId == model.book.id }.count)").tag(1)
                }
                .pickerStyle(.segmented)
                .padding()
                if tab == 0 { tocList } else { marks }
            }
            .navigationTitle(model.book.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.large, .medium])
    }

    private var tocList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(model.chapters.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { c in
                    Button {
                        model.jump(toChapter: c.index)
                        model.showMenu = false
                        dismiss()
                    } label: {
                        HStack {
                            Text(c.title)
                                .font(c.isVolume ? .headline : .subheadline)
                                .foregroundColor(c.index == model.current.chapter ? .brand : .primary)
                            Spacer()
                            if c.index == model.current.chapter { Image(systemName: "book.fill").font(.caption).foregroundColor(.brand) }
                            else if BookCache.hasContent(model.book.id, c.index) { Circle().fill(Color.green.opacity(0.6)).frame(width: 6, height: 6) }
                        }
                    }
                    .id(c.index)
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索章节")
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { proxy.scrollTo(model.current.chapter, anchor: .center) } }
        }
    }

    private var marks: some View {
        let list = store.bookmarks.filter { $0.bookId == model.book.id }.sorted { $0.date > $1.date }
        return List {
            if list.isEmpty { Text("还没有书签").foregroundColor(.secondary) }
            ForEach(list) { m in
                Button {
                    model.jump(toChapter: m.chapterIndex, offset: m.chapterPos)
                    model.showMenu = false
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.chapterTitle).font(.caption.bold()).foregroundColor(.brand)
                        Text(m.text).font(.subheadline).foregroundColor(.primary).lineLimit(3)
                        Text(relativeTime(m.date)).font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            .onDelete { idx in
                let ids = idx.map { list[$0].id }
                store.bookmarks.removeAll { ids.contains($0.id) }
            }
        }
        .listStyle(.plain)
    }
}

// MARK: - Style sheet

struct StyleSheet: View {
    @ObservedObject var model: ReaderModel
    @State private var brightness: Double = Double(UIScreen.main.brightness)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "sun.min")
                    Slider(value: $brightness, in: 0.05...1)
                        .onChange(of: brightness) { v in model.setBrightness(CGFloat(v)) }
                    Image(systemName: "sun.max.fill")
                }
                HStack {
                    Text("字号").frame(width: 44, alignment: .leading)
                    Button { model.config.fontSize = max(12, model.config.fontSize - 1) } label: { Image(systemName: "textformat.size.smaller").frame(width: 44, height: 34) }
                        .buttonStyle(.bordered)
                    Text("\(Int(model.config.fontSize))").font(.headline.monospacedDigit()).frame(maxWidth: .infinity)
                    Button { model.config.fontSize = min(36, model.config.fontSize + 1) } label: { Image(systemName: "textformat.size.larger").frame(width: 44, height: 34) }
                        .buttonStyle(.bordered)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("背景").font(.subheadline.bold())
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(Array(ReaderTheme.all.enumerated()), id: \.offset) { i, t in
                                Button { model.config.theme = i } label: {
                                    VStack(spacing: 4) {
                                        Circle().fill(Color(uiColor: t.bg))
                                            .frame(width: 44, height: 44)
                                            .overlay(Text("文").font(.system(size: 16, weight: .medium)).foregroundColor(Color(uiColor: t.text)))
                                            .overlay(Circle().stroke(model.config.theme == i ? Color.brand : Color.gray.opacity(0.3), lineWidth: model.config.theme == i ? 3 : 1))
                                        Text(t.name).font(.caption2)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("翻页").font(.subheadline.bold())
                    Picker("翻页", selection: $model.config.pageMode) {
                        ForEach(PageMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("字体").font(.subheadline.bold())
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ReaderFont.all) { f in
                                Button { model.config.font = f.id } label: {
                                    Text(f.name)
                                        .font(Font(ReaderFont.uiFont(f.id, size: 15)))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(model.config.font == f.id ? AnyShapeStyle(LinearGradient.brand) : AnyShapeStyle(Color.gray.opacity(0.15)), in: Capsule())
                                        .foregroundColor(model.config.font == f.id ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                sliderRow("行距", value: $model.config.lineSpacing, range: 0.1...1.6, fmt: "%.2f")
                sliderRow("段距", value: $model.config.paragraphSpacing, range: 0...2.0, fmt: "%.2f")
                sliderRow("字距", value: $model.config.letterSpacing, range: 0...4, fmt: "%.1f")
                sliderRow("边距", value: $model.config.marginH, range: 8...48, fmt: "%.0f")
                VStack(alignment: .leading, spacing: 8) {
                    Text("简繁").font(.subheadline.bold())
                    Picker("简繁", selection: $model.config.convert) {
                        Text("不转换").tag(0)
                        Text("简→繁").tag(1)
                        Text("繁→简").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle("粗体正文", isOn: $model.config.boldText)
                Toggle("两端对齐", isOn: $model.config.justify)
                Toggle("显示页脚（页码、进度、时间）", isOn: $model.config.showFooter)
                Toggle("点击左侧也翻下一页", isOn: $model.config.tapLeftNext)
                Toggle("屏幕常亮", isOn: $model.config.keepScreenOn)
                VStack(alignment: .leading) {
                    Text("自动翻页间隔 \(Int(model.config.autoPageSeconds)) 秒").font(.subheadline)
                    Slider(value: $model.config.autoPageSeconds, in: 3...60, step: 1)
                }
            }
            .padding(20)
        }
        .tint(.brand)
        .presentationDetents([.medium, .large])
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, fmt: String) -> some View {
        HStack {
            Text(title).frame(width: 44, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: fmt, value.wrappedValue)).font(.caption.monospacedDigit()).frame(width: 40)
        }
    }
}

// MARK: - TTS sheet

struct TTSSheet: View {
    @ObservedObject var model: ReaderModel
    private var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
    }

    var body: some View {
        VStack(spacing: 22) {
            Text("听书").font(.headline).padding(.top, 20)
            Text(model.chapterTitle).font(.subheadline).foregroundColor(.secondary).lineLimit(1)
            HStack(spacing: 36) {
                Button { model.jump(toChapter: model.current.chapter - 1); if model.speaking { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.restartSpeaking() } } } label: { Image(systemName: "backward.end.fill").font(.title2) }
                Button {
                    if !model.speaking { model.startSpeaking() } else { model.pauseSpeaking() }
                } label: {
                    Image(systemName: (!model.speaking || model.speakPaused) ? "play.circle.fill" : "pause.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(LinearGradient.brand)
                }
                Button { model.jump(toChapter: model.current.chapter + 1); if model.speaking { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { model.restartSpeaking() } } } label: { Image(systemName: "forward.end.fill").font(.title2) }
            }
            VStack(alignment: .leading) {
                Text("语速").font(.subheadline)
                HStack {
                    Image(systemName: "tortoise")
                    Slider(value: $model.config.ttsRate, in: 0.1...1)
                    Image(systemName: "hare")
                }
            }
            if !voices.isEmpty {
                HStack {
                    Text("音色").font(.subheadline)
                    Spacer()
                    Picker("音色", selection: $model.config.ttsVoice) {
                        Text("默认").tag("")
                        ForEach(voices, id: \.identifier) { v in Text("\(v.name)（\(v.language)）").tag(v.identifier) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(model.sleepMinutes > 0 ? "定时关闭：\(model.sleepMinutes) 分钟后" : "定时关闭").font(.subheadline)
                HStack {
                    ForEach([0, 15, 30, 60, 90], id: \.self) { m in
                        Button(m == 0 ? "关" : "\(m)分") { model.setSleep(m) }
                            .buttonStyle(.bordered)
                            .tint(model.sleepMinutes == m ? .brand : .gray)
                    }
                }
            }
            if model.speaking {
                Button(role: .destructive) { model.stopSpeaking() } label: { Text("退出听书").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .tint(.brand)
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Change source sheet

struct ChangeSourceSheet: View {
    @ObservedObject var model: ReaderModel
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @State private var results: [SearchBook] = []
    @State private var done = 0
    @State private var total = 0
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ProgressView(value: Double(done), total: Double(max(total, 1))).tint(.brand)
                    Text("已检索 \(done)/\(total) 个书源，找到 \(results.count) 个来源").font(.caption).foregroundColor(.secondary)
                }
                Section {
                    ForEach(results) { r in
                        Button {
                            task?.cancel()
                            Task { await model.changeSource(to: r) }
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.originName).font(.subheadline.weight(.medium))
                                    Text(r.latestChapter.isEmpty ? r.author : "最新：\(r.latestChapter)").font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if r.origin == model.book.origin { Image(systemName: "checkmark.circle.fill").foregroundColor(.brand) }
                            }
                        }
                        .foregroundColor(.primary)
                    }
                }
            }
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { task?.cancel(); dismiss() } } }
            .onAppear(perform: start)
            .onDisappear { task?.cancel() }
        }
    }

    private func start() {
        let name = model.book.name
        let author = model.book.author
        let sources = store.enabledSources.filter { $0.hasSearch }
        total = sources.count
        done = 0
        results = []
        task = Task {
            await withTaskGroup(of: [SearchBook].self) { group in
                var idx = 0
                while idx < min(10, sources.count) {
                    let s = sources[idx]
                    group.addTask { (try? await SourceEngine(source: s).search(name)) ?? [] }
                    idx += 1
                }
                while let list = await group.next() {
                    if Task.isCancelled { group.cancelAll(); break }
                    done += 1
                    for b in list where b.name == name && (author.isEmpty || b.author.isEmpty || b.author == author) {
                        if !results.contains(where: { $0.origin == b.origin }) { results.append(b) }
                    }
                    if idx < sources.count {
                        let s = sources[idx]
                        group.addTask { (try? await SourceEngine(source: s).search(name)) ?? [] }
                        idx += 1
                    }
                }
            }
        }
    }
}

// MARK: - Settings form (from Mine tab)

struct ReaderSettingsForm: View {
    @State private var config = ReaderConfig.load()
    @AppStorage("check.keyword") private var checkKeyword = "我的"

    var body: some View {
        Form {
            Section("排版") {
                Stepper("字号 \(Int(config.fontSize))", value: $config.fontSize, in: 12...36)
                Picker("字体", selection: $config.font) { ForEach(ReaderFont.all) { Text($0.name).tag($0.id) } }
                Picker("翻页方式", selection: $config.pageMode) { ForEach(PageMode.allCases) { Text($0.rawValue).tag($0) } }
                Picker("背景", selection: $config.theme) { ForEach(Array(ReaderTheme.all.enumerated()), id: \.offset) { i, t in Text(t.name).tag(i) } }
                Picker("简繁转换", selection: $config.convert) { Text("不转换").tag(0)
                        Text("简→繁").tag(1)
                        Text("繁→简").tag(2) }
            }
            Section("预览") {
                Text("　　天色将晚，山间的风带着凉意。他合上书卷，望向远处渐次亮起的灯火。")
                    .font(Font(ReaderFont.uiFont(config.font, size: CGFloat(config.fontSize), bold: config.boldText)))
                    .lineSpacing(CGFloat(config.fontSize * config.lineSpacing))
                    .foregroundColor(Color(uiColor: config.themeValue.text))
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: config.themeValue.bg), in: RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(EdgeInsets())
            }
            Section("习惯") {
                Toggle("屏幕常亮", isOn: $config.keepScreenOn)
                Toggle("两端对齐", isOn: $config.justify)
                Toggle("粗体正文", isOn: $config.boldText)
                Toggle("显示页脚", isOn: $config.showFooter)
                Toggle("点击左侧也翻下一页", isOn: $config.tapLeftNext)
            }
            Section {
                TextField("校验关键字", text: $checkKeyword)
            } header: { Text("书源校验") } footer: { Text("校验书源时用这个关键字搜索，有结果即视为可用。") }
        }
        .navigationTitle("阅读设置")
        .onChange(of: config) { c in c.save() }
    }
}
