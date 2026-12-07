import Foundation
import SwiftSoup
import Kanna
import JavaScriptCore
import CryptoKit

// MARK: - Context

final class RuleContext {
    var baseUrl: String
    var source: BookSource?
    var key: String = ""
    var page: Int = 1
    var variables: [String: String] = [:]
    init(baseUrl: String, source: BookSource?) {
        self.baseUrl = baseUrl
        self.source = source
    }
}

enum RNode {
    case soup(Element)
    case json(Any)
    case html(String)
    case text(String)
}

// MARK: - Rule analyzer (Legado rule syntax subset)

final class AnalyzeRule {
    let ctx: RuleContext
    private var cachedHTML: String?
    private var cachedDoc: Document?
    private var cachedJSONText: String?
    private var cachedJSON: Any?

    init(ctx: RuleContext) { self.ctx = ctx }

    enum Mode { case css, json, xpath, jsoup, regex }

    // MARK: public API

    func elements(_ rule: String, _ content: Any) -> [RNode] {
        let r = rule.trimmed
        if r.isEmpty { return [] }
        let segs = splitJS(r)
        if segs.count == 1 && !segs[0].js { return elementsRaw(r, content) }
        var cur: Any = content
        for (i, seg) in segs.enumerated() {
            let last = i == segs.count - 1
            if seg.js {
                cur = JSBridge.eval(seg.text, result: jsValue(cur), ctx: ctx, analyzer: self) ?? ""
            } else if last {
                return elementsRaw(seg.text, wrap(cur))
            } else {
                cur = stringsRaw(seg.text, wrap(cur)).joined(separator: "\n")
            }
        }
        if let a = cur as? [Any] { return a.map { wrapNode($0) } }
        if let s = cur as? String {
            if let j = JSONPath.parse(s) {
                if let a = j as? [Any] { return a.map { wrapNode($0) } }
                return [.json(j)]
            }
            return s.isEmpty ? [] : [.html(s)]
        }
        if let d = cur as? [String: Any] { return [.json(d)] }
        return []
    }

    func string(_ rule: String, _ content: Any) -> String {
        strings(rule, content).joined(separator: "\n")
    }

    func strings(_ rule: String, _ content: Any) -> [String] {
        let r = rule.trimmed
        if r.isEmpty { return [] }
        let segs = splitJS(r)
        if segs.count == 1 && !segs[0].js { return stringsRaw(r, content) }
        var cur: Any = content
        for seg in segs {
            if seg.js {
                cur = JSBridge.eval(seg.text, result: jsValue(cur), ctx: ctx, analyzer: self) ?? ""
            } else {
                cur = stringsRaw(seg.text, wrap(cur)).joined(separator: "\n")
            }
        }
        if let a = cur as? [Any] { return a.map { JSONPath.stringify($0) } }
        let s = JSONPath.stringify(cur)
        return s.isEmpty ? [] : [s]
    }

    // MARK: helpers for content conversion

    private func wrap(_ v: Any) -> Any {
        if v is String || v is RNode { return v }
        return RNode.json(v)
    }

    private func wrapNode(_ v: Any) -> RNode {
        if let s = v as? String {
            if let j = JSONPath.parse(s) { return .json(j) }
            return .html(s)
        }
        return .json(v)
    }

    func jsValue(_ content: Any) -> Any {
        if let s = content as? String { return s }
        if let n = content as? RNode {
            switch n {
            case .soup(let e): return (try? e.outerHtml()) ?? ""
            case .json(let j): return j
            case .html(let h): return h
            case .text(let t): return t
            }
        }
        return content
    }

    func htmlOf(_ content: Any) -> String {
        let v = jsValue(content)
        if let s = v as? String { return s }
        return JSONPath.stringify(v)
    }

    private func parseDoc(_ html: String) -> Document? {
        if let c = cachedHTML, let d = cachedDoc, c == html { return d }
        let d = try? SwiftSoup.parse(html, ctx.baseUrl)
        cachedHTML = html; cachedDoc = d
        return d
    }

    func soupOf(_ content: Any) -> Element? {
        if let s = content as? String { return parseDoc(s) }
        if let n = content as? RNode {
            switch n {
            case .soup(let e): return e
            case .json(let j): return try? SwiftSoup.parse(JSONPath.stringify(j), ctx.baseUrl)
            case .html(let h): return parseDoc(h)
            case .text(let t): return try? SwiftSoup.parse(t, ctx.baseUrl)
            }
        }
        return nil
    }

