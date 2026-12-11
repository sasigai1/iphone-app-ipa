import Foundation

/// 设备端“服务器”：按原 server.js 的 REST 路径在本机计算并返回同结构 JSON，
/// 使所有界面无需改动数据契约即可脱离后端运行。
enum LocalServer {
    static let store = Store.shared
    static let launchedAt = Date()

    static func handle(_ method: String, _ rawPath: String, query: [String: String], body: JSON) async throws -> JSON {
        var path = rawPath
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        let parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        guard parts.count >= 2, parts[0] == "api" else { throw APIError(status: 404, message: "接口不存在") }
        let p = Array(parts.dropFirst())
        let m = method.uppercased()

        switch (m, p.first ?? "") {
        // MARK: 关键词
        case ("GET", "keywords") where p.count == 1:
            return Engine.keywordList()
        case ("POST", "keywords") where p.count == 1:
            return try addKeyword(body)
        case ("GET", "keywords") where p.count == 2 && p[1] == "summaries":
            var out: [String: JSON] = [:]
            for kw in Engine.keywords() { out[kw["slug"].s] = Analysis.generateSummary(kw["slug"].s, kw) ?? Analysis.emptySummary("等待采集中") }
            return JSON(out)
        case ("DELETE", "keywords") where p.count == 2:
            return try deleteKeyword(p[1])
        case (_, "keywords") where p.count >= 3:
            return try await keywordRoute(m, slug: p[1], sub: Array(p.dropFirst(2)), query: query, body: body)

        case ("GET", "results") where p.count == 2:
            return try results(p[1], query: query)

        // MARK: 采集
        case ("POST", "refresh") where p.count == 2:
            let kw = try Engine.requireKeyword(p[1])
            try Engine.startManualRefresh(kw, body: body)
            return ["started": true, "slug": JSON(p[1])]
        case ("GET", "refresh-status") where p.count == 2:
            return Engine.jobStatus(Engine.locked { Engine.refreshJobs[p[1]] }, since: Int(query["since"] ?? "0") ?? 0)
        case ("POST", "custom-search") where p.count == 1:
            let kw = body["keyword"].s.trimmed
            if kw.isEmpty { throw APIError(status: 400, message: "请输入搜索词条") }
            let slug = "custom-" + String(Data(kw.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "").prefix(20)) + "-\(Int(Tm.nowMs))"
            try Engine.startCustomSearch(key: slug, term: kw, body: body, slugForPriority: nil)
            return ["started": true, "slug": JSON(slug)]
        case ("GET", "custom-search-status") where p.count == 1:
            guard let s = query["slug"] else { return ["refreshing": false] }
            return Engine.jobStatus(Engine.locked { Engine.customJobs[s] }, since: Int(query["since"] ?? "0") ?? 0)
        case ("POST", "custom-search") where p.count == 2:
            let kw = try Engine.requireKeyword(p[1])
            let term = body["searchTermOverride"].truthy ? body["searchTermOverride"].s : kw["name"].s
            try Engine.startCustomSearch(key: p[1], term: term, body: body, slugForPriority: p[1])
            return ["started": true, "slug": JSON(p[1])]
        case ("GET", "custom-search-status") where p.count == 2:
            return Engine.jobStatus(Engine.locked { Engine.customJobs[p[1]] }, since: Int(query["since"] ?? "0") ?? 0)
        case ("GET", "compare") where p.count == 1:
            let slugs = (query["slugs"] ?? "").split(separator: ",").map { String($0).trimmed }.filter { !$0.isEmpty }
            if slugs.isEmpty { throw APIError(status: 400, message: "请提供至少一个明星slug") }
            return try Analysis.multiCompare(slugs: slugs, range: Num.clampInt(JSON(query["range"] ?? "7"), 1, 30, 7))
        case ("GET", "dashboard"):
            return Analysis.dashboard()

        // MARK: 预警
        case ("GET", "alerts") where p.count == 2 && p[1] == "pending": return Alerts.pending()
        case ("POST", "alerts") where p.count == 2 && p[1] == "action": return try Alerts.action(body)
        case ("POST", "alerts") where p.count == 2 && p[1] == "clear":
            store.write(Alerts.file, [])
            return ["success": true]
        case ("POST", "alerts") where p.count == 2 && p[1] == "workflow": return try Alerts.workflow(body)
        case ("GET", "alerts") where p.count == 2 && p[1] == "workflow-stats": return Alerts.workflowStats()

        // MARK: 学习
        case ("POST", "learning") where p.count == 2 && p[1] == "sentiment-correct": return try Learning.correct(body)
        case ("GET", "learning") where p.count == 2 && p[1] == "sentiment-stats": return Learning.stats()
        case ("GET", "learning") where p.count == 2 && p[1] == "alert-thresholds":
            let a = Analysis.adaptiveAlertThresholds()
            return ["adaptive": a ?? .null, "hasEnoughData": JSON(a != nil)]
        case ("GET", "learning") where p.count == 3 && p[1] == "frequency":
            let kw = Engine.keyword(p[2])
            return Analysis.smartInterval(p[2], base: kw?["autoRefreshIntervalMin"].int ?? 60)
        case ("GET", "learning") where p.count == 2 && p[1] == "frequency-all":
            return JSON(Engine.keywords().map { kw -> JSON in
                let base = kw["autoRefreshIntervalMin"].int
                var s = Analysis.smartInterval(kw["slug"].s, base: base)
                s["slug"] = kw["slug"]; s["name"] = kw["name"]; s["baseInterval"] = JSON(base)
                return s
            })

        // MARK: 追踪
        case ("POST", "tracking") where p.count == 2 && p[1] == "content": return try Tracking.addContent(body)
        case ("GET", "tracking") where p.count == 2 && p[1] == "content": return Tracking.list("content")
        case ("GET", "tracking") where p.count == 3 && p[1] == "content":
            let d = store.read("tracking/content/\(p[2]).json")
            if !d.isObject { throw APIError(status: 404, message: "追踪不存在") }
            return d
        case ("DELETE", "tracking") where p.count == 3: return try Tracking.stop(p[1], p[2])
        case ("POST", "tracking") where p.count == 4 && p[3] == "snapshot": return try Tracking.takeSnapshot(p[2], force: false)
        case ("POST", "tracking") where p.count == 2 && p[1] == "creators": return try Tracking.addCreator(body)
        case ("GET", "tracking") where p.count == 2 && p[1] == "creators": return Tracking.list("creators")
        case ("GET", "tracking") where p.count == 2 && p[1] == "stats": return Tracking.stats()

        // MARK: 平台
        case ("GET", "platforms") where p.count == 2 && p[1] == "overview": return platformsOverview()
        case ("GET", "platforms") where p.count == 2 && p[1] == "health":
            var out: [String: JSON] = [:]
            for (k, h) in store.read("platform-health.json").object { var x = h; x["state"] = JSON(Analysis.platformState(h).0); out[k] = x }
            return JSON(out)
        case ("GET", "platforms") where p.count == 2 && p[1] == "capabilities": return capabilities()
        case ("GET", "platforms") where p.count == 2 && p[1] == "disabled":
            return ["disabled": JSON(Engine.disabledChannels()), "active": JSON(Engine.activeChannels()), "all": JSON(Engine.allChannels)]
        case ("POST", "platforms") where p.count == 2 && p[1] == "toggle":
            let ch = body["channel"].s.trimmed
            guard Engine.allChannels.contains(ch) else { throw APIError(status: 400, message: "无效平台: " + ch) }
            var d = Engine.disabledChannels()
            if body["enable"].bool { d.removeAll { $0 == ch } } else if !d.contains(ch) { d.append(ch) }
            store.write("disabled-channels.json", JSON(d))
            Logs.audit("platform_toggle", "平台\(body["enable"].bool ? "启用" : "禁用"): \(Channels.name(ch))")
            return ["success": true, "channel": JSON(ch), "enabled": body["enable"], "disabled": JSON(d), "active": JSON(Engine.activeChannels())]

        case ("POST", "platforms") where p.count == 2 && p[1] == "test":
            let ch = body["channel"].s
            guard Engine.allChannels.contains(ch) else { throw APIError(status: 400, message: "无效平台") }
            let kw = body["keyword"].truthy ? body["keyword"].s : (Engine.keywords().first?["name"].s ?? "热搜")
            let out = await Collectors.runWithTimeout(ch, term: kw, start: nil, end: nil, timeout: Double(Engine.defaultTimeouts[ch] ?? 20) + 25)
            let name = Channels.name(ch)
            Engine.updateHealth([name: out.results.isEmpty && out.error != nil ? ["count": 0, "error": JSON(out.error!)] : ["count": JSON(out.results.count), "error": nil]])
            return ["keyword": JSON(kw), "count": JSON(out.results.count), "error": JSON(out.error), "method": JSON(out.method),
                    "sample": JSON(out.results.prefix(5).map { $0["title"].s.prefixStr(30) })]

        // MARK: Cookie
        case ("GET", "cookies") where p.count == 2 && p[1] == "status": return CookieVault.allStatus()
        case ("GET", "cookies") where p.count == 2 && p[1] == "validate": return await CookieVault.validateAll()
        case ("POST", "cookies") where p.count == 2 && (p[1] == "paste" || p[1] == "upload"):
            let id = body["platform"].s
            let text = p[1] == "paste" ? body["cookieString"].s : body["content"].s
            if text.trimmed.isEmpty { throw APIError(status: 400, message: "请提供Cookie字符串") }
            if text.trimmed == "_cleared=1" {
                CookieVault.clear(id)
                return ["success": true, "cookieCount": 0, "status": CookieVault.status(id), "validation": .null]
            }
            let n = try CookieVault.save(id, text)
            var st = CookieVault.status(id)
            let v = await CookieVault.validate(CookieVault.def(id)?.validator ?? id)
            if v["valid"] == .bool(false) { st["status"] = "error"; st["statusText"] = JSON(v["error"].str("验证失败")) }
            Logs.audit("cookie_paste", "保存Cookie: \(CookieVault.def(id)?.name ?? id) \(n)条")
            LocalBus.shared.global("cookie-status", ["platform": JSON(id), "status": st["status"], "name": st["name"], "validation": v])
            return ["success": true, "cookieCount": JSON(n), "status": st, "validation": v]
        case ("POST", "cookies") where p.count == 2 && p[1] == "clear":
            CookieVault.clear(body["platform"].s)
            return ["success": true]
        case ("GET", "cookies") where p.count == 3 && p[1] == "guide": return cookieGuide(p[2])

        // MARK: 设置 / 系统
        case ("GET", "settings"):
            return ["dataRetentionDays": JSON(Engine.retentionDays), "cookieConfigured": JSON(CookieVault.defs.contains { CookieVault.has($0.id) }), "monitorConfigured": true]
        case ("POST", "settings"):
            store.update("settings.json") { s in s["dataRetentionDays"] = JSON(max(1, min(365, body["dataRetentionDays"].i > 0 ? body["dataRetentionDays"].i : 30))) }
            return ["success": true]
        case ("GET", "system") where p.count == 2 && p[1] == "stats": return systemStats()
        case ("GET", "system") where p.count == 2 && p[1] == "errors": return JSON(Array(store.read("error-log.json").array.suffix(20).reversed()))
        case ("POST", "system") where p.count == 3 && p[1] == "errors" && p[2] == "clear": store.write("error-log.json", []); return ["success": true]
        case ("GET", "system") where p.count == 2 && p[1] == "audit":
            let lim = min(Int(query["limit"] ?? "50") ?? 50, 200)
            return JSON(Array(store.read("audit-log.json").array.suffix(lim).reversed()))
        case ("POST", "system") where p.count == 3 && p[1] == "audit" && p[2] == "clear": store.write("audit-log.json", []); return ["success": true]
        case ("POST", "system") where p.count == 2 && p[1] == "backup": return try Backup.create()
        case ("GET", "system") where p.count == 2 && p[1] == "backups": return Backup.list()
        case ("POST", "system") where p.count == 4 && p[1] == "backup" && p[2] == "restore": return try Backup.restore(p[3])
        default:
            throw APIError(status: 404, message: "本地引擎不支持该操作：\(m) \(path)")
        }
    }

