import Foundation

// MARK: - 预警

enum Alerts {
    static let store = Store.shared
    static let file = "alerts/pending.json"
    static let states = ["new", "verified", "responded", "monitoring", "closed"]
    static let labels: [String: String] = ["new": "新预警", "verified": "已核实", "responded": "已响应", "monitoring": "观察中", "closed": "已关闭"]

    static func key(_ a: JSON) -> String { a["clusterKey"].truthy ? a["clusterKey"].s : "\(a["slug"].s):\(a["status"].s):\(a["statusText"].s)" }

    static func checkAndWrite(_ slug: String, _ s: JSON, name: String) {
        guard s["status"].s == "alert" else { return }
        let now = Tm.nowMs
        var sent = store.read("alerts/last-sent.json")
        if now - sent[slug].num < 30 * 60_000 { return }
        sent[slug] = JSON(now)
        store.write("alerts/last-sent.json", sent)
        let topic = s["hotTopics"].strings.prefix(2).joined(separator: "|")
        let alert: JSON = [
            "slug": JSON(slug), "name": JSON(name), "status": s["status"], "statusText": s["statusText"], "summary": s["summary"],
            "reasons": s["reasons"], "confidenceReasons": s["confidenceReasons"], "actionHints": s["actionHints"],
            "priority": s["priority"], "sentiment": s["sentiment"], "hotTopics": s["hotTopics"], "baseline": s["baseline"],
            "confidence": JSON(s["confidence"].str("C")), "confidenceScore": s["confidenceScore"],
            "riskConfidence": s["riskConfidence"], "riskConfidenceScore": s["riskConfidenceScore"],
            "dataConfidence": s["dataConfidence"], "dataConfidenceScore": s["dataConfidenceScore"],
            "clusterKey": JSON("\(slug):\(s["status"].s):\(s["statusText"].s):\(topic.isEmpty ? "no_topic" : topic)"),
            "createdAt": JSON(Tm.iso()), "workflowStatus": "new", "workflowHistory": [],
        ]
        store.update(file) { p in
            var arr = p.array
            arr.append(alert)
            p = JSON(Array(arr.suffix(50)))
        }
        LocalBus.shared.global("alert-written", ["slug": JSON(slug), "name": JSON(name)])
    }

    static func notifyP0(slug: String, name: String, p0: [JSON], confidence: String?) {
        LocalBus.shared.global("alert", ["slug": JSON(slug), "name": JSON(name), "level": "P0", "count": JSON(p0.count), "confidence": JSON(confidence)])
    }

    static func merge(_ g: inout JSON, with a: JSON, slugLevel: Bool) {
        g["mergedCount"] = JSON(g["mergedCount"].int + max(1, a["mergedCount"].int))
        g["pinned"] = JSON(g["pinned"].bool || a["pinned"].bool)
        if Tm.parseMs(a["createdAt"]) > Tm.parseMs(g["createdAt"]) {
            g["createdAt"] = a["createdAt"]
            var keys = ["summary", "reasons", "confidenceReasons", "actionHints", "priority", "sentiment", "hotTopics", "confidence", "riskConfidence", "dataConfidence"]
            if slugLevel { keys += ["statusText", "alertKey"] }
            for k in keys where a[k].truthy { g[k] = a[k] }
            for k in ["confidenceScore", "riskConfidenceScore", "dataConfidenceScore"] { g[k] = JSON(max(a[k].num, g[k].num)) }
        }
    }

