import Foundation
import UIKit

// MARK: - Flexible decoding helpers

struct FlexValue: Decodable {
    let string: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { string = nil; return }
        if let s = try? c.decode(String.self) { string = s; return }
        if let i = try? c.decode(Int.self) { string = String(i); return }
        if let d = try? c.decode(Double.self) { string = String(d); return }
        if let b = try? c.decode(Bool.self) { string = String(b); return }
        string = nil
    }
}

extension KeyedDecodingContainer {
    func flexString(_ k: Key) -> String? {
        if let v = try? decodeIfPresent(FlexValue.self, forKey: k) { return v.string }
        return nil
    }
    func flexInt(_ k: Key) -> Int? {
        if let s = flexString(k) { return Int(s) ?? Double(s).map { Int($0) } }
        return nil
    }
    func flexBool(_ k: Key, _ def: Bool) -> Bool {
        if let s = flexString(k)?.lowercased() {
            if s == "true" || s == "1" { return true }
            if s == "false" || s == "0" { return false }
        }
        return def
    }
    func ruleDict(_ k: Key) -> [String: String]? {
        if let d = try? decodeIfPresent([String: FlexValue].self, forKey: k) {
            var out: [String: String] = [:]
            for (key, v) in d { if let s = v.string { out[key] = s } }
            return out
        }
        if let s = try? decodeIfPresent(String.self, forKey: k), let data = s.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var out: [String: String] = [:]
            for (key, v) in obj { out[key] = "\(v)" }
            return out
        }
        return nil
    }
}

// MARK: - Book source (Legado 3.x compatible)

struct BookSource: Codable, Identifiable, Hashable {
    var bookSourceUrl: String
    var bookSourceName: String
    var bookSourceGroup: String?
    var bookSourceType: Int?
    var bookSourceComment: String?
    var enabled: Bool = true
    var enabledExplore: Bool = true
    var header: String?
    var searchUrl: String?
    var exploreUrl: String?
    var bookUrlPattern: String?
    var weight: Int?
    var customOrder: Int?
    var lastUpdateTime: Int64?
    var ruleSearch: [String: String]?
    var ruleExplore: [String: String]?
    var ruleBookInfo: [String: String]?
    var ruleToc: [String: String]?
    var ruleContent: [String: String]?
    // app-side status
    var checkStatus: Int? // 0 unknown 1 ok 2 fail
    var checkMillis: Int?

    var id: String { bookSourceUrl }

    enum CodingKeys: String, CodingKey {
        case bookSourceUrl, bookSourceName, bookSourceGroup, bookSourceType, bookSourceComment, enabled, enabledExplore,
             header, searchUrl, exploreUrl, bookUrlPattern, weight, customOrder, lastUpdateTime,
             ruleSearch, ruleExplore, ruleBookInfo, ruleToc, ruleContent, checkStatus, checkMillis
    }

