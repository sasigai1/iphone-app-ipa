import Foundation

/// 动态 JSON：后端字段较多且会演进，用宽松解析保证不因单个字段缺失而崩溃
enum JSON: Decodable, Hashable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let d = try? c.decode(Double.self) { self = .number(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let a = try? c.decode([JSON].self) { self = .array(a); return }
        if let o = try? c.decode([String: JSON].self) { self = .object(o); return }
        self = .null
    }

    static func parse(_ data: Data) -> JSON {
        if data.isEmpty { return .null }
        if let o = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) { return JSON.from(o) }
        if let s = String(data: data, encoding: .utf8) { return .string(s) }
        return .null
    }

    static func from(_ any: Any?) -> JSON {
        guard let any = any else { return .null }
        switch any {
        case let j as JSON: return j
        case is NSNull: return .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let b as Bool: return .bool(b)
        case let i as Int: return .number(Double(i))
        case let d as Double: return .number(d)
        case let s as String: return .string(s)
        case let s as Substring: return .string(String(s))
        case let a as [Any]: return .array(a.map { JSON.from($0) })
        case let a as [JSON]: return .array(a)
        case let o as [String: Any]: return .object(o.mapValues { JSON.from($0) })
        case let o as [String: JSON]: return .object(o)
        case let d as Date: return .string(Tm.iso(d))
        default: return .string("\(any)")
        }
    }

    func data(pretty: Bool = false) -> Data {
        let a = any
        if JSONSerialization.isValidJSONObject(a), let d = try? JSONSerialization.data(withJSONObject: a, options: pretty ? [.prettyPrinted, .sortedKeys] : []) { return d }
        // 顶层标量：包一层数组再去掉方括号（避免 ObjC 异常）
        let wrapped: [Any] = [a]
        if JSONSerialization.isValidJSONObject(wrapped), let d = try? JSONSerialization.data(withJSONObject: wrapped, options: []), d.count >= 2 {
            return d.subdata(in: 1..<(d.count - 1))
        }
        return Data("null".utf8)
    }

    subscript(key: String) -> JSON {
        get {
            if case .object(let o) = self { return o[key] ?? .null }
            return .null
        }
        set {
            var o: [String: JSON]
            if case .object(let cur) = self { o = cur } else { o = [:] }
            o[key] = newValue
            self = .object(o)
        }
    }

    subscript(index: Int) -> JSON {
        get {
            if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
            return .null
        }
        set {
            if case .array(var a) = self, index >= 0, index < a.count { a[index] = newValue; self = .array(a) }
        }
    }

    mutating func append(_ v: JSON) {
        if case .array(var a) = self { a.append(v); self = .array(a) } else { self = .array([v]) }
    }

    mutating func remove(_ key: String) {
        if case .object(var o) = self { o.removeValue(forKey: key); self = .object(o) }
    }

    var count: Int {
        switch self {
        case .array(let a): return a.count
        case .object(let o): return o.count
        default: return 0
        }
    }

    var isNull: Bool { if case .null = self { return true }; return false }

    var exists: Bool {
        switch self {
        case .null: return false
        case .string(let s): return !s.isEmpty
        case .array(let a): return !a.isEmpty
        case .object(let o): return !o.isEmpty
        default: return true
        }
    }

    var string: String? {
        switch self {
        case .string(let s): return s
        case .number(let d):
            if d == d.rounded() && abs(d) < 1e15 { return String(Int64(d)) }
            return String(d)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    /// 非空字符串，否则返回默认
    func str(_ fallback: String = "") -> String {
        if let s = string, !s.isEmpty { return s }
        return fallback
    }

    var double: Double? {
        switch self {
        case .number(let d): return d
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespaces)
            if let d = Double(t) { return d }
            // 支持 "1.2万" / "3k"
            if t.hasSuffix("万"), let d = Double(t.dropLast()) { return d * 10000 }
            if t.hasSuffix("w") || t.hasSuffix("W"), let d = Double(t.dropLast()) { return d * 10000 }
            if t.hasSuffix("k") || t.hasSuffix("K"), let d = Double(t.dropLast()) { return d * 1000 }
            if t.hasSuffix("%"), let d = Double(t.dropLast()) { return d }
            return nil
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }

    var num: Double { double ?? 0 }
    var int: Int { Int(num) }

    var bool: Bool {
        switch self {
        case .bool(let b): return b
        case .number(let d): return d != 0
        case .string(let s): return s == "true" || s == "1"
        default: return false
        }
    }

    var array: [JSON] {
        if case .array(let a) = self { return a }
        return []
    }

    var object: [String: JSON] {
        if case .object(let o) = self { return o }
        return [:]
    }

    var isObject: Bool { if case .object = self { return true }; return false }
    var isArray: Bool { if case .array = self { return true }; return false }

    var strings: [String] { array.compactMap { $0.string } }

    /// 对象按数值降序的键值
    var sortedNumericPairs: [(String, Double)] {
        object.map { ($0.key, $0.value.num) }.sorted { $0.1 > $1.1 }
    }

    var date: Date? {
        switch self {
        case .number(let d):
            if d > 1e12 { return Date(timeIntervalSince1970: d / 1000) }
            if d > 1e9 { return Date(timeIntervalSince1970: d) }
            return nil
        case .string(let s): return DateParse.parse(s)
        default: return nil
        }
    }

    /// 转成 Foundation 对象（用于回传给接口）
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d):
            if !d.isFinite { return NSNull() }
            if d == d.rounded() && abs(d) < 9e15 { return Int64(d) }
            return d
        case .string(let s): return s
        case .array(let a): return a.map { $0.any }
        case .object(let o): return o.mapValues { $0.any }
        }
    }

    var pretty: String {
        guard JSONSerialization.isValidJSONObject(any) else { return string ?? "" }
        if let d = try? JSONSerialization.data(withJSONObject: any, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) { return s }
        return ""
    }
}