    static func pending() -> JSON {
        let now = Tm.nowMs
        let raw = store.read(file).array.filter { a in
            if a["handledAt"].truthy { return false }
            if a["snoozeUntil"].truthy && Tm.parseMs(a["snoozeUntil"]) > now { return false }
            return true
        }
        var order: [String] = [], groups: [String: JSON] = [:]
        for a in raw {
            let k = key(a)
            if var g = groups[k] { merge(&g, with: a, slugLevel: false); groups[k] = g }
            else { var x = a; x["alertKey"] = JSON(k); x["mergedCount"] = 1; groups[k] = x; order.append(k) }
        }
        var sOrder: [String] = [], bySlug: [String: JSON] = [:]
        for k in order {
            let item = groups[k]!
            let sk = item["slug"].str("unknown")
            if var cur = bySlug[sk] { merge(&cur, with: item, slugLevel: true); bySlug[sk] = cur }
            else { bySlug[sk] = item; sOrder.append(sk) }
        }
        let names = Dictionary(Engine.keywords().map { ($0["slug"].s, $0["name"].s) }, uniquingKeysWith: { a, _ in a })
        var out: [JSON] = sOrder.map { sk in
            var x = bySlug[sk]!
            x["name"] = JSON(x["name"].truthy ? x["name"].s : (names[sk] ?? sk))
            x["confidence"] = JSON(x["confidence"].str("C"))
            x["riskConfidence"] = JSON(x["riskConfidence"].str(x["confidence"].s))
            x["dataConfidence"] = JSON(x["dataConfidence"].str(x["confidence"].s))
            for k in ["reasons", "confidenceReasons", "actionHints", "workflowHistory"] where !x[k].isArray { x[k] = [] }
            if !x["alertKey"].truthy { x["alertKey"] = JSON(key(x)) }
            x["workflowStatus"] = JSON(x["workflowStatus"].str("new"))
            return x
        }
        out.sort { a, b in
            if a["pinned"].bool != b["pinned"].bool { return a["pinned"].bool }
            return Tm.parseMs(a["createdAt"]) > Tm.parseMs(b["createdAt"])
        }
        return JSON(out)
    }

    static func action(_ body: JSON) throws -> JSON {
        let action = body["action"].s.trimmed, ak = body["alertKey"].s.trimmed, slug = body["slug"].s.trimmed
        let minutes = max(1, body["minutes"].truthy ? body["minutes"].i : 30)
        if action.isEmpty { throw APIError(status: 400, message: "缺少 action") }
        if ak.isEmpty && slug.isEmpty { throw APIError(status: 400, message: "缺少 alertKey 或 slug") }
        guard ["ack", "snooze", "pin"].contains(action) else { throw APIError(status: 400, message: "不支持的 action") }
        func hit(_ a: JSON) -> Bool { (!ak.isEmpty && key(a) == ak) || (!slug.isEmpty && a["slug"].s == slug) }
        store.update(file) { p in
            var arr = p.array
            switch action {
            case "ack": arr = arr.filter { !hit($0) }
            case "snooze":
                let until = Tm.isoMs(Tm.nowMs + Double(minutes) * 60000)
                for i in arr.indices where hit(arr[i]) { arr[i]["snoozeUntil"] = JSON(until) }
            default:
                for i in arr.indices where hit(arr[i]) { arr[i]["pinned"] = true }
            }
            p = JSON(arr)
        }
        if action == "pin" && !slug.isEmpty { Engine.locked { Engine.priorityBoosts[slug] = Tm.nowMs + 600_000 } }
        store.update("alert-behavior.json") { b in
            var arr = b.array
            arr.append(["action": JSON(action), "slug": JSON(slug), "confidence": JSON(body["confidence"].str("C")), "status": JSON(body["status"].s), "riskScore": JSON(body["confidenceScore"].num), "at": JSON(Tm.iso())])
            b = JSON(Array(arr.suffix(200)))
        }
        Logs.audit("alert_action", "预警操作: \(action) on \(slug)")
        return ["success": true, "action": JSON(action), "affected": true]
    }