    init(url: String, name: String) {
        bookSourceUrl = url
        bookSourceName = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let url = c.flexString(.bookSourceUrl), !url.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no url"))
        }
        bookSourceUrl = url
        bookSourceName = c.flexString(.bookSourceName) ?? url
        bookSourceGroup = c.flexString(.bookSourceGroup)
        bookSourceType = c.flexInt(.bookSourceType)
        bookSourceComment = c.flexString(.bookSourceComment)
        enabled = c.flexBool(.enabled, true)
        enabledExplore = c.flexBool(.enabledExplore, true)
        header = c.flexString(.header)
        searchUrl = c.flexString(.searchUrl)
        exploreUrl = c.flexString(.exploreUrl)
        bookUrlPattern = c.flexString(.bookUrlPattern)
        weight = c.flexInt(.weight)
        customOrder = c.flexInt(.customOrder)
        lastUpdateTime = c.flexString(.lastUpdateTime).flatMap { Int64($0) }
        ruleSearch = c.ruleDict(.ruleSearch)
        ruleExplore = c.ruleDict(.ruleExplore)
        ruleBookInfo = c.ruleDict(.ruleBookInfo)
        ruleToc = c.ruleDict(.ruleToc)
        ruleContent = c.ruleDict(.ruleContent)
        checkStatus = c.flexInt(.checkStatus)
        checkMillis = c.flexInt(.checkMillis)
    }

    var groupList: [String] {
        (bookSourceGroup ?? "").split(whereSeparator: { ",;，；".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    var hasExplore: Bool { !(exploreUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasSearch: Bool { !(searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isTextSource: Bool { (bookSourceType ?? 0) == 0 }
}

// MARK: - Books

struct SearchBook: Identifiable, Hashable {
    var id: String { origin + "|" + bookUrl }
    var name: String
    var author: String = ""
    var kind: String = ""
    var coverUrl: String = ""
    var intro: String = ""
    var latestChapter: String = ""
    var wordCount: String = ""
    var bookUrl: String
    var origin: String
    var originName: String
    var tocHtml: String? = nil

    func toBook() -> Book {
        var b = Book(name: name, bookUrl: bookUrl, origin: origin)
        b.author = author; b.kind = kind; b.coverUrl = coverUrl; b.intro = intro
        b.latestChapter = latestChapter; b.wordCount = wordCount; b.originName = originName
        return b
    }
}

struct Book: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var author: String = ""
    var coverUrl: String = ""
    var intro: String = ""
    var kind: String = ""
    var wordCount: String = ""
    var latestChapter: String = ""
    var bookUrl: String
    var tocUrl: String = ""
    var origin: String
    var originName: String = ""
    var durChapterIndex: Int = 0
    var durChapterPos: Int = 0
    var durChapterTitle: String = ""
    var totalChapters: Int = 0
    var lastReadTime: Date = .distantPast
    var addedTime: Date = Date()
    var lastCheckTime: Date = .distantPast
    var newChapters: Int = 0
    var group: String = ""
    var pinned: Bool = false
    var readSeconds: Int = 0
    var finished: Bool = false
    var customCover: String = ""

    init(name: String, bookUrl: String, origin: String) {
        self.name = name; self.bookUrl = bookUrl; self.origin = origin
    }

    var isLocal: Bool { origin == "local" }
    var hasRead: Bool { lastReadTime > .distantPast }
    var progress: Double {
        guard totalChapters > 0 else { return 0 }
        return min(1, Double(durChapterIndex + 1) / Double(totalChapters))
    }

    enum CodingKeys: String, CodingKey {
        case id, name, author, coverUrl, intro, kind, wordCount, latestChapter, bookUrl, tocUrl, origin, originName,
             durChapterIndex, durChapterPos, durChapterTitle, totalChapters, lastReadTime, addedTime, lastCheckTime,
             newChapters, group, pinned, readSeconds, finished, customCover
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? "未知"
        author = (try? c.decode(String.self, forKey: .author)) ?? ""
        coverUrl = (try? c.decode(String.self, forKey: .coverUrl)) ?? ""
        intro = (try? c.decode(String.self, forKey: .intro)) ?? ""
        kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
        wordCount = (try? c.decode(String.self, forKey: .wordCount)) ?? ""
        latestChapter = (try? c.decode(String.self, forKey: .latestChapter)) ?? ""
        bookUrl = (try? c.decode(String.self, forKey: .bookUrl)) ?? ""
        tocUrl = (try? c.decode(String.self, forKey: .tocUrl)) ?? ""
        origin = (try? c.decode(String.self, forKey: .origin)) ?? ""
        originName = (try? c.decode(String.self, forKey: .originName)) ?? ""
        durChapterIndex = (try? c.decode(Int.self, forKey: .durChapterIndex)) ?? 0
        durChapterPos = (try? c.decode(Int.self, forKey: .durChapterPos)) ?? 0
        durChapterTitle = (try? c.decode(String.self, forKey: .durChapterTitle)) ?? ""
        totalChapters = (try? c.decode(Int.self, forKey: .totalChapters)) ?? 0
        lastReadTime = (try? c.decode(Date.self, forKey: .lastReadTime)) ?? .distantPast
        addedTime = (try? c.decode(Date.self, forKey: .addedTime)) ?? Date()
        lastCheckTime = (try? c.decode(Date.self, forKey: .lastCheckTime)) ?? .distantPast
        newChapters = (try? c.decode(Int.self, forKey: .newChapters)) ?? 0
        group = (try? c.decode(String.self, forKey: .group)) ?? ""
        pinned = (try? c.decode(Bool.self, forKey: .pinned)) ?? false
        readSeconds = (try? c.decode(Int.self, forKey: .readSeconds)) ?? 0
        finished = (try? c.decode(Bool.self, forKey: .finished)) ?? false
        customCover = (try? c.decode(String.self, forKey: .customCover)) ?? ""
    }
}

struct Chapter: Codable, Hashable, Identifiable {
    var index: Int
    var title: String
    var url: String
    var isVolume: Bool = false
    var id: Int { index }
}

struct ReplaceRule: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String = ""
    var pattern: String = ""
    var replacement: String = ""
    var isRegex: Bool = false
    var enabled: Bool = true
    var scope: String = ""
}

struct Bookmark: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var bookId: String
    var bookName: String
    var chapterIndex: Int
    var chapterPos: Int
    var chapterTitle: String
    var text: String
    var note: String = ""
    var date: Date = Date()
}

struct ExploreKind: Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String?
}

// MARK: - Reader config

enum PageMode: String, Codable, CaseIterable, Identifiable {
    case curl = "仿真"
    case slide = "平移"
    case scroll = "滚动"
    case none = "无动画"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .curl: return "book.pages"
        case .slide: return "arrow.left.and.right.square"
        case .scroll: return "arrow.up.and.down.square"
        case .none: return "square.on.square"
        }
    }
}