    func jsonOf(_ content: Any) -> Any? {
        var text: String? = nil
        if let s = content as? String { text = s }
        if let n = content as? RNode {
            switch n {
            case .json(let j): return j
            case .html(let h): text = h
            case .text(let t): text = t
            case .soup(let e): text = try? e.text()
            }
        }
        guard let t = text else { return nil }
        if let c = cachedJSONText, c == t { return cachedJSON }
        let j = JSONPath.parse(t)
        cachedJSONText = t; cachedJSON = j
        return j
    }

    private func isJSONContent(_ content: Any) -> Bool {
        if let n = content as? RNode {
            switch n {
            case .json: return true
            case .soup: return false
            case .html(let h): return firstChar(h) == "{" || firstChar(h) == "["
            case .text(let t): return firstChar(t) == "{" || firstChar(t) == "["
            }
        }
        if let s = content as? String { let f = firstChar(s); return f == "{" || f == "[" }
        return false
    }

    private func firstChar(_ s: String) -> Character? {
        s.first(where: { !$0.isWhitespace })
    }

    private func detectMode(_ r: inout String, _ content: Any) -> Mode {
        let l = r.lowercased()
        if l.hasPrefix("@css:") { r = String(r.dropFirst(5)); return .css }
        if l.hasPrefix("@json:") { r = String(r.dropFirst(6)); return .json }
        if l.hasPrefix("@xpath:") { r = String(r.dropFirst(7)); return .xpath }
        if r.hasPrefix("@@") { r = String(r.dropFirst(2)); return .jsoup }
        if r.hasPrefix("$.") || r.hasPrefix("$[") || r == "$" { return .json }
        if r.hasPrefix("/") || r.hasPrefix("./") { return .xpath }
        if r.hasPrefix(":") { r = String(r.dropFirst()); return .regex }
        if isJSONContent(content) { return .json }
        return .jsoup
    }

    // MARK: JS split

    struct Seg { let js: Bool; let text: String }

    func splitJS(_ rule: String) -> [Seg] {
        var segs: [Seg] = []
        var rest = rule
        while let s = rest.range(of: "<js>", options: .caseInsensitive) {
            let before = String(rest[..<s.lowerBound]).trimmed
            if !before.isEmpty { segs.append(Seg(js: false, text: before)) }
            if let e = rest.range(of: "</js>", options: .caseInsensitive, range: s.upperBound..<rest.endIndex) {
                segs.append(Seg(js: true, text: String(rest[s.upperBound..<e.lowerBound])))
                rest = String(rest[e.upperBound...])
            } else {
                segs.append(Seg(js: true, text: String(rest[s.upperBound...])))
                rest = ""
            }
        }
        if let r = rest.range(of: "@js:", options: .caseInsensitive) {
            let before = String(rest[..<r.lowerBound]).trimmed
            if !before.isEmpty { segs.append(Seg(js: false, text: before)) }
            segs.append(Seg(js: true, text: String(rest[r.upperBound...])))
        } else if !rest.trimmed.isEmpty {
            segs.append(Seg(js: false, text: rest.trimmed))
        }
        if segs.isEmpty { segs.append(Seg(js: false, text: rule)) }
        return segs
    }

    // MARK: pre-processing

    private func preprocess(_ rule: String) -> String {
        var r = rule
        if r.contains("@put:") {
            r = r.replacingOccurrences(of: "@put:\\{[^}]*\\}", with: "", options: .regularExpression)
        }
        if r.contains("@get:") {
            let re = try? NSRegularExpression(pattern: "@get:\\{([^}]*)\\}")
            let ns = r as NSString
            var out = r
            for m in (re?.matches(in: r, range: NSRange(location: 0, length: ns.length)) ?? []).reversed() {
                let k = ns.substring(with: m.range(at: 1))
                out = (out as NSString).replacingCharacters(in: m.range, with: ctx.variables[k] ?? "")
            }
            r = out
        }
        return r
    }