    static func workflow(_ body: JSON) throws -> JSON {
        let ak = body["alertKey"].s.trimmed, slug = body["slug"].s.trimmed, target = body["status"].s.trimmed, note = body["note"].s.trimmed
        if ak.isEmpty && slug.isEmpty { throw APIError(status: 400, message: "缺少 alertKey 或 slug") }
        guard states.contains(target) else { throw APIError(status: 400, message: "无效状态，可选: " + states.joined(separator: "/")) }
        var affected = 0
        store.update(file) { p in
            var arr = p.array
            for i in arr.indices where (!ak.isEmpty && key(arr[i]) == ak) || (!slug.isEmpty && arr[i]["slug"].s == slug) {
                var h = arr[i]["workflowHistory"].array
                h.append(["from": JSON(arr[i]["workflowStatus"].str("new")), "to": JSON(target), "at": JSON(Tm.iso()), "note": JSON(note)])
                arr[i]["workflowHistory"] = JSON(Array(h.suffix(20)))
                arr[i]["workflowStatus"] = JSON(target)
                affected += 1
            }
            p = JSON(arr)
        }
        Logs.audit("alert_workflow", "预警工作流: \(target) on \(slug.isEmpty ? ak : slug)\(note.isEmpty ? "" : " - " + note)")
        return ["success": true, "affected": JSON(affected), "targetStatus": JSON(target), "label": JSON(labels[target] ?? target)]
    }

    static func workflowStats() -> JSON {
        var st: [String: JSON] = [:]
        for s in states { st[s] = ["count": 0, "label": JSON(labels[s]!)] }
        let arr = store.read(file).array
        for a in arr {
            let ws = states.contains(a["workflowStatus"].s) ? a["workflowStatus"].s : "new"
            st[ws]!["count"] = JSON(st[ws]!["count"].int + 1)
        }
        return ["stats": JSON(st), "total": JSON(arr.count), "states": JSON(states), "labels": JSON(labels.mapValues { JSON($0) })]
    }
}

// MARK: - 追踪