    // MARK: - 关键词子路由
    static func keywordRoute(_ m: String, slug: String, sub: [String], query: [String: String], body: JSON) async throws -> JSON {
        let kw = try Engine.requireKeyword(slug)
        let name = kw["name"].s
        let s0 = sub[0]
        switch (m, s0) {
        case ("GET", "engine-status"):
            let sch = Engine.scheduleInfo(kw)
            let tl = store.timeline(slug)
            let ad = Engine.locked { Engine.adaptive[slug] }
            return ["enabled": sch["enabled"], "baseInterval": sch["intervalMinutes"], "effectiveInterval": sch["effectiveIntervalMinutes"], "intervalReason": sch["intervalReason"],
                    "lastRunAt": sch["lastRunAt"], "lastSuccessAt": sch["lastSuccessAt"], "nextRunAt": sch["nextRunAt"], "lastError": sch["lastError"],
                    "consecutiveFailures": sch["consecutiveFailures"], "hasP0": sch["hasP0"],
                    "hasPriorityBoost": JSON((Engine.locked { Engine.priorityBoosts[slug] } ?? 0) > Tm.nowMs),
                    "associationEnabled": kw["associationEnabled"],
                    "associationPool": JSON(kw["associationTerms"].array.map { t -> JSON in
                        ["term": t["term"], "score": JSON(t["score"].num), "sources": t["sources"].isArray ? t["sources"] : [], "searchCount": JSON(t["searchCount"].int),
                         "lastResultCount": JSON(t["lastResultCount"].int), "lastFilteredCount": JSON(t["lastFilteredCount"].int), "lastSearchedAt": t["lastSearchedAt"],
                         "discoveredAt": t["discoveredAt"].truthy ? t["discoveredAt"] : t["addedAt"]]
                    }),
                    "totalSearches": JSON(tl.count), "totalResults": JSON(tl.reduce(0) { $0 + $1["total"].num }),
                    "adaptive": ad.map { a -> JSON in
                        ["baseInterval": a["baseInterval"], "currentInterval": a["currentInterval"], "factor": JSON(a["factors"]["factor"].double ?? 1),
                         "reasons": a["factors"]["reasons"], "lastAdjustReason": JSON(a["lastAdjustReason"].str("正常")), "consecutiveDeclines": a["consecutiveDeclines"],
                         "lastAdjustAt": a["lastAdjustAt"], "historyLength": JSON(a["history"].count), "history": JSON(Array(a["history"].array.suffix(5)))]
                    } ?? .null]
        case ("GET", "chart-data"): return Analysis.chartData(slug)
        case ("GET", "summary"): return Analysis.generateSummary(slug, kw) ?? Analysis.emptySummary("暂无数据")
        case ("GET", "baseline"):
            guard let r = Analysis.calculateBaseline(slug) else { return ["baseline": nil, "message": "数据不足，无法计算基线"] }
            let pt = store.read("results/\(slug)/patterns.json")
            return ["baseline": r["baseline"], "today": r["today"], "comparison": r["comparison"], "dailyStats": JSON(Array(r["dailyStats"].array.reversed())),
                    "patterns": pt.isObject ? ["totalDays": JSON(pt["dailyStats"].count), "weekdayAvg": pt["weekdayAvg"], "sentimentBaseline": pt["sentimentBaseline"], "recurringTopics": pt["recurringTopics"]] : .null]
        case ("GET", "narrative"): return Analysis.narrative(slug, name: name)
        case ("POST", "schedule"):
            let prev = kw["autoRefreshEnabled"].bool
            let next = body["enabled"].bool
            let iv = Num.clampInt(body["intervalMinutes"], Engine.minInterval, Engine.maxInterval, kw["autoRefreshIntervalMin"].int)
            let updated = Engine.updateKeyword(slug) { k in
                k["autoRefreshEnabled"] = JSON(next); k["autoRefreshIntervalMin"] = JSON(iv); k["autoRefreshLastError"] = ""
                if !body["associationEnabled"].isNull { k["associationEnabled"] = JSON(body["associationEnabled"].bool) }
                if next && !prev { k["autoRefreshLastRunAt"] = JSON(Tm.iso()) }
            } ?? kw
            if next && !prev {
                LocalBus.shared.slug(slug, "engine-status", ["running": true, "effectiveInterval": JSON(iv), "intervalReason": "引擎启动", "lastSearchAt": JSON(Tm.nowMs), "consecutiveFailures": 0])
                LocalBus.shared.global("keyword-updated", ["slug": JSON(slug), "name": JSON(name), "engineEnabled": true])
                Task.detached { try? await Task.sleep(nanoseconds: 1_000_000_000); await Engine.triggerAutoRefresh(slug) }
            } else if !next && prev {
                LocalBus.shared.slug(slug, "engine-status", ["running": false, "lastSearchAt": JSON(Tm.nowMs)])
                LocalBus.shared.global("keyword-updated", ["slug": JSON(slug), "name": JSON(name), "engineEnabled": false])
            }
            return ["success": true, "schedule": Engine.scheduleInfo(updated)]
        case ("POST", "boost-priority"):
            Engine.locked { Engine.priorityBoosts[slug] = Tm.nowMs + 600_000 }
            return ["success": true, "boostedUntil": JSON(Tm.isoMs(Tm.nowMs + 600_000))]
        case ("GET", "association") where sub.count == 1:
            return ["enabled": kw["associationEnabled"], "terms": kw["associationTerms"], "frequency": kw["associationFrequency"], "nextIndex": kw["associationNextIndex"], "lastTerm": kw["associationLastTerm"]]
        case ("POST", "association") where sub.count == 1:
            let updated = Engine.updateKeyword(slug) { k in
                if body["terms"].isArray {
                    var ex: [String: JSON] = [:]
                    for t in k["associationTerms"].array { ex[t["term"].s] = t }
                    let terms: [JSON] = body["terms"].array.compactMap { t in
                        let term = (t.isObject ? t["term"].s : t.s).trimmed.prefixStr(50)
                        if term.isEmpty { return nil }
                        return ex[term] ?? ["term": JSON(term), "addedAt": JSON(Tm.iso()), "searchCount": 0, "lastResultCount": 0, "lastFilteredCount": 0]
                    }
                    k["associationTerms"] = JSON(Array(terms.suffix(30)))
                }
                if !body["enabled"].isNull { k["associationEnabled"] = JSON(body["enabled"].bool) }
                if !body["frequency"].isNull { k["associationFrequency"] = JSON(Num.clampInt(body["frequency"], 1, 10, 3)) }
            } ?? kw
            return ["success": true, "enabled": updated["associationEnabled"], "terms": updated["associationTerms"], "frequency": updated["associationFrequency"]]
        case ("GET", "focus-terms"): return ["terms": kw["focusTerms"]]
        case ("POST", "focus-terms"):
            var seen = Set<String>()
            let terms = body["terms"].array.map { $0.s.trimmed.prefixStr(40) }.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(20)
            Engine.updateKeyword(slug) { $0["focusTerms"] = JSON(Array(terms)) }
            return ["success": true, "terms": JSON(Array(terms))]
        case ("POST", "association-search"):
            try Engine.runAssociationSearch(kw, maxDepth: Num.clampInt(body["maxDepth"], 1, 3, 2), perLevel: Num.clampInt(body["maxTermsPerLevel"], 1, 5, 3), channels: Engine.channelList(body["channels"]))
            return ["started": true, "slug": JSON(slug)]
        case ("GET", "association-search-status"): return Engine.assocStatus(slug)
        case ("GET", "timeline"): return JSON(store.timeline(slug))
        case ("GET", "events") where sub.count == 1:
            return Analysis.aggregateEvents(eventResults(slug, query["date"]))
        case ("GET", "events") where sub.count == 2:
            let agg = Analysis.aggregateEvents(eventResults(slug, query["date"]))
            guard let e = agg["events"].array.first(where: { $0["id"].s == sub[1] }) else { throw APIError(status: 404, message: "事件不存在") }
            return e
        case ("POST", "user-signal"): return userSignal(slug, body)
        case ("GET", "result-trends"): return Analysis.resultTrends(slug)
        case ("GET", "predictions"): return Analysis.predictions(slug)
        case ("GET", "spread-analysis"): return Analysis.spread(slug, name: name)
        case ("GET", "heat-analysis"): return Analysis.heat(slug)
        case ("GET", "insights"): return Analysis.insights(slug, name: name)
        case ("GET", "strategy"): return Analysis.strategy(slug, name: name, days: Int(query["days"] ?? "30") ?? 30)
        case ("GET", "compare"): return Analysis.periodCompare(slug, period: query["period"] ?? "24h")
        case ("GET", "entity") where sub.count == 1:
            return Analysis.entity(slug) ?? ["name": JSON(name), "aliases": [], "sources": [], "autoDiscover": false, "lastDiscoveryAt": nil,
                                             "profile": ["sourceAffinity": [:], "aliasAffinity": [:], "platformAffinity": [:], "updatedAt": nil]]
        case ("POST", "entity") where sub.count == 1: return updateEntity(slug, name: name, body)
        case ("POST", "entity") where sub.count == 2 && sub[1] == "discover":
            let rs = Analysis.recentDays(slug, 3)
            if rs.isEmpty { return ["discoveries": ["accounts": [], "hashtags": [], "related_persons": [], "aliases": []]] }
            let ent = Analysis.entity(slug)
            let d = Analysis.discover(rs, keyword: name, existingAliases: ent?["aliases"].strings ?? [])
            if var e = ent { e["lastDiscoveryAt"] = JSON(Tm.iso()); store.write("results/\(slug)/entity.json", e) }
            return ["discoveries": d, "resultCount": JSON(rs.count)]
        case ("GET", "entity") where sub.count == 2 && sub[1] == "suggestions": return Analysis.entitySuggestions(slug, name: name)
        case ("GET", "history"): return Analysis.history(slug, start: query["start"] ?? "", end: query["end"] ?? "")
        case ("GET", "patterns"): return Analysis.patterns(slug)
        case ("GET", "milestones"): return Analysis.milestones(slug)
        case ("POST", "comments") where sub.count == 2 && sub[1] == "fetch":
            let rid = body["resultId"].s
            if rid.isEmpty { throw APIError(status: 400, message: "缺少 resultId") }
            var plat = body["platform"].s, pid = body["postId"].s, url = body["url"].s
            if plat.isEmpty || url.isEmpty {
                for d in store.resultDates(slug).prefix(3) {
                    if let hit = store.dayResults(slug, d).first(where: { $0["id"].s == rid }) {
                        if plat.isEmpty { plat = hit["platform"].s }
                        if pid.isEmpty { pid = hit["id"].s }
                        if url.isEmpty { url = hit["url"].s }
                        break
                    }
                }
            }
            if pid.isEmpty && url.isEmpty { throw APIError(status: 400, message: "需要提供 postId 或 url") }
            store.remove("results/\(slug)/comments/\(Comments.safeId(rid)).json")
            Task.detached { await Comments.collect(slug: slug, resultId: rid, platform: plat, postId: pid, url: url) }
            return ["started": true, "resultId": JSON(rid)]
        case ("GET", "comments") where sub.count == 2:
            if sub[1] == "summary" { return Analysis.commentsSummary(slug) }
            let d = store.read("results/\(slug)/comments/\(Comments.safeId(sub[1])).json")
            if !d.isObject { return ["exists": false, "comments": [], "summary": nil] }
            var x = d; x["exists"] = true
            return x
        default:
            throw APIError(status: 404, message: "本地引擎不支持该操作：\(m) keywords/\(sub.joined(separator: "/"))")
        }
    }

