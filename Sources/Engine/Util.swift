import Foundation

/// 时间工具（全部按北京时间处理日期分桶，与服务端 formatDateByTimezone 一致）
enum Tm {
    static let cst = TimeZone(identifier: "Asia/Shanghai")!
    private static let isoF: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()
    private static let dayF: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cst
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let fullF: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = cst
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    private static let lock = NSLock()

    static var nowMs: Double { Date().timeIntervalSince1970 * 1000 }
    static func iso(_ d: Date = Date()) -> String { lock.lock(); defer { lock.unlock() }; return isoF.string(from: d) }
    static func isoMs(_ ms: Double) -> String { iso(Date(timeIntervalSince1970: ms / 1000)) }
    static func day(_ d: Date = Date()) -> String { lock.lock(); defer { lock.unlock() }; return dayF.string(from: d) }
    static func dayOffset(_ days: Int) -> String { day(Date().addingTimeInterval(Double(days) * 86400)) }
    static func full(_ d: Date) -> String { lock.lock(); defer { lock.unlock() }; return fullF.string(from: d) }
    static func fromUnix(_ sec: Double) -> String { full(Date(timeIntervalSince1970: sec > 1e12 ? sec / 1000 : sec)) }
    static func dayDate(_ s: String) -> Date? { lock.lock(); defer { lock.unlock() }; return dayF.date(from: s) }
    static func hourCST(_ d: Date = Date()) -> Int {
        var c = Calendar(identifier: .gregorian); c.timeZone = cst
        return c.component(.hour, from: d)
    }

    /// 解析任意时间（ms），失败返回 0 —— 对应 new Date(raw).getTime()
    static func parseMs(_ raw: String) -> Double {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return 0 }
        if let d = parseRelativeCN(s) { return d.timeIntervalSince1970 * 1000 }
        if let d = DateParse.parse(s.replacingOccurrences(of: "/", with: "-")) { return d.timeIntervalSince1970 * 1000 }
        if let d = DateParse.parse(s) { return d.timeIntervalSince1970 * 1000 }
        return 0
    }
    static func parseMs(_ j: JSON) -> Double {
        if case .number(let d) = j { return d > 1e12 ? d : (d > 1e9 ? d * 1000 : 0) }
        return parseMs(j.s)
    }

    /// “3分钟前/2小时前/昨天 12:00/今天 08:00/刚刚/x天前”
    static func parseRelativeCN(_ s: String) -> Date? {
        let now = Date()
        if s == "刚刚" { return now }
        if let m = Rx.first("^(\\d+)\\s*秒前", s) { return now.addingTimeInterval(-Double(m[1])!) }
        if let m = Rx.first("^(\\d+)\\s*分钟前", s) { return now.addingTimeInterval(-Double(m[1])! * 60) }
        if let m = Rx.first("^(\\d+)\\s*小时前", s) { return now.addingTimeInterval(-Double(m[1])! * 3600) }
        if let m = Rx.first("^(\\d+)\\s*天前", s) { return now.addingTimeInterval(-Double(m[1])! * 86400) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = cst
        if let m = Rx.first("^(今天|昨天|前天)\\s*(\\d{1,2}):(\\d{2})", s) {
            let off = m[1] == "今天" ? 0 : (m[1] == "昨天" ? -1 : -2)
            var c = cal.dateComponents([.year, .month, .day], from: now.addingTimeInterval(Double(off) * 86400))
            c.hour = Int(m[2]); c.minute = Int(m[3])
            return cal.date(from: c)
        }
        if let m = Rx.first("^(\\d{1,2})月(\\d{1,2})日\\s*(\\d{1,2})?:?(\\d{2})?", s) {
            var c = cal.dateComponents([.year], from: now)
            c.month = Int(m[1]); c.day = Int(m[2]); c.hour = Int(m[3]) ?? 0; c.minute = Int(m[4]) ?? 0
            return cal.date(from: c)
        }
        if let m = Rx.first("^(\\d{1,2})-(\\d{1,2})$", s) {
            var c = cal.dateComponents([.year], from: now)
            c.month = Int(m[1]); c.day = Int(m[2])
            return cal.date(from: c)
        }
        if let m = Rx.first("^(\\d{4})年(\\d{1,2})月(\\d{1,2})日", s) {
            var c = DateComponents(); c.year = Int(m[1]); c.month = Int(m[2]); c.day = Int(m[3])
            return cal.date(from: c)
        }
        return nil
    }

    /// normalizePublishDate
    static func publishDate(_ created: JSON, fallback: String) -> String {
        let raw = created.s.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { return fallback }
        if let m = Rx.first("^(\\d{4}-\\d{2}-\\d{2})", raw) { return m[1] }
        let ms = parseMs(raw)
        if ms <= 0 { return fallback }
        return day(Date(timeIntervalSince1970: ms / 1000))
    }

    /// 把采集到的各种时间统一成 “yyyy-MM-dd HH:mm:ss”（北京时间），无法解析则原样
    static func normalizeCreated(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if Rx.test("^\\d{4}-\\d{2}-\\d{2}", s) && !s.contains("T") { return s }
        let ms = parseMs(s)
        return ms > 0 ? full(Date(timeIntervalSince1970: ms / 1000)) : s
    }
}