enum Tracking {
    static let store = Store.shared
    static func all(_ dir: String) -> [JSON] {
        store.list("tracking/\(dir)").filter { $0.hasSuffix(".json") }.map { store.read("tracking/\(dir)/\($0)") }.filter { $0.isObject }
    }
    static func rid() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)) }

    static func lifecycle(_ snaps: [JSON]) -> String {
        if snaps.count < 2 { return "rising" }
        let v = snaps.map { $0["likes"].num + $0["comments"].num + $0["shares"].num }
        let last = v[v.count - 1], prev = v[v.count - 2]
        if prev == 0 && last == 0 { return "dead" }
        let delta = last - prev
        let pct = prev > 0 ? delta / prev * 100 : (last > 0 ? 999 : 0)
        if snaps[snaps.count - 1]["ts"].num - snaps[snaps.count - 2]["ts"].num > 86_400_000 && delta <= 0 { return "dead" }
        if pct > 200 { return "exploding" }
        if pct > 10 { return "rising" }
        if pct < -10 { return "declining" }
        return "stable"
    }

    static func addContent(_ b: JSON) throws -> JSON {
        let url = b["url"].s, postId = b["postId"].s
        if url.isEmpty && postId.isEmpty { throw APIError(status: 400, message: "需要提供 url 或 postId") }
        let active = all("content").filter { $0["status"].s == "active" }
        if active.count >= 20 { throw APIError(status: 400, message: "最多同时追踪 20 条内容") }
        if active.contains(where: { (!url.isEmpty && $0["url"].s == url) || (!postId.isEmpty && $0["postId"].s == postId) }) { throw APIError(status: 400, message: "该内容已在追踪中") }
        let id = "track_" + rid()
        let now = Tm.iso()
        let fromSlug = b["fromSlug"].s
        let kw = fromSlug.isEmpty ? nil : Engine.keyword(fromSlug)
        var d: JSON = ["id": JSON(id), "url": JSON(url), "platform": JSON(b["platform"].s), "postId": JSON(postId), "title": JSON(b["title"].s.prefixStr(200)),
                       "author": JSON(b["author"].s.prefixStr(50)), "createdAt": JSON(now), "trackedAt": JSON(now), "status": "active", "snapshots": [],
                       "lifecycle": "rising", "fromKeyword": JSON(kw?["name"].s ?? ""), "fromSlug": JSON(fromSlug)]
        if let s = snapshot(d) { d["snapshots"] = [s] }
        store.write("tracking/content/\(id).json", d)
        return ["success": true, "trackId": JSON(id), "data": d]
    }

    static func snapshot(_ t: JSON) -> JSON? {
        let slugs = t["fromSlug"].truthy ? [t["fromSlug"].s] : Engine.keywords().map { $0["slug"].s }
        for slug in slugs {
            for d in store.resultDates(slug).prefix(3) {
                for r in store.dayResults(slug, d) {
                    if (t["url"].truthy && r["url"].s == t["url"].s) || (t["postId"].truthy && r["id"].s == t["postId"].s) {
                        return ["ts": JSON(Tm.nowMs), "likes": JSON(r["likes"].i), "comments": JSON(r["comments"].i), "shares": JSON(r["shares"].i)]
                    }
                }
            }
        }
        return nil
    }

    static func takeSnapshot(_ id: String, force: Bool) throws -> JSON {
        let rel = "tracking/content/\(id).json"
        var d = store.read(rel)
        if !d.isObject { throw APIError(status: 404, message: "追踪不存在") }
        if d["status"].s != "active" { throw APIError(status: 400, message: "追踪已停止") }
        if !force, let last = d["snapshots"].array.last, Tm.nowMs - last["ts"].num < 3_600_000 { throw APIError(status: 429, message: "快照频率过高，每小时最多一次") }
        guard let s = snapshot(d) else { return ["success": false, "message": "未能从搜索结果中匹配到该内容的最新数据"] }
        var snaps = d["snapshots"].array
        snaps.append(s)
        d["snapshots"] = JSON(snaps)
        d["lifecycle"] = JSON(lifecycle(snaps))
        store.write(rel, d)
        return ["success": true, "snapshot": s, "lifecycle": d["lifecycle"]]
    }

    static func autoSnapshot() {
        for t in all("content") where t["status"].s == "active" {
            if let last = t["snapshots"].array.last, Tm.nowMs - last["ts"].num < 3_600_000 { continue }
            _ = try? takeSnapshot(t["id"].s, force: true)
        }
    }

    static func addCreator(_ b: JSON) throws -> JSON {
        let name = b["name"].s.trimmed
        if name.isEmpty { throw APIError(status: 400, message: "请输入人物名称") }
        let active = all("creators").filter { $0["status"].s == "active" }
        if active.count >= 10 { throw APIError(status: 400, message: "最多同时追踪 10 个人物") }
        if active.contains(where: { $0["name"].s == name }) { throw APIError(status: 400, message: "该人物已在追踪中") }
        let id = "creator_" + rid()
        let d: JSON = ["id": JSON(id), "name": JSON(name.prefixStr(50)),
                       "platforms": JSON(b["platforms"].array.prefix(10).map { p -> JSON in
                           ["platform": JSON(p["platform"].s.prefixStr(20)), "accountName": JSON(p["accountName"].s.prefixStr(50)), "accountId": JSON(p["accountId"].s.prefixStr(50))]
                       }),
                       "trackedAt": JSON(Tm.iso()), "status": "active", "lastPosts": [], "checkInterval": 3600000]
        store.write("tracking/creators/\(id).json", d)
        return ["success": true, "creatorId": JSON(id), "data": d]
    }

    static func stop(_ dir: String, _ id: String) throws -> JSON {
        let rel = "tracking/\(dir)/\(id).json"
        var d = store.read(rel)
        if !d.isObject { throw APIError(status: 404, message: dir == "content" ? "追踪不存在" : "人物追踪不存在") }
        d["status"] = "stopped"; d["stoppedAt"] = JSON(Tm.iso())
        store.write(rel, d)
        return ["success": true]
    }

    static func list(_ dir: String) -> JSON {
        JSON(all(dir).filter { $0["status"].s == "active" }.sorted { $0["trackedAt"].s > $1["trackedAt"].s })
    }

    static func stats() -> JSON {
        let c = all("content").filter { $0["status"].s == "active" }, p = all("creators").filter { $0["status"].s == "active" }
        return ["contentCount": JSON(c.count), "creatorCount": JSON(p.count), "explodingCount": JSON(c.filter { $0["lifecycle"].s == "exploding" }.count), "maxContent": 20, "maxCreators": 10]
    }
}