struct ReaderTheme {
    let name: String
    let bg: UIColor
    let text: UIColor
    let isDark: Bool
    static let all: [ReaderTheme] = [
        ReaderTheme(name: "白纸", bg: UIColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1), text: UIColor(white: 0.13, alpha: 1), isDark: false),
        ReaderTheme(name: "羊皮纸", bg: UIColor(red: 0.96, green: 0.92, blue: 0.83, alpha: 1), text: UIColor(red: 0.27, green: 0.22, blue: 0.16, alpha: 1), isDark: false),
        ReaderTheme(name: "护眼", bg: UIColor(red: 0.80, green: 0.89, blue: 0.80, alpha: 1), text: UIColor(red: 0.12, green: 0.22, blue: 0.13, alpha: 1), isDark: false),
        ReaderTheme(name: "樱粉", bg: UIColor(red: 0.98, green: 0.90, blue: 0.91, alpha: 1), text: UIColor(red: 0.30, green: 0.17, blue: 0.20, alpha: 1), isDark: false),
        ReaderTheme(name: "天青", bg: UIColor(red: 0.87, green: 0.92, blue: 0.96, alpha: 1), text: UIColor(red: 0.13, green: 0.20, blue: 0.28, alpha: 1), isDark: false),
        ReaderTheme(name: "灰岩", bg: UIColor(red: 0.85, green: 0.85, blue: 0.84, alpha: 1), text: UIColor(white: 0.15, alpha: 1), isDark: false),
        ReaderTheme(name: "夜间", bg: UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1), text: UIColor(red: 0.62, green: 0.64, blue: 0.66, alpha: 1), isDark: true),
        ReaderTheme(name: "墨黑", bg: UIColor.black, text: UIColor(red: 0.52, green: 0.50, blue: 0.47, alpha: 1), isDark: true),
        ReaderTheme(name: "深林", bg: UIColor(red: 0.07, green: 0.14, blue: 0.11, alpha: 1), text: UIColor(red: 0.56, green: 0.66, blue: 0.58, alpha: 1), isDark: true),
    ]
}

struct ReaderFont: Identifiable {
    let id: String
    let name: String
    static let all: [ReaderFont] = [
        ReaderFont(id: "system", name: "苹方"),
        ReaderFont(id: "rounded", name: "圆体"),
        ReaderFont(id: "serif", name: "衬线"),
        ReaderFont(id: "song", name: "宋体"),
        ReaderFont(id: "kai", name: "楷体"),
        ReaderFont(id: "hei", name: "黑体"),
    ]

