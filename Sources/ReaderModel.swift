import SwiftUI
import UIKit
import AVFoundation

struct PageRef: Equatable {
    var chapter: Int
    var page: Int   // -1 means "last page" (resolved once paginated)
}

final class ChapterLayout {
    let storage: NSTextStorage
    let manager: NSLayoutManager
    var containers: [NSTextContainer] = []
    var charRanges: [NSRange] = []
    var glyphRanges: [NSRange] = []
    let title: String

    init(text: NSAttributedString, size: CGSize, title: String) {
        self.title = title
        storage = NSTextStorage(attributedString: text)
        manager = NSLayoutManager()
        manager.usesFontLeading = true
        storage.addLayoutManager(manager)
        var guardCount = 0
        while guardCount < 5000 {
            guardCount += 1
            let c = NSTextContainer(size: size)
            c.lineFragmentPadding = 0
            c.maximumNumberOfLines = 0
            manager.addTextContainer(c)
            let g = manager.glyphRange(for: c)
            if g.length == 0 {
                manager.removeTextContainer(at: manager.textContainers.count - 1)
                break
            }
            containers.append(c)
            glyphRanges.append(g)
            charRanges.append(manager.characterRange(forGlyphRange: g, actualGlyphRange: nil))
            if NSMaxRange(g) >= manager.numberOfGlyphs { break }
        }
        if containers.isEmpty {
            let c = NSTextContainer(size: size)
            manager.addTextContainer(c)
            containers.append(c)
            glyphRanges.append(NSRange(location: 0, length: 0))
            charRanges.append(NSRange(location: 0, length: 0))
        }
    }

    var pageCount: Int { containers.count }

    func page(containing offset: Int) -> Int {
        for (i, r) in charRanges.enumerated() where offset < NSMaxRange(r) { return i }
        return max(0, charRanges.count - 1)
    }

    func text(of page: Int) -> String {
        guard page >= 0 && page < charRanges.count else { return "" }
        return (storage.string as NSString).substring(with: charRanges[page])
    }
}

@MainActor
final class ReaderModel: NSObject, ObservableObject {
    @Published var book: Book
    @Published var chapters: [Chapter] = []
    @Published var current = PageRef(chapter: 0, page: 0)
    @Published var config = ReaderConfig.load() { didSet { if oldValue != config { config.save(); configChanged(oldValue) } } }
    @Published var loadingText: String? = "正在加载…"
    @Published var errorText: String?
    @Published var showMenu = false
    @Published var speaking = false
    @Published var speakPaused = false
    @Published var autoPaging = false
    @Published var sleepMinutes = 0
    @Published var layoutVersion = 0

    var texts: [Int: String] = [:]
    var layouts: [Int: ChapterLayout] = [:]
    private var loadingSet = Set<Int>()
    var pageSize: CGSize = .zero
    var source: BookSource?
    var preferTitle: String?

    // controller hooks
    var onChapterReady: ((Int) -> Void)?
    var onJump: ((PageRef) -> Void)?
    var onTurn: ((Bool) -> Void)?

    private var readStart = Date()
    private var statTimer: Timer?
    private var autoTimer: Timer?
    private var sleepTimer: Timer?
    private let synth = AVSpeechSynthesizer()
    private var speakParagraphs: [(String, Int)] = []
    private var speakIndex = 0
    private var originalBrightness: CGFloat = UIScreen.main.brightness

    init(book: Book, startChapter: Int?) {
        var b = book
        if let s = startChapter { b.durChapterIndex = s; b.durChapterPos = 0 }
        self.book = b
        self.source = Store.shared.source(for: book.origin)
        super.init()
        current = PageRef(chapter: b.durChapterIndex, page: 0)
        synth.delegate = self
    }

    var theme: ReaderTheme { config.themeValue }

    // MARK: lifecycle