    private func applyTemplates(_ rule: String, _ content: Any) -> String {
        var out = rule
        if let re = try? NSRegularExpression(pattern: "\\{\\{([\\s\\S]*?)\\}\\}") {
            let ns = out as NSString
            for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = (out as NSString).substring(with: m.range(at: 1)).trimmed
                let v: String
                if inner.hasPrefix("@") || inner.hasPrefix("$.") || inner.hasPrefix("//") {
                    v = string(inner, content)
                } else {
                    v = JSONPath.stringify(JSBridge.eval(inner, result: jsValue(content), ctx: ctx, analyzer: self) ?? "")
                }
                out = (out as NSString).replacingCharacters(in: m.range, with: v)
            }
        }
        return out
    }

    private func applyInlineJSON(_ rule: String, _ content: Any) -> String {
        guard let re = try? NSRegularExpression(pattern: "\\{(\\$[.\\[][^{}]*)\\}") else { return rule }
        var out = rule
        for m in re.matches(in: rule, range: NSRange(location: 0, length: (rule as NSString).length)).reversed() {
            let path = (rule as NSString).substring(with: m.range(at: 1))
            let v = jsonOf(content).map { JSONPath.stringValue(JSONPath.query($0, path)) } ?? ""
            out = (out as NSString).replacingCharacters(in: m.range, with: v)
        }
        return out
    }

    struct Replace { let regex: String; let repl: String; let firstOnly: Bool }

    func splitReplace(_ rule: String) -> (String, Replace?) {
        guard let r = rule.range(of: "##") else { return (rule, nil) }
        let core = String(rule[..<r.lowerBound])
        var rest = String(rule[r.upperBound...])
        var first = false
        if rest.hasSuffix("###") { first = true; rest.removeLast(3) }
        let pieces = rest.components(separatedBy: "##")
        return (core, Replace(regex: pieces[0], repl: pieces.count > 1 ? pieces[1] : "", firstOnly: first))
    }

    static func applyReplace(_ s: String, _ rep: Replace) -> String {
        guard !rep.regex.isEmpty, let re = try? NSRegularExpression(pattern: rep.regex, options: []) else { return s }
        let ns = s as NSString
        if rep.firstOnly {
            guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return "" }
            let matched = ns.substring(with: m.range)
            return re.stringByReplacingMatches(in: matched, range: NSRange(location: 0, length: (matched as NSString).length), withTemplate: rep.repl)
        }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: rep.repl)
    }

    private func splitOps(_ rule: String) -> ([String], String?) {
        for op in ["&&", "||", "%%"] {
            if rule.contains(op) {
                return (rule.components(separatedBy: op).map { $0.trimmed }.filter { !$0.isEmpty }, op)
            }
        }
        return ([rule], nil)
    }

    // MARK: strings

    func stringsRaw(_ rule: String, _ content: Any) -> [String] {
        var r = preprocess(rule.trimmed)
        if r.isEmpty { return [] }
        if r.contains("{{") && r.contains("}}") {
            let (core, rep) = splitReplace(r)
            var v = applyTemplates(core, content)
            if let rep = rep { v = AnalyzeRule.applyReplace(v, rep) }
            return [v]
        }
        if !r.hasPrefix("$") && !r.hasPrefix("@json") && r.contains("{$") {
            let (core, rep) = splitReplace(r)
            var v = applyInlineJSON(core, content)
            if let rep = rep { v = AnalyzeRule.applyReplace(v, rep) }
            return [v]
        }
        let (core, rep) = splitReplace(r)
        r = core
        var results: [String]
        let (parts, op) = splitOps(r)
        if parts.count > 1 {
            let lists = parts.map { singleStrings($0, content) }
            switch op {
            case "||": results = lists.first(where: { !$0.joined().trimmed.isEmpty }) ?? []
            case "%%":
                results = []
                let maxN = lists.map { $0.count }.max() ?? 0
                for i in 0..<maxN { for l in lists where i < l.count { results.append(l[i]) } }
            default: results = lists.flatMap { $0 }
            }
        } else if r.isEmpty {
            results = [htmlOf(content)]
        } else {
            results = singleStrings(r, content)
        }
        if let rep = rep { results = results.map { AnalyzeRule.applyReplace($0, rep) } }
        return results
    }

    private func singleStrings(_ rule: String, _ content: Any) -> [String] {
        var r = rule
        // $1 style group reference for regex lists
        if r.hasPrefix("$"), let n = Int(r.dropFirst()), let node = content as? RNode, case .json(let j) = node, let arr = j as? [String] {
            return n < arr.count ? [arr[n]] : []
        }
        let mode = detectMode(&r, content)
        switch mode {
        case .json:
            guard let j = jsonOf(content) else { return jsoupStrings(r, content) }
            return JSONPath.query(j, r).map { JSONPath.stringify($0) }.filter { !$0.isEmpty }
        case .xpath:
            return xpathStrings(r, content)
        case .css:
            guard let el = soupOf(content) else { return [] }
            var sel = r
            var attr = "text"
            if let at = r.lastIndex(of: "@") {
                sel = String(r[..<at]).trimmed
                attr = String(r[r.index(after: at)...]).trimmed
            }
            let els: [Element] = sel.isEmpty ? [el] : ((try? el.select(sel).array()) ?? [])
            return els.map { attrOf($0, attr) }.filter { !$0.isEmpty }
        case .regex:
            let html = htmlOf(content)
            guard let re = try? NSRegularExpression(pattern: r, options: [.dotMatchesLineSeparators]) else { return [] }
            return re.matches(in: html, range: NSRange(location: 0, length: (html as NSString).length)).map { (html as NSString).substring(with: $0.range) }
        case .jsoup:
            return jsoupStrings(r, content)
        }
    }

    private func jsoupStrings(_ rule: String, _ content: Any) -> [String] {
        guard let root = soupOf(content) else { return [] }
        var steps = rule.components(separatedBy: "@").map { $0.trimmed }.filter { !$0.isEmpty }
        guard let attr = steps.popLast() else { return [] }
        var els: [Element] = [root]
        for s in steps { els = els.flatMap { selectStep(s, $0) } }
        return els.map { attrOf($0, attr) }.filter { !$0.isEmpty }
    }

    func attrOf(_ el: Element, _ attr: String) -> String {
        switch attr {
        case "text": return (try? el.text()) ?? ""
        case "textNodes":
            return el.textNodes().map { $0.text().trimmed }.filter { !$0.isEmpty }.joined(separator: "\n")
        case "ownText": return el.ownText()
        case "html":
            _ = try? el.select("script, style").remove()
            return (try? el.html()) ?? ""
        case "all": return (try? el.outerHtml()) ?? ""
        default: return (try? el.attr(attr)) ?? ""
        }
    }

    private func xpathStrings(_ rule: String, _ content: Any) -> [String] {
        let html = htmlOf(content)
        guard let doc = try? Kanna.HTML(html: html, encoding: .utf8) else { return [] }
        var out: [String] = []
        for node in doc.xpath(rule) {
            let t = node.text ?? ""
            if !t.trimmed.isEmpty { out.append(t) }
        }
        return out
    }

    // MARK: elements

    func elementsRaw(_ rule: String, _ content: Any) -> [RNode] {
        let r = preprocess(rule.trimmed)
        if r.isEmpty { return [] }
        let (parts, op) = splitOps(r)
        if parts.count > 1 {
            let lists = parts.map { singleElements($0, content) }
            switch op {
            case "||": return lists.first(where: { !$0.isEmpty }) ?? []
            case "%%":
                var out: [RNode] = []
                let maxN = lists.map { $0.count }.max() ?? 0
                for i in 0..<maxN { for l in lists where i < l.count { out.append(l[i]) } }
                return out
            default: return lists.flatMap { $0 }
            }
        }
        return singleElements(r, content)
    }

    private func singleElements(_ rule: String, _ content: Any) -> [RNode] {
        var r = rule
        let mode = detectMode(&r, content)
        switch mode {
        case .json:
            guard let j = jsonOf(content) else { return [] }
            let res = JSONPath.query(j, r)
            if res.count == 1, let a = res[0] as? [Any] { return a.map { .json($0) } }
            return res.map { .json($0) }
        case .xpath:
            let html = htmlOf(content)
            guard let doc = try? Kanna.HTML(html: html, encoding: .utf8) else { return [] }
            var out: [RNode] = []
            for node in doc.xpath(r) {
                if let h = node.toHTML, h.contains("<") { out.append(.html(h)) } else { out.append(.text(node.text ?? "")) }
            }
            return out
        case .css:
            guard let el = soupOf(content) else { return [] }
            return ((try? el.select(r).array()) ?? []).map { .soup($0) }
        case .regex:
            let html = htmlOf(content)
            guard let re = try? NSRegularExpression(pattern: r, options: [.dotMatchesLineSeparators]) else { return [] }
            let ns = html as NSString
            return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { m in
                var groups: [String] = []
                for i in 0..<m.numberOfRanges {
                    let rg = m.range(at: i)
                    groups.append(rg.location == NSNotFound ? "" : ns.substring(with: rg))
                }
                return .json(groups)
            }
        case .jsoup:
            guard let root = soupOf(content) else { return [] }
            var els: [Element] = [root]
            for s in r.components(separatedBy: "@").map({ $0.trimmed }).filter({ !$0.isEmpty }) {
                els = els.flatMap { selectStep(s, $0) }
            }
            return els.map { .soup($0) }
        }
    }

    // MARK: JSoup default syntax step

    private func parseIndexList(_ s: String, count: Int) -> [Int] {
        var out: [Int] = []
        for tok in s.split(separator: ",") {
            let t = tok.trimmed
            if t.contains(":") {
                let ps = t.split(separator: ":", omittingEmptySubsequences: false).map { String($0).trimmed }
                var a = Int(ps.first ?? "") ?? 0
                var b = Int(ps.count > 1 ? ps[1] : "") ?? (count - 1)
                if a < 0 { a += count }
                if b < 0 { b += count }
                if a <= b { for i in a...b { out.append(i) } } else { for i in stride(from: a, through: b, by: -1) { out.append(i) } }
            } else if let i = Int(t) {
                out.append(i < 0 ? count + i : i)
            }
        }
        return out
    }

    private func selectStep(_ step: String, _ el: Element) -> [Element] {
        var s = step
        var indexSpec: String? = nil
        var exclude = false
        let numeric = CharacterSet(charactersIn: "0123456789-:, !")
        if s.hasSuffix("]"), let open = s.lastIndex(of: "["), open != s.startIndex {
            let inner = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
            if inner.unicodeScalars.allSatisfy({ numeric.contains($0) }) {
                var spec = inner.trimmed
                if spec.hasPrefix("!") { exclude = true; spec.removeFirst() }
                indexSpec = spec
                s = String(s[..<open])
            }
        } else if let bang = s.lastIndex(of: "!"), bang != s.startIndex {
            let after = String(s[s.index(after: bang)...])
            if !after.isEmpty, after.unicodeScalars.allSatisfy({ numeric.contains($0) }) {
                exclude = true
                indexSpec = after.replacingOccurrences(of: ":", with: ",")
                s = String(s[..<bang])
            }
        } else {
            var comps = s.components(separatedBy: ".")
            if comps.count >= 2, let last = comps.last, Int(last) != nil {
                indexSpec = last
                comps.removeLast()
                s = comps.joined(separator: ".")
            }
        }
        let parts = s.split(separator: ".", maxSplits: 1).map(String.init)
        let type = parts.first ?? ""
        let val = parts.count > 1 ? parts[1] : ""
        var found: [Element]
        switch type {
        case "class":
            if val.contains(" ") {
                found = (try? el.select("." + val.split(separator: " ").joined(separator: ".")).array()) ?? []
            } else {
                found = (try? el.getElementsByClass(val).array()) ?? []
            }
        case "id":
            found = (try? el.select("[id=\"\(val)\"]").array()) ?? []
        case "tag":
            found = (try? el.getElementsByTag(val).array()) ?? []
        case "text":
            found = (try? el.getElementsContainingOwnText(val).array()) ?? []
        case "children":
            found = el.children().array()
        default:
            found = (try? el.select(s).array()) ?? []
        }
        guard let spec = indexSpec else { return found }
        let idx = parseIndexList(spec, count: found.count)
        if exclude {
            let ex = Set(idx)
            return found.enumerated().filter { !ex.contains($0.offset) }.map { $0.element }
        }
        return idx.compactMap { $0 >= 0 && $0 < found.count ? found[$0] : nil }
    }
}

