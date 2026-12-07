import Foundation

/// A small JSONPath implementation covering what book sources use:
/// $.a.b, $['a'], [0], [-1], [*], .*, ..key, [0,2], [1:3], [?(@.k)], [?(@.k == 'v')]
enum JSONPath {
    enum Token {
        case key(String)
        case keys([String])
        case index([Int])
        case slice(Int?, Int?)
        case wildcard
        case recursive(String?)
        case filter(String)
    }

    static func tokenize(_ path: String) -> [Token] {
        var p = path.trimmed
        if p.lowercased().hasPrefix("@json:") { p = String(p.dropFirst(6)) }
        if p.hasPrefix("$") { p.removeFirst() }
        let chars = Array(p)
        var i = 0
        var tokens: [Token] = []
        func readName() -> String {
            var s = ""
            while i < chars.count, chars[i] != ".", chars[i] != "[" { s.append(chars[i]); i += 1 }
            return s
        }
        while i < chars.count {
            let c = chars[i]
            if c == "." {
                if i + 1 < chars.count, chars[i + 1] == "." {
                    i += 2
                    if i < chars.count, chars[i] == "*" { i += 1; tokens.append(.recursive(nil)); continue }
                    if i < chars.count, chars[i] == "[" { tokens.append(.recursive(nil)); continue }
                    let n = readName()
                    tokens.append(.recursive(n))
                    continue
                }
                i += 1
                if i < chars.count, chars[i] == "*" { i += 1; tokens.append(.wildcard); continue }
                let n = readName()
                if !n.isEmpty { tokens.append(.key(n)) }
            } else if c == "[" {
                var depth = 0
                var s = ""
                i += 1
                var quote: Character? = nil
                while i < chars.count {
                    let ch = chars[i]
                    if let q = quote { if ch == q { quote = nil }; s.append(ch); i += 1; continue }
                    if ch == "'" || ch == "\"" { quote = ch; s.append(ch); i += 1; continue }
                    if ch == "[" || ch == "(" { depth += 1 }
                    if ch == ")" { depth -= 1 }
                    if ch == "]" && depth <= 0 { break }
                    s.append(ch); i += 1
                }
                i += 1
                let t = s.trimmed
                if t == "*" { tokens.append(.wildcard) }
                else if t.hasPrefix("?") { tokens.append(.filter(t)) }
                else if t.hasPrefix("'") || t.hasPrefix("\"") {
                    let parts = t.split(separator: ",").map { $0.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
                    tokens.append(parts.count == 1 ? .key(parts[0]) : .keys(parts))
                } else if t.contains(":") {
                    let ps = t.split(separator: ":", omittingEmptySubsequences: false).map { String($0).trimmed }
                    tokens.append(.slice(ps.count > 0 ? Int(ps[0]) : nil, ps.count > 1 ? Int(ps[1]) : nil))
                } else {
                    let nums = t.split(separator: ",").compactMap { Int($0.trimmed) }
                    if nums.isEmpty { tokens.append(.key(t)) } else { tokens.append(.index(nums)) }
                }
            } else {
                let n = readName()
                if n == "*" { tokens.append(.wildcard) } else if !n.isEmpty { tokens.append(.key(n)) }
            }
        }
        return tokens
    }

    static func query(_ root: Any, _ path: String) -> [Any] {
        var cur: [Any] = [root]
        for t in tokenize(path) {
            var next: [Any] = []
            for v in cur {
                switch t {
                case .key(let k):
                    if let d = v as? [String: Any], let x = d[k], !(x is NSNull) { next.append(x) }
                    else if let a = v as? [Any] {
                        for e in a { if let d = e as? [String: Any], let x = d[k], !(x is NSNull) { next.append(x) } }
                    }
                case .keys(let ks):
                    if let d = v as? [String: Any] { for k in ks { if let x = d[k] { next.append(x) } } }
                case .index(let idx):
                    if let a = v as? [Any] {
                        for i in idx { let j = i < 0 ? a.count + i : i; if j >= 0 && j < a.count { next.append(a[j]) } }
                    }
                case .slice(let s, let e):
                    if let a = v as? [Any] {
                        var st = s ?? 0; var en = e ?? a.count
                        if st < 0 { st += a.count }; if en < 0 { en += a.count }
                        st = max(0, min(st, a.count)); en = max(st, min(en, a.count))
                        next.append(contentsOf: a[st..<en])
                    }
                case .wildcard:
                    if let a = v as? [Any] { next.append(contentsOf: a) }
                    else if let d = v as? [String: Any] { next.append(contentsOf: d.values) }
                case .recursive(let k):
                    collect(v, key: k, into: &next)
                case .filter(let f):
                    if let a = v as? [Any] { next.append(contentsOf: a.filter { match($0, f) }) }
                }
            }
            cur = next
        }
        return cur
    }

    private static func collect(_ v: Any, key: String?, into out: inout [Any]) {
        if let d = v as? [String: Any] {
            if let k = key { if let x = d[k] { out.append(x) } } else { out.append(contentsOf: d.values) }
            for (_, x) in d { collect(x, key: key, into: &out) }
        } else if let a = v as? [Any] {
            if key == nil { out.append(contentsOf: a) }
            for x in a { collect(x, key: key, into: &out) }
        }
    }

    private static func match(_ v: Any, _ filter: String) -> Bool {
        var f = filter.trimmed
        if f.hasPrefix("?") { f.removeFirst() }
        f = f.trimmed
        if f.hasPrefix("(") && f.hasSuffix(")") { f = String(f.dropFirst().dropLast()).trimmed }
        for op in ["==", "!=", ">=", "<=", ">", "<"] {
            if let r = f.range(of: op) {
                let lhs = String(f[..<r.lowerBound]).trimmed
                let rhs = String(f[r.upperBound...]).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                let lv = stringValue(query(v, lhs.replacingOccurrences(of: "@", with: "$", options: .anchored)))
                switch op {
                case "==": return lv == rhs
                case "!=": return lv != rhs
                default:
                    guard let a = Double(lv), let b = Double(rhs) else { return false }
                    switch op { case ">=": return a >= b; case "<=": return a <= b; case ">": return a > b; default: return a < b }
                }
            }
        }
        return !query(v, f.replacingOccurrences(of: "@", with: "$", options: .anchored)).isEmpty
    }

    static func stringValue(_ results: [Any]) -> String {
        results.map { stringify($0) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func stringify(_ v: Any) -> String {
        if let s = v as? String { return s }
        if v is NSNull { return "" }
        if let n = v as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if n.doubleValue == n.doubleValue.rounded(), abs(n.doubleValue) < 1e15 { return String(Int64(n.doubleValue)) }
            return n.stringValue
        }
        if let a = v as? [Any], a.allSatisfy({ $0 is String || $0 is NSNumber }) {
            return a.map { stringify($0) }.joined(separator: "\n")
        }
        if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v), let s = String(data: d, encoding: .utf8) { return s }
        return "\(v)"
    }

    static func parse(_ s: String) -> Any? {
        let t = s.trimmed
        guard t.hasPrefix("{") || t.hasPrefix("[") else { return nil }
        guard let d = t.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }
}