    static func eventResults(_ slug: String, _ date: String?) -> [JSON] {
        if date == "all" { return Analysis.readAll(slug) }
        if let d = date, Rx.test("^\\d{4}-\\d{2}-\\d{2}$", d) { return store.dayResults(slug, d) }
        return store.dayResults(slug, Tm.day())
    }

    // MARK: - 关键词增删
    static func addKeyword(_ body: JSON) throws -> JSON {
        let name = body["name"].s.trimmed
        if name.isEmpty { throw APIError(status: 400, message: "请输入关键词名称") }
        if name.count > 50 { throw APIError(status: 400, message: "名称过长（最多50字符）") }
        let slug = slugify(name)
        if slug.isEmpty { throw APIError(status: 400, message: "名称格式无效") }
        var list = Engine.keywords()
        if list.count >= 50 { throw APIError(status: 400, message: "关键词数量已达上限（50个）") }
        if list.contains(where: { $0["slug"].s == slug }) { throw APIError(status: 400, message: "该关键词已存在") }
        list.append(["slug": JSON(slug), "name": JSON(name), "addedAt": JSON(Tm.iso()), "autoRefreshEnabled": false, "autoRefreshIntervalMin": 60,
                     "autoRefreshLastRunAt": nil, "autoRefreshLastSuccessAt": nil, "autoRefreshLastError": ""])
        Engine.writeKeywords(list)
        store.mkdir("results/\(slug)")
        Logs.audit("keyword_add", "添加关键词: \(name) (\(slug))")
        return ["success": true, "slug": JSON(slug), "name": JSON(name)]
    }