// MARK: - 情感校准学习

enum Learning {
    static let store = Store.shared
    static let file = "sentiment-corrections.json"
    private static var cache: [String: String]?
    private static let lock = NSLock()

    static func correctedSentiment(title: String) -> String? {
        let t = title.trimmed
        if t.count < 6 { return nil }
        lock.lock(); defer { lock.unlock() }
        if cache == nil {
            var m: [String: String] = [:]
            for c in store.read(file).array where c["title"].s.count >= 6 { m[c["title"].s] = c["correctedSentiment"].s }
            cache = m
        }
        return cache?[String(t.prefix(100))]
    }

    static func correct(_ b: JSON) throws -> JSON {
        let rid = b["resultId"].s, cs = b["correctedSentiment"].s, slug = b["slug"].s
        if rid.isEmpty || cs.isEmpty { throw APIError(status: 400, message: "缺少参数") }
        guard ["正面", "负面", "中性"].contains(cs) else { throw APIError(status: 400, message: "无效的情感标注") }
        var total = 0
        store.update(file) { c in
            var arr = c.array
            arr.append(["resultId": JSON(rid), "slug": JSON(slug), "originalSentiment": JSON(b["originalSentiment"].s), "correctedSentiment": JSON(cs),
                        "title": JSON(b["title"].s.prefixStr(100)), "content": JSON(b["content"].s.prefixStr(200)), "createdAt": JSON(Tm.iso())])
            arr = Array(arr.suffix(500))
            total = arr.count
            c = JSON(arr)
        }
        lock.lock(); cache = nil; lock.unlock()
        if !slug.isEmpty {
            for d in store.resultDates(slug) {
                var rs = store.dayResults(slug, d)
                if let i = rs.firstIndex(where: { $0["id"].s == rid }) {
                    rs[i]["sentiment"] = JSON(cs); rs[i]["_correctedAt"] = JSON(Tm.iso())
                    store.writeDay(slug, d, rs)
                    break
                }
            }
        }
        Logs.audit("sentiment_correct", "情感校准: \(b["originalSentiment"].s)→\(cs) (\(slug))")
        return ["success": true, "totalCorrections": JSON(total)]
    }

    static func stats() -> JSON {
        let arr = store.read(file).array
        var by: [String: Int] = [:]
        for c in arr { by["\(c["originalSentiment"].s)→\(c["correctedSentiment"].s)", default: 0] += 1 }
        return ["total": JSON(arr.count), "byType": JSON(by)]
    }
}

// MARK: - 日志

enum Logs {
    static func audit(_ action: String, _ detail: String) {
        Store.shared.update("audit-log.json") { l in
            var arr = l.array
            arr.append(["action": JSON(action), "detail": JSON(detail), "ip": "本机", "ua": "iOS", "at": JSON(Tm.iso())])
            l = JSON(Array(arr.suffix(500)))
        }
    }
    static func error(_ source: String, _ message: String) {
        Store.shared.update("error-log.json") { l in
            var arr = l.array
            arr.append(["source": JSON(source), "message": JSON(message.prefixStr(300)), "error": JSON(message.prefixStr(300)), "at": JSON(Tm.iso()), "time": JSON(Tm.iso())])
            l = JSON(Array(arr.suffix(200)))
        }
    }
}

