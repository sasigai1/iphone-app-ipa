import Foundation

/// Runs a book source's rules: search, explore, book info, table of contents and chapter content.
struct SourceEngine {
    let source: BookSource
    var log: ((String) -> Void)? = nil

    private func say(_ s: String) { log?(s) }

    private func newCtx(_ base: String) -> RuleContext {
        RuleContext(baseUrl: base, source: source)
    }

    private func fetch(_ urlRule: String, ctx: RuleContext, base: String) async throws -> HttpResponse {
        let spec = UrlBuilder.build(urlRule, ctx: ctx, base: base)
        say("⇢ 请求 \(spec.method) \(spec.url)")
        let resp = try await Net.shared.fetch(spec)
        ctx.baseUrl = resp.url
        say("⇠ 获取成功，\(resp.body.count) 字符")
        return resp
    }

    // MARK: search / explore

    func search(_ key: String, page: Int = 1) async throws -> [SearchBook] {
        guard let su = source.searchUrl, !su.trimmed.isEmpty else { return [] }
        let ctx = newCtx(source.bookSourceUrl)
        ctx.key = key
        ctx.page = page
        let resp = try await fetch(su, ctx: ctx, base: source.bookSourceUrl)
        var list = parseBookList(resp.body, rules: source.ruleSearch ?? [:], ctx: ctx)
        if list.isEmpty, let info = source.ruleBookInfo, !(info["name"] ?? "").isEmpty {
            // search may redirect directly to a detail page
            let rule = AnalyzeRule(ctx: ctx)
            var root: Any = resp.body
            if let ini = info["init"], !ini.trimmed.isEmpty, let f = rule.elements(ini, resp.body).first { root = f }
            let name = clean(rule.string(info["name"] ?? "", root))
            if !name.isEmpty {
                var b = SearchBook(name: name, bookUrl: resp.url, origin: source.bookSourceUrl, originName: source.bookSourceName)
                b.author = cleanAuthor(rule.string(info["author"] ?? "", root))
                b.coverUrl = abs(rule.string(info["coverUrl"] ?? "", root), ctx)
                b.intro = TextFormatter.formatContent(rule.string(info["intro"] ?? "", root), title: nil)
                b.latestChapter = clean(rule.string(info["lastChapter"] ?? "", root))
                b.tocHtml = resp.body
                list = [b]
            }
        }
        say("✓ 解析到 \(list.count) 本书")
        return list
    }

    func explore(_ url: String, page: Int) async throws -> [SearchBook] {
        let ctx = newCtx(source.bookSourceUrl)
        ctx.page = page
        let resp = try await fetch(url, ctx: ctx, base: source.bookSourceUrl)
        var rules = source.ruleExplore ?? [:]
        if (rules["bookList"] ?? "").trimmed.isEmpty { rules = source.ruleSearch ?? [:] }
        return parseBookList(resp.body, rules: rules, ctx: ctx)
    }

    func parseBookList(_ body: String, rules: [String: String], ctx: RuleContext) -> [SearchBook] {
        let rule = AnalyzeRule(ctx: ctx)
        var listRule = rules["bookList"] ?? ""
        var reverse = false
        if listRule.hasPrefix("-") { reverse = true; listRule.removeFirst() } else if listRule.hasPrefix("+") { listRule.removeFirst() }
        var items = rule.elements(listRule, body)
        if reverse { items.reverse() }
        say("· 列表规则匹配 \(items.count) 项")
        var out: [SearchBook] = []
        var seen = Set<String>()
        for node in items {
            let name = clean(rule.string(rules["name"] ?? "", node))
            if name.isEmpty { continue }
            var b = SearchBook(name: name, bookUrl: "", origin: source.bookSourceUrl, originName: source.bookSourceName)
            b.author = cleanAuthor(rule.string(rules["author"] ?? "", node))
            b.kind = rule.strings(rules["kind"] ?? "", node).map { clean($0) }.filter { !$0.isEmpty }.joined(separator: ",")
            b.coverUrl = abs(rule.string(rules["coverUrl"] ?? "", node), ctx)
            b.intro = TextFormatter.formatContent(rule.string(rules["intro"] ?? "", node), title: nil)
            b.latestChapter = clean(rule.string(rules["lastChapter"] ?? "", node))
            b.wordCount = clean(rule.string(rules["wordCount"] ?? "", node))
            let bu = rule.string(rules["bookUrl"] ?? "", node).components(separatedBy: "\n").first ?? ""
            b.bookUrl = bu.trimmed.isEmpty ? ctx.baseUrl : UrlBuilder.absolute(bu, base: ctx.baseUrl)
            if seen.contains(b.bookUrl + b.name) { continue }
            seen.insert(b.bookUrl + b.name)
            out.append(b)
        }
        return out
    }