    static func deleteKeyword(_ slug: String) throws -> JSON {
        let list = Engine.keywords()
        guard let kw = list.first(where: { $0["slug"].s == slug }) else { throw APIError(status: 404, message: "关键词不存在") }
        Engine.writeKeywords(list.filter { $0["slug"].s != slug })
        store.remove("results/\(slug)")
        Engine.locked {
            Engine.adaptive.removeValue(forKey: slug); Engine.priorityBoosts.removeValue(forKey: slug); Engine.userSignals.removeValue(forKey: slug)
            Engine.refreshJobs.removeValue(forKey: slug); Engine.assocJobs.removeValue(forKey: slug)
        }
        Logs.audit("keyword_delete", "删除关键词: \(kw["name"].s)")
        return ["success": true]
    }

    // MARK: - 结果列表
    static func results(_ slug: String, query: [String: String]) throws -> JSON {
        let date = query["date"]
        if let d = date, d != "all", !Rx.test("^\\d{4}-\\d{2}-\\d{2}$", d) { throw APIError(status: 400, message: "无效的日期格式") }
        let dates = store.resultDates(slug)
        if dates.isEmpty { return ["results": [], "dates": []] }
        if query["byPublish"] == "1" {
            let all = Analysis.readAll(slug)
            func pd(_ r: JSON) -> String {
                let ct = r["created_time"].truthy ? r["created_time"] : (r["searched_at"].truthy ? r["searched_at"] : r["_firstSeenAt"])
                return Tm.publishDate(ct, fallback: "")
            }
            let pds = Set(all.map(pd).filter { !$0.isEmpty }).sorted(by: >)
            if let d = date, d != "all" { return ["results": JSON(all.filter { pd($0) == d }), "date": JSON(d), "dates": JSON(pds), "mode": "publish"] }
            return ["results": JSON(all), "date": "all", "dates": JSON(pds), "mode": "publish"]
        }
        if date == "all" { return ["results": JSON(Analysis.readAll(slug)), "date": "all", "dates": JSON(dates)] }
        let target = date ?? dates[0]
        return ["results": JSON(store.dayResults(slug, target)), "date": JSON(target), "dates": JSON(dates)]
    }