// MARK: - 评论采集（collect_comments.py：微博 / B站 / 知乎 原生 API）

enum Comments {
    static let store = Store.shared
    static let pos = ["支持", "喜欢", "棒", "好看", "厉害", "加油", "期待", "优秀", "帅", "美", "可爱", "牛", "赞", "爱", "感动", "开心", "幸福", "温暖", "精彩", "完美",
                      "好听", "好棒", "太好了", "真好", "不错", "给力", "绝了", "神仙", "宝藏", "高级", "惊艳", "震撼", "佩服", "敬佩", "感谢", "谢谢", "辛苦了", "努力",
                      "进步", "成长", "实力", "才华", "天赋", "认真", "专业", "用心", "暖心"]
    static let neg = ["失望", "差", "烂", "翻车", "恶心", "讨厌", "垃圾", "无语", "尴尬", "塌房", "难看", "丑", "假", "装", "做作", "虚伪", "恶臭", "油腻", "低级", "无聊",
                      "骗", "黑", "喷", "骂", "滚", "恨", "怒", "气", "烦", "吐了", "抄袭", "洗白", "炒作", "营销", "买热搜", "水军", "控评", "资源咖"]
    static let stop: Set<String> = ["的", "了", "是", "在", "我", "有", "和", "就", "不", "人", "都", "一", "一个", "上", "也", "很", "到", "说", "要", "去", "你", "会", "着", "没有",
                                    "看", "好", "自己", "这", "他", "她", "它", "们", "那", "什么", "怎么", "为什么", "吗", "呢", "吧", "啊", "哦", "嗯", "哈", "呀", "哎", "嘿",
                                    "这个", "那个", "还是", "但是", "因为", "所以", "如果", "虽然", "可以", "已经", "可能", "应该", "觉得", "知道", "感觉", "真的", "其实", "然后",
                                    "而且", "或者", "还有", "比较", "非常", "特别", "一直", "一样", "一下", "没什么", "不是", "不会", "不能", "不要", "不过", "不了", "不太",
                                    "哈哈", "哈哈哈", "嘻嘻", "呜呜", "啦啦", "嘿嘿"]

    static func sentiment(_ t: String) -> String {
        let p = pos.filter { t.contains($0) }.count, n = neg.filter { t.contains($0) }.count
        return p > n ? "positive" : n > p ? "negative" : "neutral"
    }

    static func summary(_ cs: [JSON]) -> JSON {
        if cs.isEmpty { return ["total": 0, "sentiment": ["positive": 0, "neutral": 0, "negative": 0], "sentimentPercent": ["positive": 0, "neutral": 0, "negative": 0], "hotComments": [], "keywords": []] }
        var s: [String: Int] = ["positive": 0, "neutral": 0, "negative": 0]
        for c in cs { s[c["sentiment"].s, default: 0] += 1 }
        let tot = Double(cs.count)
        var wc: [String: Int] = [:]
        for c in cs { for m in Rx.all("[\\u4e00-\\u9fa5]{2,6}", c["content"].s) where !stop.contains(m[0]) { wc[m[0], default: 0] += 1 } }
        return ["total": JSON(cs.count), "sentiment": JSON(s), "sentimentPercent": JSON(s.mapValues { Num.jsRound(Double($0) / tot * 100) }),
                "hotComments": JSON(Array(cs.sorted { $0["likes"].num > $1["likes"].num }.prefix(5))),
                "keywords": JSON(wc.sorted { $0.value > $1.value }.prefix(20).map { ["word": JSON($0.key), "count": JSON($0.value)] as JSON })]
    }