    static func uiFont(_ id: String, size: CGFloat, bold: Bool = false) -> UIFont {
        let weight: UIFont.Weight = bold ? .semibold : .regular
        switch id {
        case "rounded":
            let f = UIFont.systemFont(ofSize: size, weight: weight)
            if let d = f.fontDescriptor.withDesign(.rounded) { return UIFont(descriptor: d, size: size) }
            return f
        case "serif":
            let f = UIFont.systemFont(ofSize: size, weight: weight)
            if let d = f.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
            return f
        case "song":
            return UIFont(name: bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular", size: size) ?? UIFont(name: "Songti SC", size: size) ?? serifFallback(size, bold)
        case "kai":
            return UIFont(name: bold ? "STKaiti-SC-Bold" : "STKaiti-SC-Regular", size: size) ?? UIFont(name: "Kaiti SC", size: size) ?? serifFallback(size, bold)
        case "hei":
            return UIFont(name: bold ? "STHeitiSC-Medium" : "STHeitiSC-Light", size: size) ?? UIFont.systemFont(ofSize: size, weight: weight)
        default:
            return UIFont(name: bold ? "PingFangSC-Semibold" : "PingFangSC-Regular", size: size) ?? UIFont.systemFont(ofSize: size, weight: weight)
        }
    }

    private static func serifFallback(_ size: CGFloat, _ bold: Bool) -> UIFont {
        let f = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if let d = f.fontDescriptor.withDesign(.serif) { return UIFont(descriptor: d, size: size) }
        return f
    }
}

struct ReaderConfig: Codable, Equatable {
    var fontSize: Double = 19
    var lineSpacing: Double = 0.65
    var paragraphSpacing: Double = 0.85
    var letterSpacing: Double = 0.4
    var marginH: Double = 24
    var theme: Int = 1
    var font: String = "system"
    var pageMode: PageMode = .curl
    var convert: Int = 0
    var keepScreenOn: Bool = true
    var ttsRate: Double = 0.5
    var ttsVoice: String = ""
    var autoPageSeconds: Double = 12
    var boldText: Bool = false
    var justify: Bool = true
    var tapLeftNext: Bool = false
    var showFooter: Bool = true

    static let key = "reader.config.v1"
    static func load() -> ReaderConfig {
        if let d = UserDefaults.standard.data(forKey: key), let c = try? JSONDecoder().decode(ReaderConfig.self, from: d) { return c }
        return ReaderConfig()
    }
    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
    var themeValue: ReaderTheme { ReaderTheme.all[min(max(theme, 0), ReaderTheme.all.count - 1)] }

    init() {}
    init(from decoder: Decoder) throws {
        let d = ReaderConfig()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = (try? c.decode(Double.self, forKey: .fontSize)) ?? d.fontSize
        lineSpacing = (try? c.decode(Double.self, forKey: .lineSpacing)) ?? d.lineSpacing
        paragraphSpacing = (try? c.decode(Double.self, forKey: .paragraphSpacing)) ?? d.paragraphSpacing
        letterSpacing = (try? c.decode(Double.self, forKey: .letterSpacing)) ?? d.letterSpacing
        marginH = (try? c.decode(Double.self, forKey: .marginH)) ?? d.marginH
        theme = (try? c.decode(Int.self, forKey: .theme)) ?? d.theme
        font = (try? c.decode(String.self, forKey: .font)) ?? d.font
        pageMode = (try? c.decode(PageMode.self, forKey: .pageMode)) ?? d.pageMode
        convert = (try? c.decode(Int.self, forKey: .convert)) ?? d.convert
        keepScreenOn = (try? c.decode(Bool.self, forKey: .keepScreenOn)) ?? d.keepScreenOn
        ttsRate = (try? c.decode(Double.self, forKey: .ttsRate)) ?? d.ttsRate
        ttsVoice = (try? c.decode(String.self, forKey: .ttsVoice)) ?? d.ttsVoice
        autoPageSeconds = (try? c.decode(Double.self, forKey: .autoPageSeconds)) ?? d.autoPageSeconds
        boldText = (try? c.decode(Bool.self, forKey: .boldText)) ?? d.boldText
        justify = (try? c.decode(Bool.self, forKey: .justify)) ?? d.justify
        tapLeftNext = (try? c.decode(Bool.self, forKey: .tapLeftNext)) ?? d.tapLeftNext
        showFooter = (try? c.decode(Bool.self, forKey: .showFooter)) ?? d.showFooter
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { trimmed.isEmpty ? nil : self }
}

extension Substring {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