    // MARK: - 用户信号
    static func userSignal(_ slug: String, _ b: JSON) -> JSON {
        let type = b["type"].s
        let rid = b["resultId"].s
        func idOf(_ r: JSON) -> String { r["id"].truthy ? r["id"].s : (r["_id"].truthy ? r["_id"].s : r["url"].s) }
        Engine.locked {
            var sig = Engine.userSignals[slug] ?? ["focusTopics": [:], "attentionPlatforms": [:], "attentionTopics": [:], "negativeMode": false]
            sig["lastActivity"] = JSON(Tm.nowMs)
            func bump(_ r: JSON, _ key: String, _ delta: Int) {
                for t in Analysis.hashtags(r.textTC) { sig[key][t] = JSON(max(0, sig[key][t].int + delta)) }
            }
            switch type {
            case "view_detail":
                if let r = store.dayResults(slug, Tm.day()).first(where: { idOf($0) == rid }) { bump(r, "focusTopics", 2) }
            case "mark_important", "mark_handled":
                for d in store.resultDates(slug) {
                    var rs = store.dayResults(slug, d)
                    var mod = false
                    for i in rs.indices where idOf(rs[i]) == rid {
                        rs[i]["_userMarked"] = JSON(type == "mark_important" ? "important" : "handled")
                        rs[i]["_markedAt"] = JSON(Tm.iso())
                        bump(rs[i], "focusTopics", type == "mark_important" ? 5 : -3)
                        mod = true
                    }
                    if mod { store.writeDay(slug, d, rs) }
                }
            case "filter_negative": sig["negativeMode"] = true
            case "sort_change": if b["sortField"].truthy { sig["sortPreference"] = b["sortField"] }
            case "attention":
                let vis = Set(b["visibleIds"].strings)
                if !vis.isEmpty {
                    for r in store.dayResults(slug, Tm.day()) where vis.contains(idOf(r)) {
                        sig["attentionPlatforms"][r.platformName] = JSON(sig["attentionPlatforms"][r.platformName].int + 1)
                        bump(r, "attentionTopics", 1)
                    }
                }
            default: break
            }
            Engine.userSignals[slug] = sig
        }
        return ["success": true]
    }