// MARK: - JavaScript bridge

enum JSBridge {
    static func eval(_ code: String, result: Any?, ctx: RuleContext, analyzer: AnalyzeRule?) -> Any? {
        guard let c = JSContext() else { return nil }
        c.exceptionHandler = { _, ex in
            if let ex = ex { print("[JS] \(ex.toString() ?? "")") }
        }
        c.setObject(result ?? "", forKeyedSubscript: "result" as NSString)
        c.setObject(ctx.baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        c.setObject(ctx.key, forKeyedSubscript: "key" as NSString)
        c.setObject(ctx.page, forKeyedSubscript: "page" as NSString)

        guard let java = JSValue(newObjectIn: c) else { return nil }
        let ajax: @convention(block) (JSValue) -> String = { v in
            var url = v.toString() ?? ""
            if v.isArray, let a = v.toArray(), let f = a.first { url = "\(f)" }
            let spec = UrlBuilder.build(url, ctx: ctx, base: ctx.baseUrl)
            return Net.shared.fetchSync(spec)
        }
        let connect: @convention(block) (String) -> [String: Any] = { url in
            let spec = UrlBuilder.build(url, ctx: ctx, base: ctx.baseUrl)
            return ["body": Net.shared.fetchSync(spec), "url": spec.url]
        }
        let put: @convention(block) (String, String) -> String = { k, v in ctx.variables[k] = v; return v }
        let get: @convention(block) (String) -> String = { k in ctx.variables[k] ?? "" }
        let b64d: @convention(block) (String) -> String = { s in
            var t = s.trimmed
            while t.count % 4 != 0 { t += "=" }
            guard let d = Data(base64Encoded: t) else { return "" }
            return String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
        }
        let b64e: @convention(block) (String) -> String = { s in Data(s.utf8).base64EncodedString() }
        let md5: @convention(block) (String) -> String = { s in
            Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let md516: @convention(block) (String) -> String = { s in
            let h = Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
            let a = h.index(h.startIndex, offsetBy: 8), b = h.index(h.startIndex, offsetBy: 24)
            return String(h[a..<b])
        }
        let encodeURI: @convention(block) (String, JSValue) -> String = { s, cs in
            let charset = (cs.isUndefined || cs.isNull) ? nil : cs.toString()
            return Net.percentEncode(s, charset: charset)
        }
        let timeFormat: @convention(block) (JSValue) -> String = { v in
            let ms = v.toDouble()
            let f = DateFormatter(); f.dateFormat = "yyyy/MM/dd HH:mm"
            return f.string(from: Date(timeIntervalSince1970: ms > 1e11 ? ms / 1000 : ms))
        }
        let htmlFormat: @convention(block) (String) -> String = { s in TextFormatter.htmlToText(s) }
        let log: @convention(block) (JSValue) -> JSValue = { v in print("[JS log] \(v.toString() ?? "")"); return v }
        let t2s: @convention(block) (String) -> String = { s in s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s }
        let s2t: @convention(block) (String) -> String = { s in s.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? s }
        weak var weakAnalyzer = analyzer
        let getString: @convention(block) (String) -> String = { rule in
            guard let a = weakAnalyzer else { return "" }
            return a.string(rule, result ?? "")
        }
        let getStringList: @convention(block) (String) -> [String] = { rule in
            guard let a = weakAnalyzer else { return [] }
            return a.strings(rule, result ?? "")
        }
        java.setObject(unsafeBitCast(ajax, to: AnyObject.self), forKeyedSubscript: "ajax" as NSString)
        java.setObject(unsafeBitCast(connect, to: AnyObject.self), forKeyedSubscript: "connect" as NSString)
        java.setObject(unsafeBitCast(put, to: AnyObject.self), forKeyedSubscript: "put" as NSString)
        java.setObject(unsafeBitCast(get, to: AnyObject.self), forKeyedSubscript: "get" as NSString)
        java.setObject(unsafeBitCast(b64d, to: AnyObject.self), forKeyedSubscript: "base64Decode" as NSString)
        java.setObject(unsafeBitCast(b64e, to: AnyObject.self), forKeyedSubscript: "base64Encode" as NSString)
        java.setObject(unsafeBitCast(md5, to: AnyObject.self), forKeyedSubscript: "md5Encode" as NSString)
        java.setObject(unsafeBitCast(md516, to: AnyObject.self), forKeyedSubscript: "md5Encode16" as NSString)
        java.setObject(unsafeBitCast(encodeURI, to: AnyObject.self), forKeyedSubscript: "encodeURI" as NSString)
        java.setObject(unsafeBitCast(timeFormat, to: AnyObject.self), forKeyedSubscript: "timeFormat" as NSString)
        java.setObject(unsafeBitCast(htmlFormat, to: AnyObject.self), forKeyedSubscript: "htmlFormat" as NSString)
        java.setObject(unsafeBitCast(log, to: AnyObject.self), forKeyedSubscript: "log" as NSString)
        java.setObject(unsafeBitCast(t2s, to: AnyObject.self), forKeyedSubscript: "t2s" as NSString)
        java.setObject(unsafeBitCast(s2t, to: AnyObject.self), forKeyedSubscript: "s2t" as NSString)
        java.setObject(unsafeBitCast(getString, to: AnyObject.self), forKeyedSubscript: "getString" as NSString)
        java.setObject(unsafeBitCast(getStringList, to: AnyObject.self), forKeyedSubscript: "getStringList" as NSString)
        c.setObject(java, forKeyedSubscript: "java" as NSString)

        let src: [String: Any] = [
            "bookSourceUrl": ctx.source?.bookSourceUrl ?? "",
            "bookSourceName": ctx.source?.bookSourceName ?? "",
            "key": ctx.source?.bookSourceUrl ?? "",
        ]
        c.setObject(src, forKeyedSubscript: "source" as NSString)
        c.evaluateScript("""
        source.getKey = function(){ return source.bookSourceUrl; };
        source.getVariable = function(){ return ''; };
        var cookie = { getCookie: function(){ return ''; }, removeCookie: function(){} };
        var cache = { get: function(k){ return java.get(k); }, put: function(k,v){ return java.put(k, String(v)); } };
        var book = { name: '', author: '' };
        """)
        guard let v = c.evaluateScript(code), !v.isUndefined, !v.isNull else { return nil }
        if v.isString { return v.toString() }
        if v.isNumber { return v.toNumber()?.stringValue ?? "" }
        return v.toObject()
    }
}

// MARK: - URL building

enum UrlBuilder {
    static func splitOptions(_ s: String) -> (url: String, options: [String: Any], raw: String)? {
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            if chars[i] == "," {
                var j = i + 1
                while j < chars.count, chars[j] == " " || chars[j] == "\n" || chars[j] == "\t" { j += 1 }
                if j < chars.count, chars[j] == "{", !(j + 1 < chars.count && chars[j + 1] == "{") {
                    let tail = String(chars[j...])
                    if let d = tail.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                        return (String(chars[..<i]), obj, tail)
                    }
                }
            }
            i += 1
        }
        return nil
    }

