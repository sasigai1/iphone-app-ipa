import Foundation
import UIKit

/// 各平台原生采集器（移植自 collect.py / weibo_api.py / zhihu_api.py / xhs_pure_api.py / toutiao_api.py ...）
/// 规则：拿不到就返回空 + 错误原因，绝不构造演示数据。
enum Collectors {
    struct Outcome {
        var results: [JSON] = []
        var error: String?
        var method = ""
    }

    static func item(id: String, title: String, content: String, author: String, url: String, likes: Double = 0, comments: Double = 0, shares: Double = 0,
                     created: String = "", platform: String, method: String) -> JSON {
        ["id": JSON(id), "title": JSON(title), "content": JSON(content), "author": JSON(author), "url": JSON(url),
         "likes": JSON(likes), "comments": JSON(comments), "shares": JSON(shares), "created_time": JSON(Tm.normalizeCreated(created)),
         "platform": JSON(platform), "search_method": JSON(method)]
    }

    static func runWithTimeout(_ ch: String, term: String, start: String?, end: String?, timeout: Double) async -> Outcome {
        await withTaskGroup(of: Outcome?.self) { g in
            g.addTask { await run(ch, term: term, start: start, end: end) }
            g.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return Task.isCancelled ? nil : Outcome(results: [], error: "搜索超时(\(Int(timeout))s)", method: "")
            }
            var res = Outcome(error: "失败")
            for await r in g { if let r = r { res = r; g.cancelAll(); break } }
            return res
        }
    }

    static func run(_ ch: String, term: String, start: String?, end: String?) async -> Outcome {
        do {
            switch ch {
            case "weibo": return try await weibo(term)
            case "zhihu": return try await zhihu(term, start: start, end: end)
            case "xhs": return await xhs(term)
            case "douyin": return await douyin(term)
            case "bilibili": return try await bilibili(term)
            case "tieba": return try await tieba(term)
            case "kuaishou": return await kuaishou(term)
            case "toutiao": return await toutiao(term)
            case "douban": return try await douban(term)
            case "wechat": return try await wechat(term)
            case "news": return await news(term)
            case "twitter": return await twitter(term)
            default: return Outcome(error: "未知渠道")
            }
        } catch is CancellationError {
            return Outcome(error: "已取消")
        } catch {
            return Outcome(error: error.localizedDescription)
        }
    }

    static func inBackground() async -> Bool {
        await MainActor.run { UIApplication.shared.applicationState == .background }
    }

    // MARK: 百度 site: 降级（各平台共用）
    static func baiduSite(_ site: String, _ kw: String, platform: String, prefix: String) async -> [JSON] {
        guard let html = try? await Net.text("https://www.baidu.com/s?wd=" + Net.q("site:\(site) \(kw)") + "&rn=10",
                                             headers: ["User-Agent": Net.pcUA, "Accept": "text/html"], timeout: 10) else { return [] }
        if html.contains("百度安全验证") { return [] }
        return Rx.all("<h3[^>]*>\\s*<a[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>\\s*</h3>", html, .dotMatchesLineSeparators).prefix(10).compactMap { m in
            let t = Net.htmlUnescape(m[2].stripTags)
            if t.isEmpty { return nil }
            return item(id: "\(prefix)_bd_\(stableHash(m[1]))", title: t, content: "", author: "", url: m[1], platform: platform, method: "百度搜索降级")
        }
    }

    // MARK: 微博（m.weibo.cn 容器搜索，多页 × 综合/实时）
    static func weibo(_ kw: String) async throws -> Outcome {
        let ck = CookieVault.header("weibo_mobile")
        var all: [JSON] = []
        var seen = Set<String>()
        var lastErr: String?
        for (type, label) in [("1", "general"), ("61", "realtime")] {
            for page in 1...3 {
                let container = "100103type=\(type)&q=\(kw)"
                let url = "https://m.weibo.cn/api/container/getIndex?containerid=\(Net.q(container))&page_type=searchall&page=\(page)"
                let r = try await Net.request(url, headers: ["Cookie": ck, "User-Agent": Net.mobileUA, "Referer": "https://m.weibo.cn/search?containerid=" + Net.q("100103type=1&q=\(kw)"), "X-Requested-With": "XMLHttpRequest", "MWeibo-Pwa": "1"])
                let j = r.json
                if r.status != 200 || j["ok"].int != 1 {
                    lastErr = r.status != 200 ? "HTTP \(r.status)" : "API 返回错误: \(j["msg"].str(ck.isEmpty ? "未登录" : "无结果"))"
                    break
                }
                var got = 0
                for card in j["data"]["cards"].array {
                    var blogs: [JSON] = []
                    if card["mblog"].isObject { blogs.append(card["mblog"]) }
                    for g in card["card_group"].array where g["mblog"].isObject { blogs.append(g["mblog"]) }
                    for b in blogs {
                        let mid = b["mid"].truthy ? b["mid"].s : b["id"].s
                        if mid.isEmpty || seen.contains(mid) { continue }
                        seen.insert(mid); got += 1
                        let text = Net.htmlUnescape(b["text"].s.stripTags)
                        var x = item(id: mid, title: text.prefixStr(50), content: text.prefixStr(200), author: b["user"]["screen_name"].s, url: "https://m.weibo.cn/detail/\(mid)",
                                     likes: b["attitudes_count"].num, comments: b["comments_count"].num, shares: b["reposts_count"].num,
                                     created: b["created_at"].s, platform: "微博", method: "微博API")
                        x["search_pass"] = JSON("page\(page)_\(label)")
                        all.append(x)
                    }
                }
                if got == 0 { break }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        if all.isEmpty {
            let fb = await baiduSite("weibo.com", kw, platform: "微博", prefix: "weibo")
            if !fb.isEmpty { return Outcome(results: fb, error: nil, method: "百度降级") }
            return Outcome(error: lastErr ?? (ck.isEmpty ? "未登录（缺少 SUB/SUBP）" : "无结果"), method: "微博API")
        }
        return Outcome(results: all, method: "微博API")
    }

    // MARK: 知乎（/api/v4/search_v3，综合 + 按时间）
    static func zhihuItem(_ obj: JSON) -> JSON? {
        if !obj.isObject { return nil }
        let title = Net.htmlUnescape((obj["title"].truthy ? obj["title"].s : obj["question"]["title"].s).stripTags)
        let content = Net.htmlUnescape((obj["excerpt"].truthy ? obj["excerpt"].s : obj["content"].s).stripTags).prefixStr(200)
        var url = obj["url"].s
        if !url.isEmpty && !url.hasPrefix("http") { url = "https://www.zhihu.com" + url }
        if url.contains("api.zhihu.com/answers/") {
            let aid = url.components(separatedBy: "/answers/").last?.components(separatedBy: "?").first ?? ""
            let qid = obj["question"]["id"].s
            url = qid.isEmpty ? "https://www.zhihu.com/answer/\(aid)" : "https://www.zhihu.com/question/\(qid)/answer/\(aid)"
        } else if url.contains("api.zhihu.com/questions/") {
            url = "https://www.zhihu.com/question/" + (url.components(separatedBy: "/questions/").last?.components(separatedBy: "?").first ?? "")
        } else if url.contains("api.zhihu.com/articles/") {
            url = "https://zhuanlan.zhihu.com/p/" + (url.components(separatedBy: "/articles/").last?.components(separatedBy: "?").first ?? "")
        }
        if title.isEmpty && content.isEmpty { return nil }
        let ct = obj["created_time"].num
        return item(id: obj["id"].s, title: title, content: content, author: obj["author"]["name"].s, url: url, likes: obj["voteup_count"].num,
                    comments: obj["comment_count"].num, created: ct > 0 ? Tm.fromUnix(ct) : "", platform: "知乎", method: "知乎API")
    }

    static func zhihu(_ kw: String, start: String?, end: String?) async throws -> Outcome {
        let ck = CookieVault.header("zhihu")
        var interval = ""
        var sorts = ["", "created_time"]
        if start != nil || end != nil {
            sorts = ["created_time"]
            if let s = start, let e = end, let d1 = Tm.dayDate(s), let d2 = Tm.dayDate(e) {
                let days = d2.timeIntervalSince(d1) / 86400
                interval = days <= 1 ? "a_day" : days <= 7 ? "a_week" : days <= 30 ? "a_month" : days <= 90 ? "three_months" : "a_year"
            } else { interval = "a_week" }
        }
        var map: [String: JSON] = [:], order: [String] = []
        var err: String?
        for s in sorts {
            var url = "https://www.zhihu.com/api/v4/search_v3?gk_version=gz-gaokao&t=general&q=\(Net.q(kw))&correction=1&offset=0&limit=20&filter_fields=&lc_idx=0&show_all_topics=0&search_source=Filter"
            if !s.isEmpty { url += "&sort=\(s)" }
            if !interval.isEmpty { url += "&time_interval=\(interval)" }
            let r = try await Net.request(url, headers: ["Cookie": ck, "Referer": "https://www.zhihu.com/search", "Accept": "application/json, text/plain, */*", "x-requested-with": "fetch"])
            if r.status != 200 { err = "HTTP \(r.status)\(r.json["error"]["message"].truthy ? " " + r.json["error"]["message"].s : "")"; continue }
            for it in r.json["data"].array {
                guard var x = zhihuItem(it["object"]) else { continue }
                x["search_pass"] = JSON("zhihu_\(s.isEmpty ? "general" : s)")
                let id = x["id"].s
                if let old = map[id] { if x.engagement > old.engagement { map[id] = x } } else { map[id] = x; order.append(id) }
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        if !order.isEmpty { return Outcome(results: order.compactMap { map[$0] }, method: "知乎API") }
        // 降级：WebView 内打开知乎搜索页（页面 JS 自带 x-zse-96 签名），拦截 search_v3 响应
        if !(await inBackground()) {
            let out = await WebCapture.run(url: "https://www.zhihu.com/search?type=content&q=\(Net.q(kw))", siteID: "zhihu", cookieID: "zhihu",
                                           patterns: ["/api/v4/search_v3"], domScript: nil, desktop: true, timeout: 18)
            let rs = out.captured.flatMap { $0.body["data"].array.compactMap { zhihuItem($0["object"]) } }.map { r -> JSON in var x = r; x["search_method"] = "知乎WebView(接口拦截)"; return x }
            if !rs.isEmpty { return Outcome(results: rs, method: "知乎WebView") }
        }
        return Outcome(error: err ?? (ck.isEmpty ? "未登录（缺少 z_c0）" : "无结果"), method: "知乎API")
    }

    // MARK: 小红书（WebView 拦截 /api/sns/web/v1/search/notes；x-s/x-t 签名由页面 JS 生成）
    static func xhsItem(_ it: JSON, method: String) -> JSON? {
        let note = it["note_card"]
        let id = it["id"].s
        if id.isEmpty || !note.isObject { return nil }
        let tok = it["xsec_token"].s
        let url = "https://www.xiaohongshu.com/explore/\(id)" + (tok.isEmpty ? "" : "?xsec_token=\(Net.q(tok))&xsec_source=pc_search")
        let ii = note["interact_info"]
        return item(id: id, title: note["display_title"].s, content: note["desc"].s.prefixStr(200), author: note["user"]["nickname"].str(note["user"]["nick_name"].s), url: url,
                    likes: ii["liked_count"].num, comments: ii["comment_count"].num, shares: ii["shared_count"].num,
                    created: note["last_update_time"].num > 0 ? Tm.fromUnix(note["last_update_time"].num) : "", platform: "小红书", method: method)
    }

    static let xhsDom = """
    (function(){ var out=[]; document.querySelectorAll('section.note-item, .note-item').forEach(function(s){
      var a = s.querySelector('a[href*="/explore/"], a[href*="/search_result/"], a.cover'); var href = a ? a.href : '';
      var t = (s.querySelector('.title span') || s.querySelector('.title') || s.querySelector('.footer .title') || {}).innerText || '';
      var au = (s.querySelector('.author .name') || s.querySelector('.name') || {}).innerText || '';
      var like = (s.querySelector('.like-wrapper .count') || s.querySelector('.count') || {}).innerText || '0';
      if (href) out.push({url: href, title: t, author: au, likes: like}); }); return JSON.stringify(out); })()
    """

    static func xhs(_ kw: String) async -> Outcome {
        if !CookieVault.has("xhs") { return Outcome(error: "未登录（缺少 a1 / web_session）", method: "小红书WebView") }
        if await inBackground() { return Outcome(error: "后台运行时跳过（小红书需 App 在前台用 WebView 采集）", method: "小红书WebView") }
        let out = await WebCapture.run(url: "https://www.xiaohongshu.com/search_result?keyword=\(Net.q(kw))&source=web_search_result_notes",
                                       siteID: "xhs", cookieID: "xhs", patterns: ["/api/sns/web/v1/search/notes"], domScript: xhsDom, desktop: true, timeout: 22, scrolls: 2)
        var seen = Set<String>()
        var rs: [JSON] = []
        for c in out.captured {
            if c.body["code"].int == 300011 || c.body["code"].int == 461 { continue }
            for it in c.body["data"]["items"].array { if let x = xhsItem(it, method: "小红书WebView(接口拦截)"), !seen.contains(x["id"].s) { seen.insert(x["id"].s); rs.append(x) } }
        }
        if !rs.isEmpty { return Outcome(results: rs, method: "小红书WebView") }
        let dom: [JSON] = out.dom.array.compactMap { d in
            let u = d["url"].s
            guard let m = Rx.first("/(?:explore|search_result)/([0-9a-f]{16,})", u) else { return nil }
            if seen.contains(m[1]) { return nil }
            seen.insert(m[1])
            return item(id: m[1], title: d["title"].s.trimmed, content: d["title"].s.trimmed, author: d["author"].s, url: u, likes: d["likes"].num, platform: "小红书", method: "小红书WebView(页面解析降级)")
        }
        if !dom.isEmpty { return Outcome(results: dom, method: "小红书页面解析") }
        let fb = await baiduSite("xiaohongshu.com/explore", kw, platform: "小红书", prefix: "xhs")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        let hint = out.finalURL.contains("login") || out.title.contains("登录") ? "需要重新登录小红书" : "未拦截到搜索结果（可能触发验证码）"
        return Outcome(error: hint, method: "小红书WebView")
    }

    // MARK: 抖音（WebView 拦截 general/search/single 与 search/item；a_bogus 由页面 JS 生成）
    static func douyinItem(_ a: JSON, method: String) -> JSON? {
        let id = a["aweme_id"].truthy ? a["aweme_id"].s : a["id"].s
        if id.isEmpty { return nil }
        let desc = a["desc"].s
        let st = a["statistics"]
        return item(id: id, title: desc.prefixStr(50), content: desc.prefixStr(200), author: a["author"]["nickname"].s, url: "https://www.douyin.com/video/\(id)",
                    likes: st["digg_count"].num, comments: st["comment_count"].num, shares: st["share_count"].num,
                    created: a["create_time"].num > 0 ? Tm.fromUnix(a["create_time"].num) : "", platform: "抖音", method: method)
    }

    static let douyinDom = """
    (function(){ var out=[], seen={}; document.querySelectorAll('a[href*="/video/"]').forEach(function(a){
      var m = a.href.match(/\\/video\\/(\\d+)/); if (!m || seen[m[1]]) return; seen[m[1]] = 1;
      var t = (a.innerText || a.getAttribute('title') || '').replace(/\\s+/g,' ').trim(); if (t.length < 4) return;
      out.push({id: m[1], title: t}); }); return JSON.stringify(out.slice(0, 30)); })()
    """

    static func douyin(_ kw: String) async -> Outcome {
        if await inBackground() { return Outcome(error: "后台运行时跳过（抖音需 App 在前台用 WebView 采集）", method: "抖音WebView") }
        let out = await WebCapture.run(url: "https://www.douyin.com/search/\(Net.q(kw))?type=general", siteID: "douyin", cookieID: "douyin",
                                       patterns: ["/aweme/v1/web/general/search/single", "/aweme/v1/web/search/item", "/aweme/v1/web/search/"],
                                       domScript: douyinDom, desktop: true, timeout: 28, settle: 3, scrolls: 2)
        var seen = Set<String>(), rs: [JSON] = []
        for c in out.captured {
            for d in c.body["data"].array {
                var aw = d["aweme_info"]
                if !aw.isObject { aw = d["aweme_mix_info"]["mix_items"][0]["aweme_info"] }
                if let x = douyinItem(aw, method: "抖音WebView(接口拦截)"), !seen.contains(x["id"].s) { seen.insert(x["id"].s); rs.append(x) }
            }
        }
        if !rs.isEmpty { return Outcome(results: rs, method: "抖音WebView") }
        let dom: [JSON] = out.dom.array.compactMap { d in
            let id = d["id"].s
            if id.isEmpty || seen.contains(id) { return nil }
            seen.insert(id)
            let t = d["title"].s
            return item(id: id, title: t.prefixStr(50), content: t.prefixStr(200), author: "", url: "https://www.douyin.com/video/\(id)", platform: "抖音", method: "抖音WebView(页面解析降级)")
        }
        if !dom.isEmpty { return Outcome(results: dom, method: "抖音页面解析") }
        let fb = await baiduSite("douyin.com/video", kw, platform: "抖音", prefix: "dy")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        let hint = CookieVault.has("douyin") ? "未拦截到搜索结果（可能触发验证码，请在登录页手动过一次验证）" : "未登录抖音，搜索页通常要求登录"
        return Outcome(error: hint, method: "抖音WebView")
    }

    // MARK: B站（WBI 签名搜索 API）
    static var wbiCache: (key: String, at: Date)?
    static let mixinTab = [46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
                           37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52]

    static func biliCookie() async -> String {
        var ck = CookieVault.header("bilibili")
        if !ck.contains("buvid3=") {
            if let j = try? await Net.json("https://api.bilibili.com/x/frontend/finger/spi", headers: ["Referer": "https://www.bilibili.com/"], timeout: 8) {
                let b3 = j["data"]["b_3"].s, b4 = j["data"]["b_4"].s
                if !b3.isEmpty { ck = (ck.isEmpty ? "" : ck + "; ") + "buvid3=\(b3); buvid4=\(Net.q(b4))" }
            }
        }
        return ck
    }

    static func wbiKey(_ ck: String) async -> String? {
        if let c = wbiCache, Date().timeIntervalSince(c.at) < 3600 { return c.key }
        guard let j = try? await Net.json("https://api.bilibili.com/x/web-interface/nav", headers: ["Cookie": ck, "Referer": "https://www.bilibili.com/"], timeout: 8) else { return nil }
        func name(_ u: String) -> String { ((u as NSString).lastPathComponent as NSString).deletingPathExtension }
        let raw = name(j["data"]["wbi_img"]["img_url"].s) + name(j["data"]["wbi_img"]["sub_url"].s)
        let chars = Array(raw)
        guard chars.count >= 64 else { return nil }
        let key = String(mixinTab.map { chars[$0] }.prefix(32))
        wbiCache = (key, Date())
        return key
    }

    static func wbiSign(_ params: [String: String], key: String) -> String {
        var p = params
        p["wts"] = String(Int(Date().timeIntervalSince1970))
        let q = p.keys.sorted().map { k -> String in
            let v = p[k]!.filter { !"!'()*".contains($0) }
            return "\(Net.q(k))=\(Net.q(v))"
        }.joined(separator: "&")
        return q + "&w_rid=" + Net.md5(q + key)
    }

    static func bilibili(_ kw: String) async throws -> Outcome {
        let ck = await biliCookie()
        let headers = ["Cookie": ck, "Referer": "https://search.bilibili.com/", "Origin": "https://search.bilibili.com", "User-Agent": Net.pcUA]
        let params = ["search_type": "video", "keyword": kw, "page": "1", "page_size": "20"]
        var data: JSON = .null
        var err: String?
        if let key = await wbiKey(ck) {
            let j = try await Net.json("https://api.bilibili.com/x/web-interface/wbi/search/type?" + wbiSign(params, key: key), headers: headers)
            if j["code"].int == 0 { data = j["data"] } else { err = "B站API返回异常: code=\(j["code"].s) \(j["message"].s)" }
        }
        if !data.isObject {
            let q = params.map { "\($0.key)=\(Net.q($0.value))" }.joined(separator: "&")
            let j = try await Net.json("https://api.bilibili.com/x/web-interface/search/type?" + q, headers: headers)
            if j["code"].int == 0 { data = j["data"] } else { err = "B站API返回异常: code=\(j["code"].s) \(j["message"].s)" }
        }
        let rs: [JSON] = data["result"].array.prefix(20).map { it in
            let bvid = it["bvid"].s
            return item(id: "bili_\(bvid.isEmpty ? it["aid"].s : bvid)", title: Net.htmlUnescape(it["title"].s.stripTags), content: it["description"].s.prefixStr(200),
                        author: it["author"].s, url: bvid.isEmpty ? it["arcurl"].s : "https://www.bilibili.com/video/\(bvid)", likes: it["play"].num, comments: it["danmaku"].num,
                        created: it["pubdate"].num > 0 ? Tm.fromUnix(it["pubdate"].num) : "", platform: "B站", method: "B站搜索API")
        }
        if !rs.isEmpty { return Outcome(results: rs, method: "B站搜索API") }
        let fb = await baiduSite("bilibili.com", kw, platform: "B站", prefix: "bili")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        return Outcome(error: err ?? "无结果", method: "B站搜索API")
    }

    // MARK: 百度贴吧（搜索页 HTML 解析，GBK）
    static func tieba(_ kw: String) async throws -> Outcome {
        let ck = CookieVault.header("tieba")
        let headers = ["User-Agent": Net.pcUA, "Accept": "text/html,application/xhtml+xml", "Referer": "https://tieba.baidu.com/", "Cookie": ck]
        var rs: [JSON] = []
        var seen = Set<String>()
        var blocked = false
        let strategies: [(String, (Int) -> String)] = [
            ("全站", { "https://tieba.baidu.com/f/search/res?ie=utf-8&qw=\(Net.q(kw))&rn=10&pn=\($0)&sm=1" }),
            ("同名吧", { "https://tieba.baidu.com/f/search/res?ie=utf-8&kw=\(Net.q(kw))&qw=\(Net.q(kw))&rn=10&pn=\($0)&sm=1" }),
        ]
        outer: for (label, build) in strategies {
            for page in 1...3 {
                let r = try await Net.request(build(page), headers: headers)
                let html = r.text
                if r.status == 403 || html.contains("百度安全验证") { blocked = true; break outer }
                var got = 0
                let blocks = Rx.all("<div[^>]*class=\"s_post\"[^>]*>(.*?)(?=<div[^>]*class=\"s_post\"|<div[^>]*class=\"pager)", html, .dotMatchesLineSeparators)
                for b in blocks {
                    let block = b[1]
                    guard let tm = Rx.first("<a[^>]*href=\"([^\"]*)\"[^>]*class=\"[^\"]*bluelink[^\"]*\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators)
                            ?? Rx.first("<a[^>]*href=\"(/p/\\d+[^\"]*)\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators) else { continue }
                    var link = tm[1].trimmed
                    if link.hasPrefix("/") { link = "https://tieba.baidu.com" + link }
                    let title = Net.htmlUnescape(tm[2].stripTags)
                    if title.isEmpty || seen.contains(link) { continue }
                    let forum = Rx.first("<a[^>]*class=\"[^\"]*p_forum[^\"]*\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators)?[1].stripTags ?? ""
                    if label == "同名吧" && !forum.isEmpty && forum != kw { continue }
                    seen.insert(link); got += 1
                    let content = Rx.first("<div[^>]*class=\"p_content\"[^>]*>(.*?)</div>", block, .dotMatchesLineSeparators)?[1].stripTags ?? ""
                    let author = Rx.first("<a[^>]*class=\"[^\"]*p_author[^\"]*\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators)?[1].stripTags
                        ?? Rx.first("<a[^>]*href=\"/home/main[^\"]*\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators)?[1].stripTags ?? ""
                    var time = Rx.first("(\\d{4}-\\d{1,2}-\\d{1,2}\\s*\\d{2}:\\d{2})", block)?[1] ?? ""
                    if time.isEmpty, let m = Rx.first("(\\d{4})年(\\d{1,2})月(\\d{1,2})日", block) { time = "\(m[1])-\(m[2])-\(m[3])" }
                    let replies = Double(Rx.first("回复\\s*[:：]?\\s*(\\d+)", block)?[1] ?? "0") ?? 0
                    rs.append(item(id: "tieba_\(stableHash(link))", title: title, content: Net.htmlUnescape(content).prefixStr(200), author: author, url: link,
                                   comments: replies, created: time, platform: "百度贴吧", method: "贴吧搜索(\(label))"))
                }
                if got == 0 { break }
            }
        }
        if !rs.isEmpty { return Outcome(results: Array(rs.prefix(20)), method: "贴吧搜索") }
        let fb = await baiduSite("tieba.baidu.com", kw, platform: "百度贴吧", prefix: "tieba")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        return Outcome(error: blocked ? "贴吧触发百度安全验证\(ck.isEmpty ? "（建议登录获取 BDUSS）" : "")" : "无结果", method: "贴吧搜索")
    }

    // MARK: 快手（GraphQL visionSearchPhoto；失败时 WebView 拦截）
    static func ksItem(_ p: JSON, method: String) -> JSON? {
        let id = p["id"].s
        if id.isEmpty { return nil }
        let cap = p["caption"].s
        return item(id: "ks_\(id)", title: cap.prefixStr(50), content: cap.prefixStr(200), author: p["user"]["name"].s,
                    url: p["webUrl"].truthy ? p["webUrl"].s : "https://www.kuaishou.com/short-video/\(id)",
                    likes: p["likeCount"].num + p["viewCount"].num, comments: p["commentCount"].num,
                    created: p["timestamp"].num > 0 ? Tm.fromUnix(p["timestamp"].num) : "", platform: "快手", method: method)
    }

    static func kuaishou(_ kw: String) async -> Outcome {
        let ck = CookieVault.header("kuaishou")
        let payload: [String: Any] = [
            "operationName": "visionSearchPhoto",
            "variables": ["keyword": kw, "pcursor": "", "page": "search"],
            "query": "query visionSearchPhoto($keyword: String, $pcursor: String, $page: String) { visionSearchPhoto(keyword: $keyword, pcursor: $pcursor, page: $page) { feeds { photo { id caption likeCount viewCount commentCount timestamp webUrl user { name } } } } }",
        ]
        var err: String?
        if !ck.isEmpty, let body = try? JSONSerialization.data(withJSONObject: payload) {
            do {
                let r = try await Net.request("https://www.kuaishou.com/graphql", method: "POST",
                                              headers: ["Content-Type": "application/json", "Referer": "https://www.kuaishou.com/search/video?searchKey=" + Net.q(kw), "Origin": "https://www.kuaishou.com", "Accept": "application/json", "Cookie": ck], body: body)
                let feeds = r.json["data"]["visionSearchPhoto"]["feeds"].array
                let rs = feeds.prefix(20).compactMap { ksItem($0["photo"], method: "快手GraphQL API") }
                if !rs.isEmpty { return Outcome(results: rs, method: "快手GraphQL") }
                err = "快手API返回异常: result=\(r.json["data"]["visionSearchPhoto"]["result"].s.isEmpty ? r.json["result"].s : r.json["data"]["visionSearchPhoto"]["result"].s)"
            } catch { err = error.localizedDescription }
        }
        if !(await inBackground()) {
            let out = await WebCapture.run(url: "https://www.kuaishou.com/search/video?searchKey=\(Net.q(kw))", siteID: "kuaishou", cookieID: "kuaishou",
                                           patterns: ["/graphql"], domScript: nil, desktop: true, timeout: 20)
            var seen = Set<String>(), rs: [JSON] = []
            for c in out.captured {
                for f in c.body["data"]["visionSearchPhoto"]["feeds"].array {
                    if let x = ksItem(f["photo"], method: "快手WebView(接口拦截)"), !seen.contains(x["id"].s) { seen.insert(x["id"].s); rs.append(x) }
                }
            }
            if !rs.isEmpty { return Outcome(results: rs, method: "快手WebView") }
        }
        let fb = await baiduSite("kuaishou.com", kw, platform: "快手", prefix: "ks")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        return Outcome(error: err ?? (ck.isEmpty ? "未登录快手（需 did / userId）" : "无结果"), method: "快手")
    }

    // MARK: 今日头条（API → WebView 页面解析 → Bing 降级）
    static let toutiaoDom = """
    (function(){ var out=[], seen={}; document.querySelectorAll('a').forEach(function(a){
      var t = (a.innerText||'').replace(/\\s+/g,' ').trim(); var h = a.href || '';
      if (t.length < 8 || t.length > 120) return;
      var u = h; var m = h.match(/[?&]url=([^&]+)/); if (m) { try { u = decodeURIComponent(m[1]); } catch(e){} }
      if (!/toutiao\\.com\\/(article|group|a\\d|w\\/|video)|toutiaoapi\\.com/.test(u)) return;
      if (seen[u]) return; seen[u] = 1;
      var box = a.closest('[class*=result]') || a.parentElement; var c = box ? (box.innerText||'').replace(/\\s+/g,' ').slice(0, 220) : '';
      out.push({url: u, title: t, content: c}); }); return JSON.stringify(out.slice(0, 25)); })()
    """

    static func toutiao(_ kw: String) async -> Outcome {
        if let j = try? await Net.json("https://www.toutiao.com/api/search/content/?keyword=\(Net.q(kw))&offset=0&count=20&cur_tab=1&from=search_tab&pd=synthesis",
                                       headers: ["User-Agent": Net.mobileUA, "Referer": "https://www.toutiao.com/search/?keyword=\(Net.q(kw))", "Cookie": CookieVault.header("toutiao"), "X-Requested-With": "XMLHttpRequest"], timeout: 10) {
            let rs: [JSON] = j["data"].array.compactMap { it in
                let title = (it["title"].truthy ? it["title"].s : it["abstract"].s).stripTags
                if title.isEmpty { return nil }
                let gid = it["group_id"].truthy ? it["group_id"].s : it["item_id"].s
                var url = it["article_url"].truthy ? it["article_url"].s : it["url"].s
                if url.isEmpty && !gid.isEmpty { url = "https://www.toutiao.com/article/\(gid)/" }
                let ts = it["publish_time"].truthy ? it["publish_time"].num : it["behot_time"].num
                return item(id: "tt_\(stableHash(url + title))", title: title, content: it["abstract"].s.stripTags.prefixStr(200), author: it["media_name"].str(it["source"].s), url: url,
                            likes: it["like_count"].truthy ? it["like_count"].num : it["digg_count"].num, comments: it["comment_count"].num, shares: it["share_count"].num,
                            created: ts > 0 ? Tm.fromUnix(ts) : "", platform: "今日头条", method: "头条搜索API")
            }
            if !rs.isEmpty { return Outcome(results: rs, method: "头条搜索API") }
        }
        if !(await inBackground()) {
            let out = await WebCapture.run(url: "https://so.toutiao.com/search?keyword=\(Net.q(kw))&pd=synthesis&source=input&dvpf=pc", siteID: "toutiao", cookieID: "toutiao",
                                           patterns: [], domScript: toutiaoDom, desktop: true, timeout: 14, settle: 4)
            let rs: [JSON] = out.dom.array.map { d in
                item(id: "tt_\(stableHash(d["url"].s))", title: d["title"].s, content: d["content"].s.prefixStr(200), author: "", url: d["url"].s, platform: "今日头条", method: "头条WebView(页面解析)")
            }
            if !rs.isEmpty { return Outcome(results: rs, method: "头条页面解析") }
        }
        if let xml = try? await Net.text("https://www.bing.com/search?q=" + Net.q("site:toutiao.com \(kw)") + "&format=rss&setlang=zh-cn", timeout: 10) {
            let rs = rss(xml, platform: "今日头条", method: "Bing降级搜索(site:toutiao.com)", requireHost: "toutiao.com")
            if !rs.isEmpty { return Outcome(results: rs, method: "Bing降级") }
        }
        return Outcome(error: "头条搜索无结果（可能触发风控）", method: "今日头条")
    }

    static func rss(_ xml: String, platform: String, method: String, requireHost: String? = nil) -> [JSON] {
        Rx.all("<item>(.*?)</item>", xml, .dotMatchesLineSeparators).compactMap { m in
            let it = m[1]
            let title = Net.htmlUnescape(Rx.first("<title>(.*?)</title>", it, .dotMatchesLineSeparators)?[1] ?? "").stripTags
            let link = Net.htmlUnescape(Rx.first("<link>(.*?)</link>", it, .dotMatchesLineSeparators)?[1] ?? "").trimmed
            if title.isEmpty || link.isEmpty { return nil }
            if let h = requireHost, !(URL(string: link)?.host ?? "").contains(h) { return nil }
            let desc = Net.htmlUnescape(Net.htmlUnescape(Rx.first("<description>(.*?)</description>", it, .dotMatchesLineSeparators)?[1] ?? "")).stripTags
            let pub = Rx.first("<pubDate>(.*?)</pubDate>", it)?[1] ?? ""
            var src = Net.htmlUnescape(Rx.first("<source[^>]*>(.*?)</source>", it)?[1] ?? Rx.first("<news:Source>(.*?)</news:Source>", it)?[1] ?? "")
            src = src.trimmed
            var t = title
            if !src.isEmpty && t.hasSuffix(" - " + src) { t = String(t.dropLast(src.count + 3)).trimmed }
            var created = ""
            if !pub.isEmpty {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                created = f.date(from: pub).map { Tm.full($0) } ?? pub
            }
            return item(id: "rss_\(stableHash(link))", title: t, content: desc.prefixStr(200), author: src, url: link, created: created, platform: platform,
                        method: src.isEmpty ? method : "\(method)(\(src))")
        }
    }

    // MARK: 豆瓣（搜索页解析）
    static func douban(_ kw: String) async throws -> Outcome {
        let r = try await Net.request("https://www.douban.com/search?q=\(Net.q(kw))&cat=", headers: ["Accept": "text/html", "Cookie": CookieVault.header("douban"), "Referer": "https://www.douban.com/"])
        let html = r.text
        var rs: [JSON] = []
        for b in Rx.all("<div\\s+class=\"result\"[^>]*>(.*?)(?=<div\\s+class=\"result\"|<div\\s+class=\"paginator|</body>)", html, .dotMatchesLineSeparators).prefix(20) {
            let block = b[1]
            guard let tm = Rx.first("<h3>.*?<a[^>]*href=\"([^\"]*)\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators) ?? Rx.first("<a[^>]*href=\"([^\"]*)\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators) else { continue }
            var link = Net.htmlUnescape(tm[1])
            if let m = Rx.first("[?&]url=([^&]+)", link), let d = m[1].removingPercentEncoding { link = d }
            let title = Net.htmlUnescape(tm[2].stripTags)
            if title.isEmpty { continue }
            var content = Net.htmlUnescape(Rx.first("<p[^>]*>(.*?)</p>", block, .dotMatchesLineSeparators)?[1].stripTags ?? "")
            let rating = Rx.first("<span\\s+class=\"rating_nums\">([\\d.]+)</span>", block)?[1] ?? ""
            if content.isEmpty && !rating.isEmpty { content = "评分: \(rating)" }
            let cast = Rx.first("<span\\s+class=\"subject-cast\">(.*?)</span>", block, .dotMatchesLineSeparators)?[1].stripTags ?? ""
            rs.append(item(id: "douban_\(stableHash(link))", title: title, content: content.prefixStr(200), author: cast, url: link, platform: "豆瓣", method: "豆瓣搜索"))
        }
        if !rs.isEmpty { return Outcome(results: rs, method: "豆瓣搜索") }
        let fb = await baiduSite("douban.com", kw, platform: "豆瓣", prefix: "douban")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        return Outcome(error: r.status == 403 || html.contains("sec.douban.com") ? "豆瓣风控拦截（可登录豆瓣后重试）" : "无结果", method: "豆瓣搜索")
    }

    // MARK: 微信公众号（搜狗微信）
    static func wechat(_ kw: String) async throws -> Outcome {
        let r = try await Net.request("https://weixin.sogou.com/weixin?type=2&query=\(Net.q(kw))&ie=utf8", headers: ["Accept": "text/html", "Referer": "https://weixin.sogou.com/"])
        let html = r.text
        var blocks = Rx.all("<div\\s+class=\"txt-box\">(.*?)</div>\\s*</div>", html, .dotMatchesLineSeparators).map { $0[1] }
        if blocks.isEmpty { blocks = Rx.all("<li[^>]*id=\"sogou_vr_\\d+_box_\\d+\"[^>]*>(.*?)</li>", html, .dotMatchesLineSeparators).map { $0[1] } }
        var rs: [JSON] = []
        for block in blocks.prefix(20) {
            guard let tm = Rx.first("<a[^>]*href=\"([^\"]*)\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators) else { continue }
            var link = Net.htmlUnescape(tm[1].trimmed)
            if link.hasPrefix("/") { link = "https://weixin.sogou.com" + link }
            let title = Net.htmlUnescape(tm[2].stripTags)
            if title.isEmpty { continue }
            let content = Net.htmlUnescape(Rx.first("<p\\s+class=\"[^\"]*txt-info[^\"]*\"[^>]*>(.*?)</p>", block, .dotMatchesLineSeparators)?[1].stripTags ?? "")
            let author = (Rx.first("<a[^>]*class=\"[^\"]*account[^\"]*\"[^>]*>(.*?)</a>", block, .dotMatchesLineSeparators) ?? Rx.first("<span\\s+class=\"[^\"]*all-time-y2[^\"]*\"[^>]*>(.*?)</span>", block, .dotMatchesLineSeparators))?[1].stripTags ?? ""
            let ts = Double(Rx.first("timeConvert\\(['\"](\\d+)['\"]\\)", block)?[1] ?? "") ?? 0
            rs.append(item(id: "wechat_\(stableHash(link))", title: title, content: content.prefixStr(200), author: author, url: link,
                           created: ts > 0 ? Tm.fromUnix(ts) : "", platform: "微信公众号", method: "搜狗微信搜索"))
        }
        if !rs.isEmpty { return Outcome(results: rs, method: "搜狗微信") }
        let fb = await baiduSite("mp.weixin.qq.com", kw, platform: "微信公众号", prefix: "wechat")
        if !fb.isEmpty { return Outcome(results: fb, method: "百度降级") }
        return Outcome(error: html.contains("antispider") || r.finalBlocked ? "搜狗微信触发验证码" : "无结果", method: "搜狗微信")
    }

    // MARK: 新闻（Google News RSS + Bing News RSS）
    static func news(_ kw: String) async -> Outcome {
        async let g = try? Net.text("https://news.google.com/rss/search?q=\(Net.q(kw))&hl=zh-CN&gl=CN&ceid=CN:zh-Hans", headers: ["User-Agent": "Mozilla/5.0"], timeout: 8)
        async let b = try? Net.text("https://www.bing.com/news/search?q=\(Net.q(kw))&format=rss&cc=cn&setlang=zh-hans", timeout: 10)
        let (gx, bx) = await (g, b)
        var seen = Set<String>(), rs: [JSON] = []
        for x in rss(gx ?? "", platform: "新闻媒体", method: "Google News") + rss(bx ?? "", platform: "新闻媒体", method: "Bing News") {
            let k = String(x["title"].s.trimmed.prefix(40))
            if seen.contains(k) { continue }
            seen.insert(k); rs.append(x)
        }
        if rs.isEmpty { return Outcome(error: gx == nil && bx == nil ? "新闻源均不可达" : "无结果", method: "新闻RSS") }
        return Outcome(results: rs, method: "新闻RSS")
    }

    // MARK: Twitter/X（WebView 拦截 SearchTimeline）
    static func twitter(_ kw: String) async -> Outcome {
        if !CookieVault.has("twitter") { return Outcome(error: "未登录 X（缺少 auth_token/ct0）", method: "X WebView") }
        if await inBackground() { return Outcome(error: "后台运行时跳过（X 需前台 WebView）", method: "X WebView") }
        let out = await WebCapture.run(url: "https://x.com/search?q=\(Net.q(kw))&src=typed_query&f=live", siteID: "twitter", cookieID: "twitter",
                                       patterns: ["SearchTimeline"], domScript: nil, desktop: false, timeout: 22)
        var rs: [JSON] = [], seen = Set<String>()
        func walk(_ j: JSON) {
            switch j {
            case .object(let o):
                if let leg = o["legacy"], leg["full_text"].truthy, leg["id_str"].truthy {
                    let id = leg["id_str"].s
                    if !seen.contains(id) {
                        seen.insert(id)
                        let user = o["core"]?["user_results"]["result"]
                        let sn = user?["legacy"]["screen_name"].str(user?["core"]["screen_name"].s ?? "") ?? ""
                        let t = Net.htmlUnescape(leg["full_text"].s)
                        rs.append(item(id: id, title: t.prefixStr(50), content: t.prefixStr(200), author: sn, url: "https://x.com/\(sn.isEmpty ? "i" : sn)/status/\(id)",
                                       likes: leg["favorite_count"].num, comments: leg["reply_count"].num, shares: leg["retweet_count"].num,
                                       created: leg["created_at"].s, platform: "Twitter/X", method: "X WebView(接口拦截)"))
                    }
                }
                for v in o.values { walk(v) }
            case .array(let a): for v in a { walk(v) }
            default: break
            }
        }
        for c in out.captured { walk(c.body) }
        if rs.isEmpty { return Outcome(error: "未拦截到 X 搜索结果（网络或登录问题）", method: "X WebView") }
        return Outcome(results: rs, method: "X WebView")
    }
}

extension Net.Resp {
    var finalBlocked: Bool { status == 302 || status == 403 }
}