    static func updateEntity(_ slug: String, name: String, _ b: JSON) -> JSON {
        var e = Analysis.entity(slug) ?? Analysis.ensureProfile(["name": JSON(name), "aliases": [], "sources": [], "autoDiscover": false, "lastDiscoveryAt": nil])
        if !b["aliases"].isNull {
            e["aliases"] = JSON(Array(b["aliases"].array.map { $0.s.trimmed }.filter { !$0.isEmpty && $0.count <= 50 }.prefix(20)))
        }
        if !b["sources"].isNull {
            e["sources"] = JSON(Array(b["sources"].array.prefix(50).map { s -> JSON in
                ["type": JSON(s["type"].s.prefixStr(30)), "id": JSON(s["id"].s.prefixStr(50)), "name": JSON(s["name"].s.prefixStr(100)), "tag": JSON(s["tag"].s.prefixStr(100)),
                 "platform": JSON(s["platform"].s.prefixStr(20)), "autoDiscovered": JSON(s["autoDiscovered"].bool)]
            }))
        }
        if !b["autoDiscover"].isNull { e["autoDiscover"] = JSON(b["autoDiscover"].bool) }
        e["name"] = JSON(name)
        for s in e["sources"].array {
            let k = (s["name"].truthy ? s["name"].s : s["tag"].truthy ? s["tag"].s : s["id"].s).trimmed
            if k.isEmpty { continue }
            e["profile"]["sourceAffinity"][k] = JSON(min(100, e["profile"]["sourceAffinity"][k].int + (s["autoDiscovered"].bool ? 1 : 3)))
            let p = s["platform"].s.trimmed
            if !p.isEmpty { e["profile"]["platformAffinity"][p] = JSON(min(100, e["profile"]["platformAffinity"][p].int + 2)) }
        }
        for a in e["aliases"].strings where !a.trimmed.isEmpty { e["profile"]["aliasAffinity"][a] = JSON(min(100, e["profile"]["aliasAffinity"][a].int + 2)) }
        e["profile"]["updatedAt"] = JSON(Tm.iso())
        store.write("results/\(slug)/entity.json", e)
        return ["success": true, "entity": e]
    }