    static func absolute(_ s: String, base: String) -> String {
        let t = s.trimmed
        if t.isEmpty { return base }
        if let o = splitOptions(t) { return absolute(o.url, base: base) + "," + o.raw }
        let l = t.lowercased()
        if l.hasPrefix("http://") || l.hasPrefix("https://") || l.hasPrefix("data:") { return t }
        if t.hasPrefix("//") {
            let scheme = URL(string: base)?.scheme ?? "https"
            return scheme + ":" + t
        }
        guard let b = Net.makeURL(base) else { return t }
        if let u = URL(string: t, relativeTo: b) { return u.absoluteString }
        if let enc = t.addingPercentEncoding(withAllowedCharacters: Net.urlAllowed), let u = URL(string: enc, relativeTo: b) { return u.absoluteString }
        return t
    }

    static func headers(for source: BookSource?, ctx: RuleContext) -> [String: String] {
        guard var h = source?.header?.trimmed, !h.isEmpty else { return [:] }
        if h.lowercased().hasPrefix("@js:") || h.lowercased().hasPrefix("<js>") {
            var code = h
            if code.lowercased().hasPrefix("@js:") { code = String(code.dropFirst(4)) }
            code = code.replacingOccurrences(of: "<js>", with: "").replacingOccurrences(of: "</js>", with: "")
            h = JSONPath.stringify(JSBridge.eval(code, result: "", ctx: ctx, analyzer: nil) ?? "")
        }
        guard let obj = JSONPath.parse(h) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in obj { out[k] = JSONPath.stringify(v) }
        return out
    }

