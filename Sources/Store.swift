import Foundation
import SwiftUI

enum BookCache {
    static var root: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("books", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func dir(_ id: String) -> URL {
        let u = root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func saveToc(_ chapters: [Chapter], _ id: String) {
        if let d = try? JSONEncoder().encode(chapters) { try? d.write(to: dir(id).appendingPathComponent("toc.json")) }
    }
    static func loadToc(_ id: String) -> [Chapter]? {
        guard let d = try? Data(contentsOf: dir(id).appendingPathComponent("toc.json")) else { return nil }
        return try? JSONDecoder().decode([Chapter].self, from: d)
    }
    static func saveContent(_ text: String, _ id: String, _ index: Int) {
        try? text.write(to: dir(id).appendingPathComponent("\(index).txt"), atomically: true, encoding: .utf8)
    }
    static func loadContent(_ id: String, _ index: Int) -> String? {
        try? String(contentsOf: dir(id).appendingPathComponent("\(index).txt"), encoding: .utf8)
    }
    static func hasContent(_ id: String, _ index: Int) -> Bool {
        FileManager.default.fileExists(atPath: dir(id).appendingPathComponent("\(index).txt").path)
    }
    static func cachedCount(_ id: String) -> Int {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: dir(id).path)) ?? []
        return items.filter { $0.hasSuffix(".txt") }.count
    }
    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id))
    }
    static func clearContent(_ id: String) {
        let d = dir(id)
        for f in (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix(".txt") {
            try? FileManager.default.removeItem(at: d.appendingPathComponent(f))
        }
    }
    static func totalSize() -> Int64 {
        var total: Int64 = 0
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let u as URL in e {
                total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var sources: [BookSource] = [] { didSet { reindex(); persist(sources, "sources.json") } }
    @Published var books: [Book] = [] { didSet { persist(books, "books.json") } }
    @Published var replaceRules: [ReplaceRule] = [] { didSet { persist(replaceRules, "replace.json") } }
    @Published var bookmarks: [Bookmark] = [] { didSet { persist(bookmarks, "bookmarks.json") } }
    @Published var stats: [String: Int] = [:] { didSet { persist(stats, "stats.json") } }
    @Published var searchHistory: [String] = [] { didSet { persist(searchHistory, "history.json") } }
    @Published var downloading: [String: Double] = [:]

    private var loading = true
    let docs: URL

    init() {
        docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        sources = load("sources.json") ?? []
        books = load("books.json") ?? []
        replaceRules = load("replace.json") ?? Store.defaultReplaceRules
        bookmarks = load("bookmarks.json") ?? []
        stats = load("stats.json") ?? [:]
        searchHistory = load("history.json") ?? []
        loading = false
        reindex()
    }

    static let defaultReplaceRules: [ReplaceRule] = [
        ReplaceRule(name: "去除网址广告", pattern: "(?i)(www|m)\\.[a-z0-9-]+\\.(com|net|org|cc|la|info|cn)", replacement: "", isRegex: true, enabled: true),
        ReplaceRule(name: "去除求票推荐", pattern: "(求|跪求)(月票|推荐票|收藏|订阅)[！!。，,]*", replacement: "", isRegex: true, enabled: false),
    ]

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let d = try? Data(contentsOf: docs.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    private var pendingWrites: [String: DispatchWorkItem] = [:]
    private static let ioQueue = DispatchQueue(label: "shijuan.store.io", qos: .utility)

    /// Debounced, off-main persistence: encoding + writing happen on a background queue.
    private func persist<T: Encodable>(_ v: T, _ name: String) {
        if loading { return }
        let url = docs.appendingPathComponent(name)
        pendingWrites[name]?.cancel()
        let item = DispatchWorkItem {
            if let d = try? JSONEncoder().encode(v) { try? d.write(to: url, options: .atomic) }
        }
        pendingWrites[name] = item
        Store.ioQueue.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    // MARK: derived source indexes (recomputed once per change, never inside view bodies)

    private(set) var enabledSources: [BookSource] = []
    private(set) var searchSources: [BookSource] = []
    private(set) var exploreSources: [BookSource] = []
    private(set) var sourceGroups: [String] = []
    private var sourceIndex: [String: Int] = [:]

    private func reindex() {
        var en: [BookSource] = [], se: [BookSource] = [], ex: [BookSource] = []
        var groups = Set<String>()
        var idx: [String: Int] = [:]
        idx.reserveCapacity(sources.count)
        for (i, s) in sources.enumerated() {
            if idx[s.bookSourceUrl] == nil { idx[s.bookSourceUrl] = i }
            for g in s.groupList { groups.insert(g) }
            guard s.enabled else { continue }
            if s.isTextSource { en.append(s); if s.hasSearch { se.append(s) } }
            if s.enabledExplore && s.hasExplore { ex.append(s) }
        }
        enabledSources = en
        searchSources = se.sorted { ($0.weight ?? 0) > ($1.weight ?? 0) }
        exploreSources = ex
        sourceGroups = groups.sorted()
        sourceIndex = idx
    }

    /// Apply many check results in one publish.
    func applyCheckResults(_ results: [String: (Bool, Int)]) {
        guard !results.isEmpty else { return }
        var list = sources
        for (k, v) in results {
            if let i = sourceIndex[k], i < list.count, list[i].bookSourceUrl == k {
                list[i].checkStatus = v.0 ? 1 : 2
                list[i].checkMillis = v.1
            }
        }
        sources = list
    }

    // MARK: sources

    func source(for url: String) -> BookSource? {
        if let i = sourceIndex[url], i < sources.count, sources[i].bookSourceUrl == url { return sources[i] }
        return sources.first { $0.bookSourceUrl == url }
    }

    @discardableResult
    nonisolated static func parseSources(_ text: String) -> [BookSource] {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        guard let data = t.data(using: .utf8) else { return [] }
        var dicts: [Any] = []
        if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let a = obj as? [Any] { dicts = a } else if let d = obj as? [String: Any] {
                if let list = d["sources"] as? [Any] { dicts = list } else if let list = d["bookSources"] as? [Any] { dicts = list } else { dicts = [d] }
            }
        }
        var added: [BookSource] = []
        let dec = JSONDecoder()
        for d in dicts {
            guard JSONSerialization.isValidJSONObject(d), let dd = try? JSONSerialization.data(withJSONObject: d),
                  let s = try? dec.decode(BookSource.self, from: dd) else { continue }
            added.append(s)
        }
        return added
    }

    func importSources(text: String) -> Int { mergeSources(Store.parseSources(text)) }

    func importSources(files urls: [URL]) async -> Int {
        let parsed: [BookSource] = await Task.detached(priority: .userInitiated) {
            var all: [BookSource] = []
            for u in urls {
                guard let d = try? Data(contentsOf: u), let t = TextDecode.string(d) else { continue }
                all += Store.parseSources(t)
            }
            return all
        }.value
        return mergeSources(parsed)
    }

    @discardableResult
    func mergeSources(_ added: [BookSource]) -> Int {
        guard !added.isEmpty else { return 0 }
        var map = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { a, _ in a })
        var order = sources.map { $0.bookSourceUrl }
        for s in added {
            if map[s.bookSourceUrl] == nil { order.append(s.bookSourceUrl) }
            map[s.bookSourceUrl] = s
        }
        sources = order.compactMap { map[$0] }
        return added.count
    }

    func importSources(fromURL raw: String) async throws -> Int {
        var u = raw.trimmed
        if u.hasPrefix("yuedu://") || u.hasPrefix("legado://"), let comps = URLComponents(string: u), let src = comps.queryItems?.first(where: { $0.name == "src" })?.value {
            u = src
        }
        let resp = try await Net.shared.fetch(RequestSpec(url: u))
        let body = resp.body
        let parsed = await Task.detached(priority: .userInitiated) { Store.parseSources(body) }.value
        let n = mergeSources(parsed)
        if n == 0 { throw NetError.message("没有识别到书源（需要阅读 3.0 格式的 JSON）") }
        return n
    }

    func exportSourcesJSON(_ list: [BookSource]? = nil) -> URL? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        guard let d = try? enc.encode(list ?? sources) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("拾卷书源-\(Int(Date().timeIntervalSince1970)).json")
        try? d.write(to: url)
        return url
    }

    func updateSource(_ s: BookSource, oldUrl: String? = nil) {
        let key = oldUrl ?? s.bookSourceUrl
        if let i = sources.firstIndex(where: { $0.bookSourceUrl == key }) { sources[i] = s } else { sources.append(s) }
    }

    // MARK: books

    func book(_ id: String) -> Book? { books.first { $0.id == id } }
    func isOnShelf(_ b: Book) -> Bool { books.contains { $0.id == b.id || ($0.bookUrl == b.bookUrl && $0.origin == b.origin) } }
    func shelfBook(matching b: Book) -> Book? { books.first { $0.id == b.id || ($0.bookUrl == b.bookUrl && $0.origin == b.origin) } }

    func addBook(_ b: Book) {
        if let i = books.firstIndex(where: { $0.id == b.id }) { books[i] = b; return }
        if isOnShelf(b) { return }
        books.insert(b, at: 0)
    }

    func updateBook(_ b: Book) {
        if let i = books.firstIndex(where: { $0.id == b.id }) { books[i] = b }
    }

    func removeBook(_ b: Book) {
        books.removeAll { $0.id == b.id }
        bookmarks.removeAll { $0.bookId == b.id }
        BookCache.delete(b.id)
    }

    var groups: [String] { Array(Set(books.map { $0.group }.filter { !$0.isEmpty })).sorted() }

    // MARK: stats

    static let dayFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    func addReading(seconds: Int, bookId: String) {
        guard seconds > 0 else { return }
        let k = Store.dayFormatter.string(from: Date())
        stats[k, default: 0] += seconds
        if let i = books.firstIndex(where: { $0.id == bookId }) { books[i].readSeconds += seconds }
    }

    var todaySeconds: Int { stats[Store.dayFormatter.string(from: Date())] ?? 0 }
    var totalSeconds: Int { stats.values.reduce(0, +) }
    var streakDays: Int {
        var n = 0
        var d = Date()
        while (stats[Store.dayFormatter.string(from: d)] ?? 0) > 0 {
            n += 1
            d = Calendar.current.date(byAdding: .day, value: -1, to: d) ?? d
        }
        if n == 0, let y = Calendar.current.date(byAdding: .day, value: -1, to: Date()) {
            var dd = y
            while (stats[Store.dayFormatter.string(from: dd)] ?? 0) > 0 {
                n += 1
                dd = Calendar.current.date(byAdding: .day, value: -1, to: dd) ?? dd
            }
        }
        return n
    }

    func last7Days() -> [(String, Int)] {
        let f = DateFormatter(); f.dateFormat = "E"; f.locale = Locale(identifier: "zh_CN")
        return (0..<7).reversed().map { off in
            let d = Calendar.current.date(byAdding: .day, value: -off, to: Date()) ?? Date()
            return (f.string(from: d), (stats[Store.dayFormatter.string(from: d)] ?? 0) / 60)
        }
    }

    // MARK: search history

    func addHistory(_ k: String) {
        let t = k.trimmed
        guard !t.isEmpty else { return }
        searchHistory.removeAll { $0 == t }
        searchHistory.insert(t, at: 0)
        if searchHistory.count > 20 { searchHistory = Array(searchHistory.prefix(20)) }
    }

    // MARK: replace rules

    func applyReplace(_ text: String, book: Book) -> String {
        var t = text
        for r in replaceRules where r.enabled && !r.pattern.isEmpty {
            if !r.scope.trimmed.isEmpty {
                let scopes = r.scope.split(whereSeparator: { ",;，；".contains($0) }).map { $0.trimmed }
                if !scopes.contains(where: { book.name.contains($0) || book.originName.contains($0) || book.origin.contains($0) }) { continue }
            }
            if r.isRegex {
                t = t.replacingOccurrences(of: r.pattern, with: r.replacement, options: .regularExpression)
            } else {
                t = t.replacingOccurrences(of: r.pattern, with: r.replacement)
            }
        }
        return t
    }

    // MARK: backup

    struct Backup: Codable {
        var version = 1
        var sources: [BookSource]
        var books: [Book]
        var replaceRules: [ReplaceRule]
        var bookmarks: [Bookmark]
        var stats: [String: Int]
        var config: ReaderConfig?
    }

    func makeBackup() -> URL? {
        let b = Backup(sources: sources, books: books, replaceRules: replaceRules, bookmarks: bookmarks, stats: stats, config: ReaderConfig.load())
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(b) else { return nil }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("拾卷备份-\(f.string(from: Date())).json")
        try? d.write(to: url)
        return url
    }

    func restore(_ data: Data) -> Bool {
        guard let b = try? JSONDecoder().decode(Backup.self, from: data) else { return false }
        var smap = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { a, _ in a })
        for s in b.sources { smap[s.bookSourceUrl] = s }
        sources = Array(smap.values).sorted { $0.bookSourceName < $1.bookSourceName }
        for bk in b.books where !books.contains(where: { $0.id == bk.id }) { books.append(bk) }
        for r in b.replaceRules where !replaceRules.contains(where: { $0.id == r.id }) { replaceRules.append(r) }
        for m in b.bookmarks where !bookmarks.contains(where: { $0.id == m.id }) { bookmarks.append(m) }
        for (k, v) in b.stats { stats[k] = max(stats[k] ?? 0, v) }
        b.config?.save()
        return true
    }
}