    // MARK: - 平台
    static func platformsOverview() -> JSON {
        let health = store.read("platform-health.json")
        let disabled = Engine.disabledChannels()
        let kws = Engine.keywords()
        var counts: [String: Int] = [:]
        for kw in kws {
            if let d = store.resultDates(kw["slug"].s).first { for r in store.dayResults(kw["slug"].s, d) { counts[r["platform"].str("unknown"), default: 0] += 1 } }
        }
        let list: [JSON] = Engine.allChannels.map { ch in
            let name = Channels.name(ch)
            let h = health[name].isObject ? health[name] : health[ch]
            let err = h["lastError"].s, fails = h["consecutiveFailures"].int, ok = h["totalSuccesses"].int, bad = h["totalFailures"].int
            var state = "healthy"
            if ok == 0 && bad == 0 { state = "unknown" }
            else if ok == 0 && bad >= 10 { state = "unconfigured" }
            else if h["cookieExpired"].bool || Rx.test("登录已过期|cookie|auth|unauthorized|未登录", err, .caseInsensitive) || fails >= 3 { state = "down" }
            else if Rx.test("验证码|限流|403|安全验证|captcha|rate\\s*limit|forbidden|后台运行", err, .caseInsensitive) || fails >= 1 { state = "degraded" }
            let rc = counts[name] ?? counts[ch] ?? (ch == "news" ? counts["新闻媒体"] ?? 0 : ch == "twitter" ? counts["Twitter/X"] ?? 0 : 0)
            if state == "unconfigured" && rc > 0 { state = "degraded" }
            let tot = ok + bad
            return ["id": JSON(ch), "name": JSON(name), "enabled": JSON(!disabled.contains(ch)), "state": JSON(state), "lastSuccessAt": h["lastSuccessAt"], "lastFailureAt": h["lastFailureAt"],
                    "lastError": h["lastError"], "consecutiveFailures": JSON(fails), "totalSuccesses": JSON(ok), "totalFailures": JSON(bad),
                    "successRate": tot > 0 ? JSON(Num.jsRound(Double(ok) / Double(tot) * 100)) : .null, "cookieExpired": JSON(h["cookieExpired"].bool),
                    "resultCount": JSON(rc), "collectMode": JSON(collectMode[ch] ?? "")]
        }
        return ["platforms": JSON(list), "keywordCount": JSON(kws.count)]
    }

    static let collectMode: [String: String] = [
        "weibo": "原生API（m.weibo.cn）", "zhihu": "原生API → WebView拦截", "xhs": "WebView拦截（需前台）", "douyin": "WebView拦截（需前台）",
        "bilibili": "原生API（WBI签名）", "tieba": "原生网页解析", "kuaishou": "GraphQL → WebView拦截", "toutiao": "API → WebView解析 → Bing",
        "douban": "原生网页解析", "wechat": "搜狗微信解析", "news": "Google/Bing 新闻RSS", "twitter": "WebView拦截（需前台）",
    ]

    static func capabilities() -> JSON {
        let spec: [(String, String, Bool, Bool, Bool)] = [
            ("weibo", "微博", true, true, true), ("zhihu", "知乎", true, false, true), ("xhs", "小红书", false, false, true), ("douyin", "抖音", false, false, true),
            ("twitter", "Twitter/X", false, false, true), ("news", "新闻媒体", false, false, false), ("tieba", "百度贴吧", false, true, false),
            ("bilibili", "B站", true, false, false), ("wechat", "微信公众号", false, false, false), ("kuaishou", "快手", false, false, true),
            ("douban", "豆瓣", false, false, false), ("toutiao", "今日头条", false, false, false),
        ]
        var out: [String: JSON] = [:]
        for (id, name, comments, multi, auth) in spec {
            out[id] = ["displayName": JSON(name), "capabilities": ["search": true, "detail": false, "comments": JSON(comments), "creator": false, "multiPage": JSON(multi), "multiSort": JSON(["weibo", "zhihu"].contains(id))],
                       "requiresAuth": JSON(auth), "healthy": true, "collectMode": JSON(collectMode[id] ?? "")]
        }
        return JSON(out)
    }