    static func detect(_ url: String, platform: String) -> (String?, String?) {
        if let m = Rx.first("weibo\\.c(?:om|n)/(?:detail/|status/|\\d+/)(\\w+)", url) { return ("weibo", m[1]) }
        if let m = Rx.first("bilibili\\.com/video/((?:av|BV)\\w+)", url) { return ("bilibili", m[1]) }
        if let m = Rx.first("zhihu\\.com/question/(\\d+)/answer/(\\d+)", url) { return ("zhihu", "\(m[1])/\(m[2])") }
        if let m = Rx.first("zhihu\\.com/answer/(\\d+)", url) { return ("zhihu", m[1]) }
        if let m = Rx.first("xiaohongshu\\.com/(?:explore|discovery/item)/(\\w+)", url) { return ("xhs", m[1]) }
        if let m = Rx.first("douyin\\.com/video/(\\d+)", url) { return ("douyin", m[1]) }
        let map = ["微博": "weibo", "知乎": "zhihu", "B站": "bilibili", "小红书": "xhs", "抖音": "douyin"]
        return (map[platform], nil)
    }

    static func fetch(platform: String, postId: String, limit: Int = 50) async throws -> [JSON] {
        var out: [JSON] = []
        switch platform {
        case "weibo":
            let ck = CookieVault.header("weibo_mobile")
            for page in 1...(limit / 10 + 1) where out.count < limit {
                let j = try await Net.json("https://m.weibo.cn/api/comments/show?id=\(postId)&page=\(page)", headers: ["Referer": "https://m.weibo.cn/", "Cookie": ck, "User-Agent": Net.mobileUA, "X-Requested-With": "XMLHttpRequest"])
                if j["ok"].int != 1 { if out.isEmpty { throw EngineError(message: "微博评论API返回异常: \(j["msg"].str("需要登录"))") }; break }
                let items = j["data"]["data"].array
                if items.isEmpty { break }
                for it in items where out.count < limit {
                    let t = it["text"].s.stripTags
                    if t.isEmpty { continue }
                    let likes = it["like_count"].truthy ? it["like_count"].num : it["like_counts"].num
                    out.append(["id": JSON(it["id"].s), "content": JSON(t), "author": JSON(it["user"]["screen_name"].str("匿名")), "likes": JSON(likes),
                                "replies": JSON(it["total_number"].num), "created_time": JSON(Tm.normalizeCreated(it["created_at"].s)), "sentiment": JSON(sentiment(t)), "is_hot": JSON(likes >= 50)])
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        case "bilibili":
            var oid = postId
            if postId.hasPrefix("BV") {
                let v = try await Net.json("https://api.bilibili.com/x/web-interface/view?bvid=\(postId)", headers: ["Referer": "https://www.bilibili.com/", "User-Agent": Net.pcUA, "Cookie": CookieVault.header("bilibili")])
                oid = v["data"]["aid"].s
                if oid.isEmpty { throw EngineError(message: "无法解析B站视频ID") }
            } else if postId.hasPrefix("av") { oid = String(postId.dropFirst(2)) }
            for pn in 1...(limit / 20 + 1) where out.count < limit {
                let j = try await Net.json("https://api.bilibili.com/x/v2/reply?type=1&oid=\(oid)&pn=\(pn)&ps=20&sort=2", headers: ["Referer": "https://www.bilibili.com/", "User-Agent": Net.pcUA, "Cookie": CookieVault.header("bilibili")])
                if j["code"].int != 0 { if out.isEmpty { throw EngineError(message: "B站评论API返回异常: \(j["message"].s)") }; break }
                let rs = j["data"]["replies"].array
                if rs.isEmpty { break }
                for it in rs where out.count < limit {
                    let t = it["content"]["message"].s.trimmed
                    if t.isEmpty { continue }
                    out.append(["id": JSON(it["rpid"].s), "content": JSON(t), "author": JSON(it["member"]["uname"].str("匿名")), "likes": JSON(it["like"].num), "replies": JSON(it["rcount"].num),
                                "created_time": JSON(it["ctime"].num > 0 ? Tm.fromUnix(it["ctime"].num) : ""), "sentiment": JSON(sentiment(t)), "is_hot": JSON(it["like"].num >= 50)])
                }
            }
        case "zhihu":
            let parts = postId.split(separator: "/").map(String.init)
            let aid = parts.last ?? postId
            var offset = 0
            for _ in 0..<(limit / 20 + 1) where out.count < limit {
                let url = parts.count == 2 ? "https://www.zhihu.com/api/v4/questions/\(parts[0])/answers/\(aid)/comments?limit=20&offset=\(offset)&order=reverse&status=open"
                    : "https://www.zhihu.com/api/v4/answers/\(aid)/comments?limit=20&offset=\(offset)&order=reverse&status=open"
                let j = try await Net.json(url, headers: ["Referer": "https://www.zhihu.com/", "User-Agent": Net.pcUA, "Cookie": CookieVault.header("zhihu")])
                let items = j["data"].array
                if items.isEmpty { if out.isEmpty && j["error"].isObject { throw EngineError(message: "知乎评论: \(j["error"]["message"].s)") }; break }
                for it in items where out.count < limit {
                    let t = it["content"].s.stripTags
                    if t.isEmpty { continue }
                    out.append(["id": JSON(it["id"].s), "content": JSON(t), "author": JSON(it["author"]["member"]["name"].str("匿名")), "likes": JSON(it["vote_count"].num),
                                "replies": JSON(it["child_comment_count"].num), "created_time": JSON(it["created_time"].num > 0 ? Tm.fromUnix(it["created_time"].num) : ""),
                                "sentiment": JSON(sentiment(t)), "is_hot": JSON(it["vote_count"].num >= 20)])
                }
                if j["paging"]["is_end"].bool { break }
                offset += 20
            }
        default:
            throw EngineError(message: "该平台暂不支持评论采集（支持：微博、B站、知乎）")
        }
        return out
    }

    static func safeId(_ s: String) -> String { Rx.replace("[^a-zA-Z0-9_\\-]", s, "_") }

    static func collect(slug: String, resultId: String, platform: String, postId: String, url: String, auto: Bool = false) async {
        let rel = "results/\(slug)/comments/\(safeId(resultId)).json"
        let (p0, id0) = detect(url, platform: platform)
        let plat = p0 ?? ""
        var pid = id0 ?? ""
        if pid.isEmpty && !postId.isEmpty { pid = postId.replacingOccurrences(of: "bili_", with: "") }
        do {
            guard !plat.isEmpty, !pid.isEmpty else { throw EngineError(message: "无法识别平台或帖子ID") }
            let cs = try await fetch(platform: plat, postId: pid)
            var out: JSON = ["platform": JSON(plat), "postId": JSON(pid), "url": JSON(url), "comments": JSON(cs), "summary": summary(cs), "resultId": JSON(resultId), "fetchedAt": JSON(Tm.iso())]
            if auto { out["autoCollected"] = true }
            store.write(rel, out)
        } catch {
            if auto { return }
            store.write(rel, ["resultId": JSON(resultId), "error": JSON("采集失败: " + error.localizedDescription.prefixStr(200)), "fetchedAt": JSON(Tm.iso()), "comments": [], "summary": summary([])])
        }
    }

    static func autoCollect(_ slug: String) async {
        let rs = store.dayResults(slug, Tm.day()).filter { $0.engagement >= 100 && $0["id"].truthy && $0["url"].truthy }
            .filter { ["微博", "B站", "知乎"].contains($0["platform"].s) }
            .sorted { $0.engagement > $1.engagement }
        var n = 0
        for r in rs where n < 3 {
            let rel = "results/\(slug)/comments/\(safeId(r["id"].s)).json"
            let ex = store.read(rel)
            if ex["fetchedAt"].truthy && Tm.nowMs - Tm.parseMs(ex["fetchedAt"]) < 6 * 3_600_000 { continue }
            await collect(slug: slug, resultId: r["id"].s, platform: r["platform"].s, postId: r["id"].s, url: r["url"].s, auto: true)
            n += 1
        }
    }
}