    static func replaceTemplates(_ s: String, ctx: RuleContext, encode: Bool, charset: String?) -> String {
        var out = s
        if let re = try? NSRegularExpression(pattern: "\\{\\{([\\s\\S]*?)\\}\\}") {
            for m in re.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length)).reversed() {
                let inner = (out as NSString).substring(with: m.range(at: 1)).trimmed
                let v: String
                if inner == "key" { v = encode ? Net.percentEncode(ctx.key, charset: charset) : ctx.key }
                else if inner == "page" { v = String(ctx.page) }
                else { v = JSONPath.stringify(JSBridge.eval(inner, result: "", ctx: ctx, analyzer: nil) ?? "") }
                out = (out as NSString).replacingCharacters(in: m.range, with: v)
            }
        }
        if out.contains("searchKey") { out = out.replacingOccurrences(of: "searchKey", with: encode ? Net.percentEncode(ctx.key, charset: charset) : ctx.key) }
        if out.contains("searchPage") { out = out.replacingOccurrences(of: "searchPage", with: String(ctx.page)) }
        // <1,2,3> page list
        if let re = try? NSRegularExpression(pattern: "<([^<>]*,[^<>]*)>") {
            for m in re.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length)).reversed() {
                let items = (out as NSString).substring(with: m.range(at: 1)).components(separatedBy: ",").map { $0.trimmed }
                let v = items[min(max(ctx.page - 1, 0), items.count - 1)]
                out = (out as NSString).replacingCharacters(in: m.range, with: v)
            }
        }
        return out
    }

    static func build(_ rule: String, ctx: RuleContext, base: String) -> RequestSpec {
        var s = rule.trimmed
        let l = s.lowercased()
        if l.hasPrefix("@js:") || l.hasPrefix("<js>") {
            var code = s
            if l.hasPrefix("@js:") { code = String(s.dropFirst(4)) }
            code = code.replacingOccurrences(of: "<js>", with: "").replacingOccurrences(of: "</js>", with: "")
            s = JSONPath.stringify(JSBridge.eval(code, result: base, ctx: ctx, analyzer: nil) ?? "").trimmed
        }
        var urlPart = s
        var options: [String: Any] = [:]
        if let o = splitOptions(s) { urlPart = o.url; options = o.options }
        let charset = options["charset"] as? String
        urlPart = replaceTemplates(urlPart, ctx: ctx, encode: true, charset: charset)
        var spec = RequestSpec(url: absolute(urlPart, base: base))
        spec.charset = charset
        if let m = options["method"] as? String { spec.method = m.uppercased() }
        if let b = options["body"] {
            var body = (b as? String) ?? JSONPath.stringify(b)
            let isJSON = body.trimmed.hasPrefix("{") || body.trimmed.hasPrefix("[")
            body = replaceTemplates(body, ctx: ctx, encode: !isJSON, charset: charset)
            spec.body = body
            if options["method"] == nil { spec.method = "POST" }
        }
        var h = headers(for: ctx.source, ctx: ctx)
        if let oh = options["headers"] as? [String: Any] { for (k, v) in oh { h[k] = JSONPath.stringify(v) } }
        else if let hs = options["headers"] as? String, let oh = JSONPath.parse(hs) as? [String: Any] { for (k, v) in oh { h[k] = JSONPath.stringify(v) } }
        spec.headers = h
        return spec
    }
}