    static func cookieGuide(_ id: String) -> JSON {
        let d = CookieVault.def(id)
        let urls = ["weibo_mobile": "m.weibo.cn", "weibo_pc": "weibo.com", "zhihu": "www.zhihu.com", "xhs": "www.xiaohongshu.com", "douyin": "www.douyin.com", "twitter": "x.com",
                    "bilibili": "www.bilibili.com", "kuaishou": "www.kuaishou.com", "tieba": "tieba.baidu.com", "toutiao": "www.toutiao.com", "douban": "www.douban.com"]
        return ["name": JSON(d?.name ?? id), "url": JSON(urls[id] ?? ""),
                "steps": JSON([
                    "推荐：在「平台账号」点「登录获取」，在 App 内用短信验证码 / 账号密码登录，登录成功后自动识别 Cookie 并保存到本机钥匙串。",
                    "或在电脑浏览器登录 \(urls[id] ?? "该平台")，按 F12 打开开发者工具 → Network，刷新页面，任选一个请求复制请求头中的 Cookie。",
                    "回到 App，点「更多 → 手动粘贴 Cookie」，粘贴整段 name=value; name2=value2 字符串后保存。",
                    "必需字段：\((d?.required ?? []).joined(separator: "、"))。保存后可点右上角「深度验证」在线校验。",
                ]),
                "tips": "Cookie 只保存在本机钥匙串，仅用于本机直接请求该平台，不会上传到任何服务器。"]
    }

    // MARK: - 系统
    static func systemStats() -> JSON {
        let st = store.stats()
        let kws = Engine.keywords()
        let searches = kws.reduce(0) { $0 + store.timeline($1["slug"].s).count }
        let up = Int(Date().timeIntervalSince(launchedAt))
        let uptime = up >= 3600 ? "\(up / 3600)h \((up % 3600) / 60)m" : "\(up / 60)m"
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        let rss = kr == KERN_SUCCESS ? "\(info.resident_size / 1_048_576)MB" : "—"
        return ["dataSize": JSON(Fmt.bytes(Double(st.bytes))), "fileCount": JSON(st.files), "keywordCount": JSON(kws.count),
                "activeEngines": JSON(kws.filter { $0["autoRefreshEnabled"].bool }.count), "totalSearches": JSON(searches), "uptime": JSON(uptime),
                "cookieConfigured": JSON(CookieVault.defs.contains { CookieVault.has($0.id) }), "memoryUsage": ["rss": JSON(rss), "heap": "—"],
                "errorCount": JSON(store.read("error-log.json").count)]
    }
}

/// 本地备份（Documents/backups/*.json，可在「文件」App 中看到）
enum Backup {
    static var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func stamp() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = Tm.cst; f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    @discardableResult
    static func create() throws -> JSON {
        let name = "backup-\(stamp()).json"
        let url = dir.appendingPathComponent(name)
        let data = Store.shared.exportBundle().data()
        try data.write(to: url, options: .atomic)
        let files = list().array
        for old in files.dropFirst(10) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old["filename"].s)) }
        Logs.audit("backup_create", "本地备份: \(name)")
        return ["success": true, "filename": JSON(name), "size": JSON(data.count), "sizeKB": JSON(data.count / 1024), "path": JSON(url.path)]
    }

    static func list() -> JSON {
        let fm = FileManager.default
        let items = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("backup-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        return JSON(items.map { u -> JSON in
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return ["filename": JSON(u.lastPathComponent), "sizeKB": JSON((v?.fileSize ?? 0) / 1024), "createdAt": JSON(Tm.iso(v?.contentModificationDate ?? Date()))]
        })
    }

    static func restore(_ filename: String) throws -> JSON {
        guard filename.hasPrefix("backup-"), !filename.contains("/"), !filename.contains("..") else { throw APIError(status: 400, message: "无效的备份文件名") }
        let url = dir.appendingPathComponent(filename)
        guard let d = try? Data(contentsOf: url) else { throw APIError(status: 404, message: "备份文件不存在") }
        _ = try? create()
        let n = try Store.shared.importBundle(JSON.parse(d), replace: true)
        Logs.audit("backup_restore", "恢复本地备份: \(filename)（\(n) 个文件）")
        return ["success": true, "restored": JSON(filename), "files": JSON(n)]
    }

    /// 导出到临时文件（用于分享 / 存到「文件」）
    static func exportFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("舆情哨兵备份-\(stamp()).json")
        try Store.shared.exportBundle().data(pretty: false).write(to: url, options: .atomic)
        return url
    }

    static func importFile(_ url: URL, replace: Bool) throws -> Int {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let d = try Data(contentsOf: url)
        if replace { _ = try? create() }
        let n = try Store.shared.importBundle(JSON.parse(d), replace: replace)
        Logs.audit("backup_import", "导入备份: \(url.lastPathComponent)（\(n) 个文件）")
        return n
    }
}