// MARK: - Book loader (toc + content with caching)

enum BookLoader {
    static func loadToc(_ book: Book, source: BookSource?, refresh: Bool = false) async throws -> (Book, [Chapter]) {
        if !refresh, let cached = BookCache.loadToc(book.id), !cached.isEmpty { return (book, cached) }
        if book.isLocal { return (book, BookCache.loadToc(book.id) ?? []) }
        guard let src = source else { throw NetError.message("找不到书源：\(book.originName)") }
        let engine = SourceEngine(source: src)
        let (info, html) = try await engine.bookInfo(book)
        let chapters = try await engine.toc(info, html: html)
        guard !chapters.isEmpty else { throw NetError.message("目录为空，可能书源已失效") }
        var b = info
        b.totalChapters = chapters.count
        if let last = chapters.last { b.latestChapter = last.title }
        BookCache.saveToc(chapters, book.id)
        return (b, chapters)
    }

    static func content(_ book: Book, chapters: [Chapter], index: Int, source: BookSource?, refresh: Bool = false) async throws -> String {
        if !refresh, let c = BookCache.loadContent(book.id, index) { return c }
        guard index >= 0 && index < chapters.count else { throw NetError.empty }
        guard let src = source else { throw NetError.message("找不到书源") }
        let next = index + 1 < chapters.count ? chapters[index + 1].url : nil
        let text = try await SourceEngine(source: src).content(chapters[index], nextChapterUrl: next)
        BookCache.saveContent(text, book.id, index)
        return text
    }
}