/// 正则工具
enum Rx {
    private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()
    static func re(_ p: String, _ opts: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = p + "#\(opts.rawValue)"
        lock.lock(); defer { lock.unlock() }
        if let r = cache[key] { return r }
        let r = try? NSRegularExpression(pattern: p, options: opts)
        if let r = r { cache[key] = r }
        return r
    }
    /// 所有匹配，每个匹配返回 [整体, 组1, 组2...]，缺失组为 ""
    static func all(_ p: String, _ s: String, _ opts: NSRegularExpression.Options = []) -> [[String]] {
        guard let r = re(p, opts) else { return [] }
        let ns = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in
                let rg = m.range(at: i)
                return rg.location == NSNotFound ? "" : ns.substring(with: rg)
            }
        }
    }
    static func first(_ p: String, _ s: String, _ opts: NSRegularExpression.Options = []) -> [String]? {
        guard let r = re(p, opts) else { return nil }
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let rg = m.range(at: i)
            return rg.location == NSNotFound ? "" : ns.substring(with: rg)
        }
    }
    static func test(_ p: String, _ s: String, _ opts: NSRegularExpression.Options = []) -> Bool {
        guard let r = re(p, opts) else { return false }
        return r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }
    static func replace(_ p: String, _ s: String, _ with: String, _ opts: NSRegularExpression.Options = []) -> String {
        guard let r = re(p, opts) else { return s }
        return r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: with)
    }
    static func split(_ p: String, _ s: String) -> [String] {
        guard let r = re(p) else { return [s] }
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in r.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}

extension String {
    func prefixStr(_ n: Int) -> String { n <= 0 ? "" : String(prefix(n)) }
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var stripTags: String { Fmt.stripHTML(self).trimmed }
    /// 字符数（与 JS length 近似）
    var len: Int { count }
}

/// 数值工具
enum Num {
    static func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
    static func stddev(_ a: [Double]) -> Double {
        if a.isEmpty { return 0 }
        let m = avg(a)
        return sqrt(avg(a.map { ($0 - m) * ($0 - m) }))
    }
    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { max(lo, min(hi, v)) }
    static func clampInt(_ v: JSON, _ lo: Int, _ hi: Int, _ fallback: Int) -> Int {
        let n: Int = v.double.map { $0.isFinite ? Int($0) : fallback } ?? fallback
        return max(lo, min(hi, n))
    }
    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    /// JS Math.round（.5 向上）
    static func jsRound(_ v: Double) -> Int { v.isFinite ? Int(floor(v + 0.5)) : 0 }
    static func percentile(_ nums: [Double], _ p: Double) -> Double {
        if nums.isEmpty { return 0 }
        let s = nums.sorted()
        let idx = Double(s.count - 1) * p
        let lo = Int(floor(idx)), hi = Int(ceil(idx))
        if lo == hi { return s[lo] }
        let w = idx - Double(lo)
        return s[lo] * (1 - w) + s[hi] * w
    }
    static func fmtEng(_ n: Double) -> String { n >= 10000 ? String(format: "%.1f万", n / 10000) : String(Int(n)) }
}

/// 结果条目常用取值
extension JSON {
    var engagement: Double { self["likes"].num + self["comments"].num + self["shares"].num }
    var textTC: String { self["title"].s + " " + self["content"].s }
    var platformName: String { self["platform"].str("其他") }
    var resultTs: Double {
        for k in ["created_time", "searched_at", "_firstSeenAt"] {
            let v = self[k]
            if v.truthy { return Tm.parseMs(v) }
        }
        return 0
    }
}

/// 情感桶（sentimentBucket）
func sentimentBucket(_ raw: String) -> String {
    let s = raw.lowercased()
    if s.isEmpty { return "neutral" }
    if s.contains("正面") || s.contains("positive") || s.contains("偏正") || s.contains("看好") || s.contains("利好") { return "positive" }
    if s.contains("负面") || s.contains("negative") || s.contains("偏负") || s.contains("中偏负") || s.contains("利空") || s.contains("争议") { return "negative" }
    return "neutral"
}
func classifyBucket(_ r: JSON) -> String { sentimentBucket(r["sentiment"].truthy ? r["sentiment"].s : r["msg_type"].s) }

/// 简易 base64 slug（与服务端 slugify 一致）
func slugify(_ str: String) -> String {
    var english = str.lowercased().map { c -> Character in
        (c.isASCII && (c.isLetter || c.isNumber)) ? c : "-"
    }.reduce("") { $0 + String($1) }
    english = Rx.replace("-+", english, "-")
    english = Rx.replace("^-|-$", english, "")
    if !english.isEmpty { return english }
    let b64 = Data(str.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "").replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "=", with: "")
    return String(b64.prefix(20))
}

/// 稳定哈希（替代 python hash(link) & 0xFFFFFFFF）
func stableHash(_ s: String) -> String {
    var h: UInt32 = 2166136261
    for b in s.utf8 { h ^= UInt32(b); h = h &* 16777619 }
    return String(h)
}