    // MARK: book info

    /// Returns the updated book and, when the toc lives on the same page, its html.
    func bookInfo(_ book: Book) async throws -> (Book, String?) {
        let ctx = newCtx(book.bookUrl)
        let resp = try await fetch(book.bookUrl, ctx: ctx, base: source.bookSourceUrl)
        var b = book
        let r = source.ruleBookInfo ?? [:]
        let rule = AnalyzeRule(ctx: ctx)
        var root: Any = resp.body
        if let ini = r["init"], !ini.trimmed.isEmpty, let f = rule.elements(ini, resp.body).first { root = f }
        func val(_ k: String) -> String { clean(rule.string(r[k] ?? "", root)) }
        let name = val("name"); if !name.isEmpty && b.name.isEmpty { b.name = name }
        let author = cleanAuthor(rule.string(r["author"] ?? "", root)); if !author.isEmpty { b.author = author }
        let intro = TextFormatter.formatContent(rule.string(r["intro"] ?? "", root), title: nil); if !intro.isEmpty { b.intro = intro }
        let kind = rule.strings(r["kind"] ?? "", root).map { clean($0) }.filter { !$0.isEmpty }.joined(separator: ","); if !kind.isEmpty { b.kind = kind }
        let cover = rule.string(r["coverUrl"] ?? "", root); if !cover.trimmed.isEmpty { b.coverUrl = abs(cover, ctx) }
        let last = val("lastChapter"); if !last.isEmpty { b.latestChapter = last }
        let wc = val("wordCount"); if !wc.isEmpty { b.wordCount = wc }
        let toc = rule.string(r["tocUrl"] ?? "", root).components(separatedBy: "\n").first ?? ""
        if toc.trimmed.isEmpty {
            b.tocUrl = resp.url
            say("✓ 详情解析完成（目录在本页）")
            return (b, resp.body)
        }
        b.tocUrl = UrlBuilder.absolute(toc, base: ctx.baseUrl)
        say("✓ 详情解析完成，目录页 \(b.tocUrl)")
        return (b, b.tocUrl == resp.url ? resp.body : nil)
    }

    // MARK: toc

    func toc(_ book: Book, html: String?) async throws -> [Chapter] {
        let r = source.ruleToc ?? [:]
        var listRule = r["chapterList"] ?? ""
        var reverse = false
        if listRule.hasPrefix("-") { reverse = true; listRule.removeFirst() } else if listRule.hasPrefix("+") { listRule.removeFirst() }
        let start = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
        var chapters: [Chapter] = []
        var visited = Set<String>()
        var queue: [String] = [start]
        var firstHTML = html
        var pages = 0
        while !queue.isEmpty && pages < 120 {
            let url = queue.removeFirst()
            if visited.contains(url) { continue }
            visited.insert(url)
            pages += 1
            let ctx = newCtx(url)
            let body: String
            if let h = firstHTML { body = h; firstHTML = nil } else { body = try await fetch(url, ctx: ctx, base: source.bookSourceUrl).body }
            let rule = AnalyzeRule(ctx: ctx)
            var items = rule.elements(listRule, body)
            if reverse { items.reverse() }
            for node in items {
                let title = clean(rule.string(r["chapterName"] ?? "", node))
                if title.isEmpty { continue }
                let cu = rule.string(r["chapterUrl"] ?? "", node).components(separatedBy: "\n").first ?? ""
                let link = cu.trimmed.isEmpty ? ctx.baseUrl : UrlBuilder.absolute(cu, base: ctx.baseUrl)
                let isVol = !(r["isVolume"] ?? "").isEmpty && ["true", "1"].contains(rule.string(r["isVolume"] ?? "", node).lowercased())
                chapters.append(Chapter(index: chapters.count, title: title, url: link, isVolume: isVol))
            }
            if let nr = r["nextTocUrl"], !nr.trimmed.isEmpty {
                let nexts = rule.strings(nr, body).map { UrlBuilder.absolute($0, base: ctx.baseUrl) }.filter { !$0.isEmpty && !visited.contains($0) && $0 != url }
                for n in nexts where !queue.contains(n) { queue.append(n) }
            }
            say("· 目录第 \(pages) 页，累计 \(chapters.count) 章")
        }
        // re-index
        for i in chapters.indices { chapters[i].index = i }
        say("✓ 目录共 \(chapters.count) 章")
        return chapters
    }