// MARK: - Local TXT import

enum LocalImporter {
    static func importTxt(_ url: URL) throws -> Book {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: Net.gb18030) ?? String(data: data, encoding: .utf16) ?? ""
        if text.isEmpty { throw NetError.message("无法识别文件编码") }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let name = url.deletingPathExtension().lastPathComponent
        var book = Book(name: name.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: ""), bookUrl: "local://" + name, origin: "local")
        book.originName = "本地"
        let ns = text as NSString
        let pattern = "^[ \\t\\u3000]*((第[0-9零〇一二两三四五六七八九十百千万]+[章节回卷集部篇])|(序章|楔子|引子|序言|前言|尾声|后记|番外)|(Chapter\\s*\\d+))[^\\n]{0,40}$"
        let re = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines, .caseInsensitive])
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var chapters: [Chapter] = []
        var contents: [String] = []
        if matches.count >= 2 {
            if matches[0].range.location > 0 {
                let pre = ns.substring(to: matches[0].range.location).trimmed
                if pre.count > 50 { chapters.append(Chapter(index: 0, title: "前言", url: "")); contents.append(pre) }
            }
            for (i, m) in matches.enumerated() {
                let title = ns.substring(with: m.range).trimmingCharacters(in: TextFormatter.trimSet)
                let start = m.range.location + m.range.length
                let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                let body = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                chapters.append(Chapter(index: chapters.count, title: title, url: ""))
                contents.append(body)
            }
        } else {
            let size = 6000
            var loc = 0
            var n = 1
            while loc < ns.length {
                let len = min(size, ns.length - loc)
                var r = NSRange(location: loc, length: len)
                if loc + len < ns.length {
                    let nl = ns.range(of: "\n", options: [], range: NSRange(location: loc + len, length: min(500, ns.length - loc - len)))
                    if nl.location != NSNotFound { r.length = nl.location - loc }
                }
                chapters.append(Chapter(index: chapters.count, title: "第 \(n) 节", url: ""))
                contents.append(ns.substring(with: r))
                loc = r.location + r.length
                n += 1
            }
        }
        for (i, c) in contents.enumerated() {
            BookCache.saveContent(TextFormatter.formatContent(c, title: nil), book.id, i)
        }
        BookCache.saveToc(chapters, book.id)
        book.totalChapters = chapters.count
        book.latestChapter = chapters.last?.title ?? ""
        book.intro = String(TextFormatter.formatContent(contents.first ?? "", title: nil).prefix(200))
        return book
    }
}