// MARK: - Text formatting

enum TextFormatter {
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        let named: [String: String] = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
                                       "&ldquo;": "“", "&rdquo;": "”", "&lsquo;": "‘", "&rsquo;": "’", "&hellip;": "…", "&mdash;": "—",
                                       "&middot;": "·", "&emsp;": "　", "&ensp;": " ", "&thinsp;": " "]
        for (k, v) in named where out.contains(k) { out = out.replacingOccurrences(of: k, with: v) }
        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            for m in re.matches(in: out, range: NSRange(location: 0, length: (out as NSString).length)).reversed() {
                let ns = out as NSString
                let hex = ns.substring(with: m.range(at: 1)) == "x"
                let num = ns.substring(with: m.range(at: 2))
                if let code = UInt32(num, radix: hex ? 16 : 10), let sc = UnicodeScalar(code) {
                    out = ns.replacingCharacters(in: m.range, with: String(Character(sc)))
                }
            }
        }
        return out
    }

    static func htmlToText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</?(p|div|h[1-6]|li|tr|section|article)(\\s[^>]*)?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s)
    }

    static let trimSet: CharacterSet = {
        var c = CharacterSet.whitespacesAndNewlines
        c.insert(charactersIn: "\u{3000}\u{00A0}\u{200B}\u{FEFF}")
        return c
    }()

    static func formatContent(_ raw: String, title: String?) -> String {
        var text = raw
        if text.contains("<") && text.contains(">") { text = htmlToText(text) } else { text = decodeEntities(text) }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: trimSet) }.filter { !$0.isEmpty }
        if let t = title?.trimmingCharacters(in: trimSet), !t.isEmpty, let first = lines.first {
            let a = first.replacingOccurrences(of: " ", with: ""), b = t.replacingOccurrences(of: " ", with: "")
            if a == b || (a.count < 40 && (a.hasSuffix(b) || b.hasSuffix(a))) { lines.removeFirst() }
        }
        return lines.joined(separator: "\n")
    }
}