    func start() {
        UIApplication.shared.isIdleTimerDisabled = config.keepScreenOn
        readStart = Date()
        statTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.flushStats() }
        }
        Task { await loadToc() }
    }

    func stop() {
        flushStats()
        saveProgress()
        statTimer?.invalidate()
        autoTimer?.invalidate()
        sleepTimer?.invalidate()
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        UIApplication.shared.isIdleTimerDisabled = false
        UIScreen.main.brightness = originalBrightness
    }

    private func flushStats() {
        let s = Int(Date().timeIntervalSince(readStart))
        readStart = Date()
        if s > 0 && s < 600 && Store.shared.isOnShelf(book) { Store.shared.addReading(seconds: s, bookId: book.id) }
    }

    func loadToc(refresh: Bool = false) async {
        loadingText = refresh ? "正在刷新目录…" : "正在加载目录…"
        errorText = nil
        do {
            let (b, list) = try await BookLoader.loadToc(book, source: source, refresh: refresh)
            var nb = book
            nb.totalChapters = list.count
            if !b.latestChapter.isEmpty { nb.latestChapter = b.latestChapter }
            if nb.coverUrl.isEmpty { nb.coverUrl = b.coverUrl }
            if nb.intro.isEmpty { nb.intro = b.intro }
            nb.tocUrl = b.tocUrl.isEmpty ? nb.tocUrl : b.tocUrl
            nb.newChapters = 0
            book = nb
            chapters = list
            guard !list.isEmpty else { loadingText = nil; errorText = "目录为空"; return }
            if let t = preferTitle {
                let norm: (String) -> String = { $0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "") }
                if let j = list.firstIndex(where: { norm($0.title) == norm(t) }) { book.durChapterIndex = j }
                preferTitle = nil
            }
            let idx = min(max(book.durChapterIndex, 0), list.count - 1)
            current = PageRef(chapter: idx, page: 0)
            loadingText = "正在加载章节…"
            await ensureLoaded(idx)
            if let l = layouts[idx] { current = PageRef(chapter: idx, page: l.page(containing: book.durChapterPos)) }
            loadingText = nil
            onJump?(current)
            prefetch(around: idx)
            saveProgress()
        } catch {
            loadingText = nil
            errorText = error.localizedDescription
        }
    }

    // MARK: chapter loading

    func isReady(_ i: Int) -> Bool { layouts[i] != nil }

    func ensureLoaded(_ i: Int) async {
        guard i >= 0 && i < chapters.count else { return }
        if layouts[i] != nil { return }
        if texts[i] == nil {
            if loadingSet.contains(i) {
                while loadingSet.contains(i) { try? await Task.sleep(nanoseconds: 100_000_000) }
            } else {
                loadingSet.insert(i)
                do {
                    let raw = try await BookLoader.content(book, chapters: chapters, index: i, source: source)
                    texts[i] = process(raw)
                } catch {
                    texts[i] = "本章加载失败：\(error.localizedDescription)\n\n点击菜单中的「刷新」重试，或尝试「换源」。"
                }
                loadingSet.remove(i)
            }
        }
        paginate(i)
        layoutVersion += 1
        onChapterReady?(i)
    }

    func ensureLoadedAsync(_ i: Int) {
        Task { await ensureLoaded(i) }
    }

    private func process(_ raw: String) -> String {
        var t = Store.shared.applyReplace(raw, book: book)
        switch config.convert {
        case 1: t = t.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? t
        case 2: t = t.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? t
        default: break
        }
        return t
    }

    func prefetch(around i: Int) {
        for j in [i + 1, i + 2, i - 1] where j >= 0 && j < chapters.count && layouts[j] == nil {
            Task { await ensureLoaded(j) }
        }
        // evict far chapters
        for k in layouts.keys where abs(k - i) > 4 { layouts[k] = nil; texts[k] = nil }
    }

    func reloadChapter() {
        let i = current.chapter
        BookCache.saveContent("", book.id, i)
        try? FileManager.default.removeItem(at: BookCache.dir(book.id).appendingPathComponent("\(i).txt"))
        texts[i] = nil
        layouts[i] = nil
        Task {
            loadingText = "正在重新加载…"
            await ensureLoaded(i)
            loadingText = nil
            current = PageRef(chapter: i, page: 0)
            onJump?(current)
        }
    }

    // MARK: layout

    func attributed(for i: Int) -> NSAttributedString {
        let title = i < chapters.count ? chapters[i].title : ""
        let body = texts[i] ?? ""
        let fs = CGFloat(config.fontSize)
        let font = ReaderFont.uiFont(config.font, size: fs, bold: config.boldText)
        let titleFont = ReaderFont.uiFont(config.font, size: fs * 1.32, bold: true)
        let color = theme.text
        let ps = NSMutableParagraphStyle()
        ps.lineSpacing = fs * CGFloat(config.lineSpacing)
        ps.paragraphSpacing = fs * CGFloat(config.paragraphSpacing)
        ps.alignment = config.justify ? .justified : .natural
        ps.lineBreakMode = .byWordWrapping
        let tps = NSMutableParagraphStyle()
        tps.lineSpacing = fs * 0.4
        tps.paragraphSpacing = fs * 1.6
        let out = NSMutableAttributedString(string: title + "\n", attributes: [.font: titleFont, .foregroundColor: color, .paragraphStyle: tps])
        let paras = body.components(separatedBy: "\n").filter { !$0.trimmed.isEmpty }.map { "\u{3000}\u{3000}" + $0.trimmingCharacters(in: TextFormatter.trimSet) }
        out.append(NSAttributedString(string: paras.joined(separator: "\n"), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: ps, .kern: CGFloat(config.letterSpacing)]))
        return out
    }

    func paginate(_ i: Int) {
        guard pageSize.width > 10, pageSize.height > 10, texts[i] != nil else { return }
        layouts[i] = ChapterLayout(text: attributed(for: i), size: pageSize, title: i < chapters.count ? chapters[i].title : "")
    }

    func setPageSize(_ size: CGSize) {
        guard abs(size.width - pageSize.width) > 0.5 || abs(size.height - pageSize.height) > 0.5 else { return }
        pageSize = size
        relayoutAll()
    }

    func relayoutAll() {
        let offset = currentOffset
        layouts = [:]
        for k in texts.keys { paginate(k) }
        if let l = layouts[current.chapter] { current.page = l.page(containing: offset) }
        layoutVersion += 1
        onJump?(current)
    }

    private func configChanged(_ old: ReaderConfig) {
        UIApplication.shared.isIdleTimerDisabled = config.keepScreenOn
        if old.convert != config.convert {
            let keys = Array(texts.keys)
            texts = [:]; layouts = [:]
            Task {
                for k in keys { await ensureLoaded(k) }
                if let l = layouts[current.chapter] { current.page = min(current.page, l.pageCount - 1) }
                onJump?(current)
            }
            return
        }
        let needsLayout = old.fontSize != config.fontSize || old.lineSpacing != config.lineSpacing || old.paragraphSpacing != config.paragraphSpacing ||
            old.letterSpacing != config.letterSpacing || old.marginH != config.marginH || old.theme != config.theme || old.font != config.font ||
            old.boldText != config.boldText || old.justify != config.justify
        if needsLayout { relayoutAll() }
        if old.autoPageSeconds != config.autoPageSeconds && autoPaging { startAutoPage() }
        if old.ttsRate != config.ttsRate || old.ttsVoice != config.ttsVoice, speaking { restartSpeaking() }
    }

    // MARK: navigation

    var currentLayout: ChapterLayout? { layouts[current.chapter] }

    var currentOffset: Int {
        guard let l = currentLayout, current.page >= 0, current.page < l.charRanges.count else { return book.durChapterPos }
        return l.charRanges[current.page].location
    }

    func resolve(_ ref: PageRef) -> PageRef {
        guard let l = layouts[ref.chapter] else { return ref }
        var r = ref
        if r.page < 0 || r.page >= l.pageCount { r.page = l.pageCount - 1 }
        return r
    }

    func next(of ref: PageRef) -> PageRef? {
        if let l = layouts[ref.chapter], ref.page >= 0, ref.page + 1 < l.pageCount { return PageRef(chapter: ref.chapter, page: ref.page + 1) }
        if ref.chapter + 1 < chapters.count { return PageRef(chapter: ref.chapter + 1, page: 0) }
        return nil
    }

    func prev(of ref: PageRef) -> PageRef? {
        if ref.page > 0 { return PageRef(chapter: ref.chapter, page: ref.page - 1) }
        if ref.chapter > 0 { return PageRef(chapter: ref.chapter - 1, page: -1) }
        return nil
    }

    func didShow(_ ref: PageRef) {
        let changedChapter = ref.chapter != current.chapter
        current = resolve(ref)
        if changedChapter { prefetch(around: current.chapter) }
        saveProgress()
    }

    func jump(toChapter i: Int, page: Int = 0) {
        guard i >= 0 && i < chapters.count else { return }
        current = PageRef(chapter: i, page: page)
        if layouts[i] == nil {
            loadingText = "正在加载章节…"
            Task {
                await ensureLoaded(i)
                loadingText = nil
                current = resolve(PageRef(chapter: i, page: page))
                onJump?(current)
                saveProgress()
                prefetch(around: i)
            }
        } else {
            current = resolve(current)
            onJump?(current)
            saveProgress()
            prefetch(around: i)
        }
    }

    func jump(toChapter i: Int, offset: Int) {
        guard i >= 0 && i < chapters.count else { return }
        Task {
            await ensureLoaded(i)
            let p = layouts[i]?.page(containing: offset) ?? 0
            current = PageRef(chapter: i, page: p)
            onJump?(current)
            saveProgress()
            prefetch(around: i)
        }
    }

    func saveProgress() {
        guard !chapters.isEmpty else { return }
        var b = Store.shared.book(book.id) ?? book
        b.durChapterIndex = current.chapter
        b.durChapterPos = currentOffset
        b.durChapterTitle = current.chapter < chapters.count ? chapters[current.chapter].title : ""
        b.totalChapters = chapters.count
        b.lastReadTime = Date()
        b.newChapters = 0
        if !book.latestChapter.isEmpty { b.latestChapter = book.latestChapter }
        if b.coverUrl.isEmpty { b.coverUrl = book.coverUrl }
        b.tocUrl = book.tocUrl
        book.durChapterIndex = b.durChapterIndex
        book.durChapterPos = b.durChapterPos
        book.durChapterTitle = b.durChapterTitle
        book.lastReadTime = b.lastReadTime
        if Store.shared.isOnShelf(b) { Store.shared.updateBook(b) }
    }

    var bookProgress: Double {
        guard !chapters.isEmpty else { return 0 }
        let pc = Double(currentLayout?.pageCount ?? 1)
        return (Double(current.chapter) + Double(current.page + 1) / max(pc, 1)) / Double(chapters.count)
    }

    var chapterTitle: String { current.chapter < chapters.count ? chapters[current.chapter].title : book.name }

    // MARK: change source

    func changeSource(to sb: SearchBook) async {
        let oldIdx = current.chapter
        preferTitle = chapterTitle
        var nb = book
        nb.origin = sb.origin
        nb.originName = sb.originName
        nb.bookUrl = sb.bookUrl
        nb.tocUrl = ""
        if !sb.coverUrl.isEmpty { nb.coverUrl = sb.coverUrl }
        nb.durChapterIndex = oldIdx
        nb.durChapterPos = 0
        BookCache.delete(book.id)
        source = Store.shared.source(for: sb.origin)
        texts = [:]
        layouts = [:]
        book = nb
        if var sbk = Store.shared.book(book.id) {
            sbk.origin = nb.origin; sbk.originName = nb.originName; sbk.bookUrl = nb.bookUrl; sbk.tocUrl = ""
            if !sb.coverUrl.isEmpty { sbk.coverUrl = sb.coverUrl }
            Store.shared.updateBook(sbk)
        }
        await loadToc(refresh: true)
    }

    // MARK: bookmarks

    func addBookmark() -> Bool {
        guard let l = currentLayout else { return false }
        let text = l.text(of: current.page).trimmingCharacters(in: TextFormatter.trimSet)
        let m = Bookmark(bookId: book.id, bookName: book.name, chapterIndex: current.chapter, chapterPos: currentOffset, chapterTitle: chapterTitle, text: String(text.prefix(120)))
        Store.shared.bookmarks.append(m)
        return true
    }

    // MARK: auto page

    func toggleAutoPage() {
        autoPaging.toggle()
        if autoPaging { startAutoPage() } else { autoTimer?.invalidate() }
    }

    private func startAutoPage() {
        autoTimer?.invalidate()
        autoTimer = Timer.scheduledTimer(withTimeInterval: config.autoPageSeconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, !self.showMenu else { return }
                self.onTurn?(true)
            }
        }
    }

    // MARK: brightness

    func setBrightness(_ v: CGFloat) { UIScreen.main.brightness = v }

    // MARK: TTS

    func startSpeaking() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        speaking = true
        speakPaused = false
        prepareParagraphs(fromOffset: currentOffset)
        speakNext()
    }

    func restartSpeaking() {
        synth.stopSpeaking(at: .immediate)
        let off = speakIndex < speakParagraphs.count ? speakParagraphs[speakIndex].1 : currentOffset
        prepareParagraphs(fromOffset: off)
        speakNext()
    }

    func pauseSpeaking() {
        if synth.isPaused { synth.continueSpeaking(); speakPaused = false } else { synth.pauseSpeaking(at: .word); speakPaused = true }
    }

    func stopSpeaking() {
        speaking = false
        speakPaused = false
        synth.stopSpeaking(at: .immediate)
        sleepTimer?.invalidate()
        sleepMinutes = 0
    }

    func setSleep(_ minutes: Int) {
        sleepTimer?.invalidate()
        sleepMinutes = minutes
        guard minutes > 0 else { return }
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stopSpeaking() }
        }
    }

    private func prepareParagraphs(fromOffset off: Int) {
        speakParagraphs = []
        speakIndex = 0
        let s = (currentLayout?.storage.string ?? attributed(for: current.chapter).string) as NSString
        var loc = 0
        while loc < s.length {
            let r = s.paragraphRange(for: NSRange(location: loc, length: 0))
            let p = s.substring(with: r).trimmingCharacters(in: TextFormatter.trimSet)
            if NSMaxRange(r) > off && !p.isEmpty { speakParagraphs.append((p, r.location)) }
            loc = NSMaxRange(r)
            if r.length == 0 { break }
        }
    }

    private func speakNext() {
        guard speaking else { return }
        if speakIndex >= speakParagraphs.count {
            // next chapter
            let n = current.chapter + 1
            guard n < chapters.count else { stopSpeaking(); return }
            Task {
                await ensureLoaded(n)
                current = PageRef(chapter: n, page: 0)
                onJump?(current)
                saveProgress()
                prefetch(around: n)
                prepareParagraphs(fromOffset: 0)
                speakNext()
            }
            return
        }
        let (text, off) = speakParagraphs[speakIndex]
        if let l = currentLayout {
            let p = l.page(containing: off)
            if p != current.page { current.page = p; onJump?(current); saveProgress() }
        }
        let u = AVSpeechUtterance(string: text)
        u.rate = Float(AVSpeechUtteranceMinimumSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceMinimumSpeechRate) * Float(config.ttsRate) * 0.75)
        if !config.ttsVoice.isEmpty, let v = AVSpeechSynthesisVoice(identifier: config.ttsVoice) { u.voice = v } else { u.voice = AVSpeechSynthesisVoice(language: "zh-CN") }
        u.postUtteranceDelay = 0.05
        synth.speak(u)
    }

    fileprivate func utteranceFinished() {
        guard speaking else { return }
        speakIndex += 1
        speakNext()
    }
}

extension ReaderModel: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.utteranceFinished() }
    }
}