    // MARK: content

    func content(_ chapter: Chapter, nextChapterUrl: String?) async throws -> String {
        let r = source.ruleContent ?? [:]
        var parts: [String] = []
        var visited = Set<String>()
        var url: String? = chapter.url
        var count = 0
        while let u = url, count < 30 {
            if visited.contains(u) { break }
            visited.insert(u)
            count += 1
            let ctx = newCtx(u)
            let resp = try await fetch(u, ctx: ctx, base: source.bookSourceUrl)
            let rule = AnalyzeRule(ctx: ctx)
            let text = rule.string(r["content"] ?? "", resp.body)
            parts.append(text)
            url = nil
            if let nr = r["nextContentUrl"], !nr.trimmed.isEmpty {
                let cands = rule.strings(nr, resp.body).map { UrlBuilder.absolute($0, base: ctx.baseUrl) }
                if let n = cands.first(where: { !visited.contains($0) && $0 != nextChapterUrl && !$0.isEmpty }) { url = n }
            }
        }
        var text = parts.joined(separator: "\n")
        if let rr = r["replaceRegex"], !rr.trimmed.isEmpty {
            let rule = AnalyzeRule(ctx: newCtx(chapter.url))
            var rest = rr.trimmed
            if rest.hasPrefix("##") { rest.removeFirst(2) }
            for piece in [rest] {
                let (_, rep) = rule.splitReplace("x##" + piece)
                if let rep = rep { text = AnalyzeRule.applyReplace(text, rep) }
            }
        }
        let out = TextFormatter.formatContent(text, title: chapter.title)
        say("✓ 正文 \(out.count) 字")
        if out.isEmpty { throw NetError.empty }
        return out
    }

    // MARK: explore kinds

    static func exploreKinds(_ source: BookSource) -> [ExploreKind] {
        guard var s = source.exploreUrl?.trimmed, !s.isEmpty else { return [] }
        let l = s.lowercased()
        if l.hasPrefix("@js:") || l.hasPrefix("<js>") {
            var code = s
            if l.hasPrefix("@js:") { code = String(s.dropFirst(4)) }
            code = code.replacingOccurrences(of: "<js>", with: "").replacingOccurrences(of: "</js>", with: "")
            let ctx = RuleContext(baseUrl: source.bookSourceUrl, source: source)
            s = JSONPath.stringify(JSBridge.eval(code, result: "", ctx: ctx, analyzer: nil) ?? "").trimmed
        }
        if s.hasPrefix("["), let arr = JSONPath.parse(s) as? [Any] {
            return arr.compactMap { item in
                guard let d = item as? [String: Any] else { return nil }
                let t = JSONPath.stringify(d["title"] ?? "")
                let u = (d["url"] as? String)?.trimmed
                if t.isEmpty { return nil }
                return ExploreKind(title: t, url: (u?.isEmpty ?? true) ? nil : u)
            }
        }
        var out: [ExploreKind] = []
        let lines = s.components(separatedBy: "&&").flatMap { $0.components(separatedBy: "\n") }
        for line in lines {
            let t = line.trimmed
            if t.isEmpty { continue }
            if let r = t.range(of: "::") {
                let title = String(t[..<r.lowerBound]).trimmed
                let url = String(t[r.upperBound...]).trimmed
                out.append(ExploreKind(title: title, url: url.isEmpty ? nil : url))
            }
        }
        return out
    }

    // MARK: utils

    private func abs(_ s: String, _ ctx: RuleContext) -> String {
        let t = s.components(separatedBy: "\n").first?.trimmed ?? ""
        if t.isEmpty { return "" }
        return UrlBuilder.absolute(t, base: ctx.baseUrl)
    }

    private func clean(_ s: String) -> String {
        TextFormatter.decodeEntities(s).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: TextFormatter.trimSet)
    }

    private func cleanAuthor(_ s: String) -> String {
        var a = clean(s)
        for p in ["作者：", "作者:", "作 者：", "作者"] where a.hasPrefix(p) { a = String(a.dropFirst(p.count)).trimmed }
        return a
    }
}