enum DateParse {
    private static let iso1: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso2: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let patterns: [String] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd", "EEE MMM dd HH:mm:ss Z yyyy", "EEE yyyy-MM-dd h:mm a"
    ]
    private static let formatters: [DateFormatter] = patterns.map { p in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = p
        return f
    }

    static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if let d = Double(s) {
            if d > 1e12 { return Date(timeIntervalSince1970: d / 1000) }
            if d > 1e9 { return Date(timeIntervalSince1970: d) }
        }
        if let d = iso1.date(from: s) { return d }
        if let d = iso2.date(from: s) { return d }
        var t = s
        if let r = t.range(of: " CST") { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: " (UTC") { t = String(t[..<r.lowerBound]) }
        for f in formatters {
            if let d = f.date(from: t) { return d }
        }
        return nil
    }
}

enum Fmt {
    private static let md: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "MM-dd HH:mm"; return f
    }()
    private static let ymd: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static let hm: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "HH:mm"; return f
    }()
    private static let full: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    static func day(_ d: Date) -> String { ymd.string(from: d) }
    static func hourMin(_ d: Date) -> String { hm.string(from: d) }
    static func fullTime(_ d: Date) -> String { full.string(from: d) }
    static func monthDay(_ d: Date) -> String { md.string(from: d) }

    static func relative(_ d: Date?) -> String {
        guard let d = d else { return "—" }
        let s = Date().timeIntervalSince(d)
        if s < 0 {
            let f = -s
            if f < 60 { return "即将" }
            if f < 3600 { return "\(Int(f / 60))分钟后" }
            if f < 86400 { return "\(Int(f / 3600))小时后" }
            return md.string(from: d)
        }
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(Int(s / 60))分钟前" }
        if s < 86400 { return "\(Int(s / 3600))小时前" }
        if s < 86400 * 7 { return "\(Int(s / 86400))天前" }
        return md.string(from: d)
    }

    static func time(_ j: JSON) -> String {
        if let d = j.date { return relative(d) }
        return j.str("—")
    }

    static func number(_ v: Double) -> String {
        if v >= 100_000_000 { return String(format: "%.1f亿", v / 100_000_000) }
        if v >= 10_000 { return String(format: "%.1f万", v / 10_000) }
        if v == v.rounded() { return String(Int(v)) }
        return String(format: "%.1f", v)
    }

    static func number(_ j: JSON) -> String { number(j.num) }

    static func bytes(_ b: Double) -> String {
        if b >= 1_073_741_824 { return String(format: "%.1f GB", b / 1_073_741_824) }
        if b >= 1_048_576 { return String(format: "%.1f MB", b / 1_048_576) }
        if b >= 1024 { return String(format: "%.1f KB", b / 1024) }
        return "\(Int(b)) B"
    }

    static func duration(ms: Double) -> String {
        let s = Int(ms / 1000)
        if s < 60 { return "\(s)秒" }
        return "\(s / 60)分\(s % 60)秒"
    }

    static func stripHTML(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: "&nbsp;", with: " ")
        out = out.replacingOccurrences(of: "&amp;", with: "&")
        out = out.replacingOccurrences(of: "&lt;", with: "<")
        out = out.replacingOccurrences(of: "&gt;", with: ">")
        out = out.replacingOccurrences(of: "&quot;", with: "\"")
        return out
    }
}


extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        var o: [String: JSON] = [:]
        for (k, v) in elements { o[k] = v }
        self = .object(o)
    }
    init(nilLiteral: ()) { self = .null }
}

extension JSON {
    init(_ s: String) { self = .string(s) }
    init(_ s: String?) { if let s = s { self = .string(s) } else { self = .null } }
    init(_ d: Double) { self = d.isFinite ? .number(d) : .null }
    init(_ i: Int) { self = .number(Double(i)) }
    init(_ b: Bool) { self = .bool(b) }
    init(_ a: [JSON]) { self = .array(a) }
    init(_ a: [String]) { self = .array(a.map { .string($0) }) }
    init(_ o: [String: JSON]) { self = .object(o) }
    init(_ o: [String: Int]) { self = .object(o.mapValues { .number(Double($0)) }) }
    init(_ o: [String: Double]) { self = .object(o.mapValues { .number($0) }) }
    /// JS 风格的真值判断
    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let b): return b
        case .number(let d): return d != 0 && !d.isNaN
        case .string(let s): return !s.isEmpty
        default: return true
        }
    }
    /// 字符串化（JS String(x)）
    var s: String { string ?? "" }
    func or(_ other: JSON) -> JSON { truthy ? self : other }
    /// JS parseInt 风格（支持“万”）
    var i: Int { let d = double ?? 0; return d.isFinite ? Int(d) : 0 }
}
