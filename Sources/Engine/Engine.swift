import Foundation

/// 进程内事件总线（替代服务端 SSE）
final class LocalBus {
    static let shared = LocalBus()
    private let lock = NSLock()
    private var subs: [UUID: (scope: String, fn: (String, JSON) -> Void)] = [:]

    func subscribe(scope: String, _ fn: @escaping (String, JSON) -> Void) -> UUID {
        let id = UUID()
        lock.lock(); subs[id] = (scope, fn); lock.unlock()
        return id
    }
    func unsubscribe(_ id: UUID) { lock.lock(); subs.removeValue(forKey: id); lock.unlock() }

    func global(_ type: String, _ data: JSON) { post(scope: "global", type, data) }
    func slug(_ slug: String, _ type: String, _ data: JSON) { post(scope: "kw:" + slug, type, data) }

    private func post(scope: String, _ type: String, _ data: JSON) {
        lock.lock(); let targets = subs.values.filter { $0.scope == scope }.map { $0.fn }; lock.unlock()
        DispatchQueue.main.async { for f in targets { f(type, data) } }
    }
}

/// 一次采集任务（对应 refreshJobs / customSearchJobs 的 job 对象）
final class CollectJob {
    let startedAt = Tm.nowMs
    var estimatedMs: Double
    var hardTimeoutMs: Double = 0
    var channels: [String]
    var completedChannels: [String] = []
    var currentChannel: String?
    var partialResults: [JSON] = []
    var channelStatus: [String: JSON] = [:]
    var mode: String
    var status = "running"
    var error: String?
    var finalResult: JSON = .null
    var finishedAt: Double?
    init(channels: [String], estimatedMs: Double, mode: String) {
        self.channels = channels; self.estimatedMs = estimatedMs; self.mode = mode
    }
    var finished: Bool { status == "done" || status == "error" }
}

final class AssocJob {
    let startedAt = Tm.nowMs
    var status = "running"
    var rounds: [JSON] = []
    var currentRound: JSON = .null
    var allResults: [JSON] = []
    var discovered: [JSON] = []
    var searched = Set<String>()
    var timelinePoints: [JSON] = []
    var error: String?
    var finishedAt: Double?
}

struct EngineError: LocalizedError {
    let message: String
    var code = ""
    var errorDescription: String? { message }
}

/// 采集与调度引擎（移植 server.js 的 refreshKeywordData / triggerAutoRefresh / runAssociationSearch / 自适应调频）
enum Engine {
    static let store = Store.shared
    static let allChannels = Channels.all
    static let minInterval = 5, maxInterval = 1440, defaultInterval = 60
    static let defaultTimeouts: [String: Int] = ["weibo": 15, "zhihu": 15, "xhs": 20, "douyin": 40, "twitter": 20, "news": 12, "tieba": 15, "bilibili": 15, "wechat": 15, "kuaishou": 25, "douban": 15, "toutiao": 20]

    private static let lock = NSRecursiveLock()
    static var refreshJobs: [String: CollectJob] = [:]
    static var customJobs: [String: CollectJob] = [:]
    static var assocJobs: [String: AssocJob] = [:]
    static var priorityBoosts: [String: Double] = [:]        // slug -> expiresAt ms
    static var adaptive: [String: JSON] = [:]                // slug -> adaptive state
    static var userSignals: [String: JSON] = [:]
    static var lastAlertSentAt: [String: Double] = [:]
    static var autoRunning = Set<String>()

    static func locked<T>(_ fn: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try fn() }

    // MARK: - 关键词

    static func normalizeKeyword(_ raw: JSON) -> JSON {
        var kw = raw.isObject ? raw : [:]
        kw["slug"] = JSON(kw["slug"].s)
        kw["name"] = JSON(kw["name"].s.trimmed)
        if !kw["addedAt"].truthy { kw["addedAt"] = JSON(Tm.iso()) }
        kw["autoRefreshEnabled"] = JSON(kw["autoRefreshEnabled"].bool)
        kw["autoRefreshIntervalMin"] = JSON(Num.clampInt(kw["autoRefreshIntervalMin"], minInterval, maxInterval, defaultInterval))
        kw["autoRefreshLastError"] = JSON(kw["autoRefreshLastError"].s.prefixStr(300))
        kw["autoRefreshConsecutiveFailures"] = JSON(max(0, kw["autoRefreshConsecutiveFailures"].i))
        kw["autoRefreshLastResultCount"] = JSON(max(0, kw["autoRefreshLastResultCount"].i))
        kw["autoRefreshHasP0"] = JSON(kw["autoRefreshHasP0"].bool)
        kw["associationEnabled"] = JSON(kw["associationEnabled"].bool)
        kw["associationTerms"] = JSON(kw["associationTerms"].array.compactMap { t -> JSON? in
            var x = t.isObject ? t : ["term": t]
            let term = x["term"].s.trimmed.prefixStr(50)
            if term.isEmpty { return nil }
            x["term"] = JSON(term)
            if !x["addedAt"].truthy { x["addedAt"] = JSON(Tm.iso()) }
            for k in ["searchCount", "lastResultCount", "lastFilteredCount"] { x[k] = JSON(max(0, x[k].i)) }
            return x
        })
        kw["associationNextIndex"] = JSON(max(0, kw["associationNextIndex"].i))
        kw["associationFrequency"] = JSON(Num.clampInt(kw["associationFrequency"], 1, 10, 3))
        kw["associationLastTerm"] = JSON(kw["associationLastTerm"].s)
        kw["focusTerms"] = JSON(Array(kw["focusTerms"].strings.map { $0.trimmed }.filter { !$0.isEmpty }.prefix(20)))
        return kw
    }

    static func keywords() -> [JSON] { store.read("keywords.json").array.map(normalizeKeyword) }
    static func writeKeywords(_ k: [JSON]) { store.write("keywords.json", JSON(k.map(normalizeKeyword))) }
    static func keyword(_ slug: String) -> JSON? { keywords().first { $0["slug"].s == slug } }
    static func requireKeyword(_ slug: String) throws -> JSON {
        guard let k = keyword(slug) else { throw APIError(status: 404, message: "关键词不存在") }
        return k
    }

    @discardableResult
    static func updateKeyword(_ slug: String, _ fn: (inout JSON) -> Void) -> JSON? {
        lock.lock(); defer { lock.unlock() }
        var list = keywords()
        guard let i = list.firstIndex(where: { $0["slug"].s == slug }) else { return nil }
        fn(&list[i])
        list[i] = normalizeKeyword(list[i])
        writeKeywords(list)
        return list[i]
    }

    static func keywordStats(_ slug: String) -> JSON {
        var st: [String: JSON] = ["total": 0, "p0": 0, "p1": 0, "p2": 0, "p3": 0, "lastUpdate": nil]
        guard let latest = store.resultDates(slug).first else { return JSON(st) }
        let rs = store.dayResults(slug, latest)
        st["total"] = JSON(rs.count)
        for r in rs {
            let k = r["priority"].str("P2").lowercased()
            if st[k] != nil { st[k] = JSON(st[k]!.int + 1) }
        }
        st["lastUpdate"] = JSON(latest)
        return JSON(st)
    }

    static func keywordList() -> JSON {
        JSON(keywords().map { kw -> JSON in
            var k = kw
            k["stats"] = keywordStats(kw["slug"].s)
            k["schedule"] = scheduleInfo(kw)
            return k
        })
    }

    // MARK: - 平台

    static func disabledChannels() -> [String] {
        let j = store.read("disabled-channels.json")
        return j.isArray ? j.strings : ["twitter"]
    }
    static func activeChannels() -> [String] { let d = disabledChannels(); return allChannels.filter { !d.contains($0) } }

    static func updateHealth(_ status: [String: JSON]) {
        store.update("platform-health.json") { h in
            if !h.isObject { h = [:] }
            let now = Tm.iso()
            for (name, st) in status {
                var e = h[name].isObject ? h[name] : ["lastSuccessAt": nil, "lastFailureAt": nil, "lastError": nil, "consecutiveFailures": 0, "cookieExpired": false, "totalSuccesses": 0, "totalFailures": 0]
                if st["error"].truthy {
                    e["lastFailureAt"] = JSON(now)
                    e["lastError"] = JSON(st["error"].s.prefixStr(200))
                    e["consecutiveFailures"] = JSON(e["consecutiveFailures"].int + 1)
                    e["totalFailures"] = JSON(e["totalFailures"].int + 1)
                    e["cookieExpired"] = JSON(e["consecutiveFailures"].int >= 3)
                } else if st["count"].int > 0 {
                    e["lastSuccessAt"] = JSON(now)
                    e["lastError"] = nil
                    e["consecutiveFailures"] = 0
                    e["cookieExpired"] = false
                    e["totalSuccesses"] = JSON(e["totalSuccesses"].int + 1)
                } else {
                    e["lastEmptyAt"] = JSON(now)
                }
                h[name] = e
            }
        }
    }

    // MARK: - 调度信息

    static func scheduleInfo(_ kw: JSON, now: Double = Tm.nowMs) -> JSON {
        let enabled = kw["autoRefreshEnabled"].bool
        let base = Num.clampInt(kw["autoRefreshIntervalMin"], minInterval, maxInterval, defaultInterval)
        let lastRun = kw["autoRefreshLastRunAt"].truthy ? kw["autoRefreshLastRunAt"] : JSON.null
        let lastOk = kw["autoRefreshLastSuccessAt"].truthy ? kw["autoRefreshLastSuccessAt"] : JSON.null
        let fails = max(0, kw["autoRefreshConsecutiveFailures"].i)
        let hasP0 = kw["autoRefreshHasP0"].bool
        let slug = kw["slug"].s
        let mem = locked { adaptive[slug] }
        let memIv = mem?["currentInterval"].int ?? 0
        let adaptiveIv = memIv > 0 ? memIv : kw["autoRefreshEffectiveIntervalMin"].i
        var eff = adaptiveIv > 0 ? adaptiveIv : base
        var reason = adaptiveIv > 0 && adaptiveIv != base ? (mem?["lastAdjustReason"].str("自适应调整") ?? "自适应调整") : "用户设定"
        if !enabled {
            return ["enabled": false, "intervalMinutes": JSON(base), "effectiveIntervalMinutes": JSON(base), "intervalReason": "未启用",
                    "lastRunAt": lastRun, "lastSuccessAt": lastOk, "lastError": JSON(kw["autoRefreshLastError"].s), "nextRunAt": nil,
                    "consecutiveFailures": JSON(fails), "hasP0": JSON(hasP0)]
        }
        if fails > 0 {
            let back = min(base * min(Int(pow(2.0, Double(fails))), 16), 240)
            if back > eff { eff = back; reason = "失败退避(连续\(fails)次)" }
        }
        let h = Tm.hourCST(Date(timeIntervalSince1970: now / 1000))
        if h < 7 {
            let night = max(60, base)
            if night > eff { eff = night; reason = "夜间降频(0-7点)" }
        }
        if hasP0 && fails == 0 {
            let urgent = max(minInterval, base / 2)
            if urgent < eff { eff = urgent; reason = "P0紧急加速" }
        }
        if let exp = locked({ priorityBoosts[slug] }) {
            if exp > now {
                let b = max(minInterval, eff / 2)
                if b < eff { eff = b; reason = "用户关注加速" }
            } else { _ = locked { priorityBoosts.removeValue(forKey: slug) } }
        }
        if fails == 0 && !hasP0 {
            let smart = Analysis.smartInterval(slug, base: eff)
            if smart["interval"].int != eff { eff = smart["interval"].int; reason = smart["reason"].s }
        }
        // 稳定化抖动（按 slug 固定，避免每次刷新界面跳动）
        let jr = max(1, eff / 10)
        let jitter = Int(stableHash(slug).suffix(4))! % (jr * 2) - jr
        let fin = max(minInterval, eff + jitter)
        let baseMs: Double = {
            let t = Tm.parseMs(lastRun.truthy ? lastRun.s : kw["addedAt"].s)
            return t > 0 ? t : now
        }()
        return ["enabled": true, "intervalMinutes": JSON(base), "effectiveIntervalMinutes": JSON(fin), "intervalReason": JSON(reason),
                "lastRunAt": lastRun, "lastSuccessAt": lastOk, "lastError": JSON(kw["autoRefreshLastError"].s),
                "nextRunAt": JSON(Tm.isoMs(baseMs + Double(fin) * 60000)), "consecutiveFailures": JSON(fails), "hasP0": JSON(hasP0)]
    }

    // MARK: - 自适应调频 analyzeAndAdapt

    static func analyzeAndAdapt(_ slug: String, _ results: [JSON], _ kw: JSON) -> (Int, Double, [String]) {
        lock.lock(); defer { lock.unlock() }
        var st = adaptive[slug] ?? ["history": [], "consecutiveDeclines": 0, "factors": [:]]
        let base = Num.clampInt(kw["autoRefreshIntervalMin"], minInterval, maxInterval, defaultInterval)
        st["baseInterval"] = JSON(base)
        var neg = 0, p0 = 0, p1 = 0, eng = 0.0
        for r in results {
            if classifyBucket(r) == "negative" { neg += 1 }
            if r["priority"].s == "P0" { p0 += 1 }
            if r["priority"].s == "P1" { p1 += 1 }
            eng += r.engagement
        }
        let stats: JSON = ["total": JSON(results.count), "negative": JSON(neg), "p0Count": JSON(p0), "p1Count": JSON(p1), "totalEngagement": JSON(eng), "timestamp": JSON(Tm.nowMs)]
        var hist = st["history"].array
        hist.append(stats)
        if hist.count > 10 { hist.removeFirst() }
        var factor = 1.0, accel = 0.0
        var reasons: [String] = []
        let prev: JSON? = hist.count >= 2 ? hist[hist.count - 2] : nil
        let recent = hist.suffix(3)
        let avgT3 = Num.avg(recent.map { $0["total"].num })
        let avgN3 = Num.avg(recent.map { $0["total"].num > 0 ? $0["negative"].num / $0["total"].num : 0 })
        let total = Double(results.count)
        let curN = total > 0 ? Double(neg) / total : 0
        if p0 > 0 { factor *= 0.45; accel += 55; reasons.append("P0检测(\(p0)条)") }
        if let pv = prev, pv["total"].num > 0 {
            let vc = (total - pv["total"].num) / pv["total"].num
            if vc > 0.5 { factor *= 0.62; accel += min(30, Double(Num.jsRound(vc * 35))); reasons.append("声量突增\(Num.jsRound(vc * 100))%") }
        }
        if avgT3 > 0 {
            let sp = (total - avgT3) / avgT3
            if sp > 0.8 { factor *= 0.72; accel += min(20, Double(Num.jsRound(sp * 20))); reasons.append("高于近3次均值\(Num.jsRound(sp * 100))%") }
        }
        if curN > 0.3 { factor *= 0.72; accel += min(20, Double(Num.jsRound(curN * 40))); reasons.append("负面率\(Num.jsRound(curN * 100))%") }
        if avgN3 > 0 && curN - avgN3 > 0.15 { factor *= 0.82; accel += min(15, Double(Num.jsRound((curN - avgN3) * 60))); reasons.append("负面率较近3次上升\(Num.jsRound((curN - avgN3) * 100))%") }
        var declines = st["consecutiveDeclines"].int
        if let pv = prev {
            declines = total < pv["total"].num ? declines + 1 : 0
            if declines >= 3 { factor *= 1.8; reasons.append("连续\(declines)次声量下降") }
        }
        factor = max(0.35, min(2.5, factor))
        var newIv = Double(base) * factor
        if accel >= 60 { newIv = min(newIv, Double(max(minInterval, Int(Double(base) * 0.4)))); reasons.append("高风险强加速") }
        var iv = max(minInterval, min(base * 4, Num.jsRound(newIv)))
        if st["currentInterval"].int > 0, st["lastAdjustAt"].truthy {
            let cur = st["currentInterval"].int
            let elapsed = Tm.nowMs - Tm.parseMs(st["lastAdjustAt"].s)
            let dr = Double(abs(iv - cur)) / Double(max(1, cur))
            if elapsed < 600_000 && dr < 0.2 && accel < 40 { iv = cur; reasons.append("冷却期保持稳定") }
        }
        st["history"] = JSON(hist)
        st["consecutiveDeclines"] = JSON(declines)
        st["currentInterval"] = JSON(iv)
        st["factors"] = ["factor": JSON(Num.round2(factor)), "accelScore": JSON(accel), "reasons": JSON(reasons)]
        st["lastAdjustReason"] = JSON(reasons.isEmpty ? "正常" : reasons.joined(separator: " + "))
        st["lastAdjustAt"] = JSON(Tm.iso())
        adaptive[slug] = st
        return (iv, Num.round2(factor), reasons)
    }

    // MARK: - 采集

    struct CollectResult { var results: [JSON]; var channelStatus: [String: JSON]; var completed: [String] }

    /// collectFromPlatforms：各平台并发采集，逐平台回调进度
    static func collect(term: String, channels: [String]?, start: String?, end: String?, job: CollectJob?) async -> CollectResult {
        let chans = (channels?.isEmpty == false ? channels!.filter { allChannels.contains($0) } : activeChannels())
        var all: [JSON] = []
        var status: [String: JSON] = [:]
        var done: [String] = []
        await withTaskGroup(of: (String, Collectors.Outcome).self) { g in
            for ch in chans {
                g.addTask {
                    let timeout = Double(defaultTimeouts[ch] ?? 20) + 25
                    let out = await Collectors.runWithTimeout(ch, term: term, start: start, end: end, timeout: timeout)
                    return (ch, out)
                }
            }
            for await (ch, out) in g {
                var rs = Pipeline.filterByDateRange(out.results, start: start, end: end)
                if let e = out.error, rs.isEmpty { Logs.error(Channels.name(ch), "\(term)：\(e)") }
                let at = Tm.iso()
                for i in rs.indices { rs[i]["searched_at"] = JSON(at) }
                all += rs
                let name = Channels.name(ch)
                status[name] = out.error != nil && rs.isEmpty ? ["count": JSON(0), "error": JSON(out.error!.prefixStr(60)), "method": JSON(out.method)] : ["count": JSON(rs.count), "error": nil, "method": JSON(out.method)]
                done.append(ch)
                if let j = job {
                    locked {
                        j.currentChannel = ch
                        j.completedChannels = done
                        for (k, v) in status { j.channelStatus[k] = v }
                        j.partialResults += Pipeline.process(rs)
                    }
                }
            }
        }
        updateHealth(status)
        return CollectResult(results: Pipeline.process(all), channelStatus: status, completed: done)
    }

    static func estimated(_ chans: [String]) -> Double {
        Double((chans.map { defaultTimeouts[$0] ?? 20 }.max() ?? 20) + 30) * 1000
    }

    /// refreshKeywordData
    @discardableResult
    static func refreshKeyword(_ kw: JSON, start: String? = nil, end: String? = nil, termOverride: String? = nil, isAssociation: Bool = false,
                               primary: String? = nil, channels: [String]? = nil, searchDate: String? = nil) async throws -> JSON {
        let slug = kw["slug"].s
        let chans = channels?.isEmpty == false ? channels!.filter { allChannels.contains($0) } : activeChannels()
        if chans.isEmpty { throw EngineError(message: "至少需要选择一个搜索平台") }
        let job: CollectJob = try locked {
            if let ex = refreshJobs[slug], !ex.finished { throw EngineError(message: "该关键词正在刷新，请稍后再试", code: "JOB_RUNNING") }
            let j = CollectJob(channels: chans, estimatedMs: estimated(chans), mode: (start != nil || end != nil) ? "range" : "realtime")
            refreshJobs[slug] = j
            return j
        }
        let term = termOverride ?? kw["name"].s
        let primaryKw = primary ?? kw["name"].s
        let sd = searchDate ?? Tm.day()
        let res = await collect(term: term, channels: chans, start: start, end: end, job: job)
        var results = res.results
        if isAssociation && term != primaryKw {
            results = Analysis.filterByRelevance(results, primary: primaryKw, assoc: term)
            for i in results.indices { results[i]["_associationSource"] = JSON(term) }
        }
        results = Analysis.applyAdaptivePriority(slug, results)
        results = Analysis.filterByFreshness(results)
        let fallback = (start != nil || end != nil) ? (end ?? sd) : sd
        var grouped: [String: [JSON]] = [:]
        for r in results { grouped[Tm.publishDate(r["created_time"], fallback: fallback), default: []].append(r) }
        var added: [String: JSON] = [:]
        for (d, rs) in grouped {
            let merged = Analysis.mergeResults(store.dayResults(slug, d), rs)
            store.writeDay(slug, d, merged)
            added[d] = JSON(rs.count)
        }
        cleanupOldData(slug)
        let final: JSON = ["count": JSON(results.count), "unfilteredCount": JSON(res.results.count),
                           "searchDate": JSON((start != nil || end != nil) ? "\(start ?? "")~\(end ?? "")" : sd),
                           "savedDates": JSON(grouped.keys.sorted(by: >)), "addedCountsByDate": JSON(added),
                           "isAssociation": JSON(isAssociation), "searchTerm": JSON(term), "channelStatus": JSON(res.channelStatus)]
        locked {
            job.partialResults = results
            for (k, v) in res.channelStatus { job.channelStatus[k] = v }
            job.completedChannels = res.completed
            job.currentChannel = nil
            job.status = "done"
            job.finalResult = final
            job.finishedAt = Tm.nowMs
        }
        return final
    }

    /// 手动刷新（/api/refresh/:slug）：后台执行，完成后写时间线
    static func startManualRefresh(_ kw: JSON, body: JSON) throws {
        let slug = kw["slug"].s
        try locked {
            if let ex = refreshJobs[slug], !ex.finished { throw APIError(status: 409, message: "该关键词正在刷新，请稍后再试") }
            refreshJobs.removeValue(forKey: slug)
        }
        let chans = channelList(body["channels"])
        let sd = body["date"].truthy ? body["date"].s : Tm.day()
        let start = body["startDate"].truthy ? body["startDate"].s : nil
        let end = body["endDate"].truthy ? body["endDate"].s : nil
        let term = body["searchTermOverride"].truthy ? body["searchTermOverride"].s : nil
        Task.detached {
            do {
                try await refreshKeyword(kw, start: start, end: end, termOverride: term, channels: chans, searchDate: sd)
                let today = store.dayResults(slug, sd)
                appendTimeline(slug, [timelinePoint(today, searchTerms: [term ?? kw["name"].s], assoc: [], interval: nil, factor: nil, reasons: [], trigger: "manual")])
                afterCollect(slug, kw: kw, broadcast: true)
            } catch {
                locked {
                    if let j = refreshJobs[slug], !j.finished { j.status = "error"; j.error = error.localizedDescription; j.finishedAt = Tm.nowMs }
                }
            }
        }
    }

    static func channelList(_ j: JSON) -> [String]? {
        var arr: [String] = []
        if case .string(let s) = j { arr = s.split(separator: ",").map { String($0).trimmed } } else { arr = j.strings.map { $0.trimmed } }
        let f = arr.filter { allChannels.contains($0) }
        return f.isEmpty ? nil : f
    }

    /// 自定义搜索（不持久化）
    static func startCustomSearch(key: String, term: String, body: JSON, slugForPriority: String?) throws {
        try locked {
            let running = customJobs.values.filter { !$0.finished }.count
            if running >= 3 { throw APIError(status: 429, message: "自定义搜索并发已满（最多3个），请稍后再试") }
            if let ex = customJobs[key], !ex.finished { throw APIError(status: 409, message: "该关键词正在自定义搜索中，请稍后再试") }
        }
        let chans = channelList(body["channels"]) ?? activeChannels()
        let job = CollectJob(channels: chans, estimatedMs: estimated(chans), mode: "custom")
        job.hardTimeoutMs = max(job.estimatedMs + 60000, 120000)
        locked { customJobs[key] = job }
        let start = body["startDate"].truthy ? body["startDate"].s : nil
        let end = body["endDate"].truthy ? body["endDate"].s : nil
        let sd = body["date"].truthy ? body["date"].s : Tm.day()
        Task.detached {
            let res = await collect(term: term, channels: chans, start: start, end: end, job: job)
            var results = slugForPriority.map { Analysis.applyAdaptivePriority($0, res.results) } ?? res.results
            results = Analysis.filterByFreshness(results)
            locked {
                for (k, v) in res.channelStatus { job.channelStatus[k] = v }
                job.completedChannels = res.completed
                job.currentChannel = nil
                job.status = "done"
                job.finishedAt = Tm.nowMs
                job.finalResult = ["count": JSON(results.count), "searchDate": JSON((start != nil || end != nil) ? "\(start ?? "")~\(end ?? "")" : sd),
                                   "searchTerm": JSON(term), "channelStatus": JSON(res.channelStatus), "results": JSON(results)]
            }
        }
    }

    static func jobStatus(_ job: CollectJob?, since: Int) -> JSON {
        guard let job = job else { return ["refreshing": false] }
        return locked {
            let elapsed = Tm.nowMs - job.startedAt
            if !job.finished && job.hardTimeoutMs > 0 && elapsed > job.hardTimeoutMs {
                job.status = "error"; job.error = "自定义搜索超时(\(Int(job.hardTimeoutMs / 1000))s)"; job.finishedAt = Tm.nowMs
            }
            let newR = since < job.partialResults.count ? Array(job.partialResults[max(0, since)...]) : []
            var base: JSON = ["elapsedMs": JSON(elapsed), "newResults": JSON(newR), "totalCount": JSON(job.partialResults.count), "totalChannels": JSON(job.channels.count), "mode": JSON(job.mode)]
            if job.status == "done" {
                base["refreshing"] = false; base["done"] = true; base["finalResult"] = job.finalResult
            } else if job.status == "error" {
                base["refreshing"] = false; base["error"] = JSON(job.error ?? "采集失败")
            } else {
                base["refreshing"] = true
                base["startedAt"] = JSON(job.startedAt)
                base["estimatedMs"] = JSON(job.estimatedMs)
                base["currentChannel"] = job.currentChannel.map { JSON(Channels.name($0)) } ?? .null
                base["completedChannels"] = JSON(job.completedChannels.map { Channels.name($0) })
                base["channelStatus"] = JSON(job.channelStatus)
            }
            return base
        }
    }

    // MARK: - 自动刷新（triggerAutoRefresh）

    static func triggerAutoRefresh(_ slug: String) async {
        let go: Bool = locked {
            if autoRunning.contains(slug) { return false }
            if let ex = refreshJobs[slug], !ex.finished { return false }
            autoRunning.insert(slug); return true
        }
        guard go else { return }
        defer { _ = locked { autoRunning.remove(slug) } }
        guard let kw = updateKeyword(slug, { k in
            if k["autoRefreshEnabled"].bool { k["autoRefreshLastRunAt"] = JSON(Tm.iso()); k["autoRefreshLastError"] = "" }
        }), kw["autoRefreshEnabled"].bool else { return }
        LocalBus.shared.slug(slug, "engine-status", ["running": true, "searching": true, "lastSearchAt": JSON(Tm.nowMs)])
        do {
            let sd = Tm.day()
            var searched = [kw["name"].s]
            let first = !kw["autoRefreshLastSuccessAt"].truthy
            let windowStart = Tm.dayOffset(first ? -7 : -2)
            let main = try await refreshKeyword(kw, start: first ? nil : windowStart, end: first ? nil : sd, searchDate: sd)
            // 别名轮转
            if let ent = Analysis.entity(slug), !ent["aliases"].strings.isEmpty {
                let counter = kw["_entityAliasCounter"].i
                let aliases = ent["aliases"].strings
                if counter % 3 == 0 {
                    let alias = aliases[(counter / 3) % aliases.count]
                    if alias != kw["name"].s {
                        if (try? await refreshKeyword(kw, start: first ? nil : windowStart, end: first ? nil : sd, termOverride: alias, isAssociation: true, primary: kw["name"].s, searchDate: sd)) != nil {
                            searched.append(alias)
                            store.update("results/\(slug)/\(sd).json") { d in
                                var rs = d["results"].array
                                for i in rs.indices where rs[i]["_associationSource"].s == alias && !rs[i]["_fromAlias"].truthy { rs[i]["_fromAlias"] = JSON(alias) }
                                d["results"] = JSON(rs)
                            }
                        }
                    }
                }
            }
            let todayRs = store.dayResults(slug, sd)
            let cands = Analysis.extractAssociationTerms(todayRs, primary: kw["name"].s)
            let assocEnabled = kw["associationEnabled"].bool
            var existing = kw["associationTerms"].array
            var termsToSearch: [String] = []
            if assocEnabled {
                var seen = Set<String>()
                for t in existing.map({ $0["term"].s }) + cands.map({ $0["term"].s }) where !t.isEmpty && t != kw["name"].s && !seen.contains(t) {
                    seen.insert(t); termsToSearch.append(t)
                    if termsToSearch.count >= 2 { break }
                }
            }
            for t in termsToSearch {
                if let r = try? await refreshKeyword(kw, start: first ? nil : windowStart, end: first ? nil : sd, termOverride: t, isAssociation: true, primary: kw["name"].s, searchDate: sd) {
                    searched.append(t)
                    if let i = existing.firstIndex(where: { $0["term"].s == t }) {
                        existing[i]["lastSearchedAt"] = JSON(Tm.iso())
                        existing[i]["searchCount"] = JSON(existing[i]["searchCount"].int + 1)
                        existing[i]["lastResultCount"] = r["unfilteredCount"]
                        existing[i]["lastFilteredCount"] = r["count"]
                    }
                }
            }
            let finalRs = store.dayResults(slug, sd)
            let hasP0 = finalRs.contains { $0["priority"].s == "P0" }
            let (iv, factor, reasons) = analyzeAndAdapt(slug, finalRs, kw)
            appendTimeline(slug, [timelinePoint(finalRs, searchTerms: searched, assoc: termsToSearch, interval: iv, factor: factor, reasons: reasons, trigger: "auto")])
            updateKeyword(slug) { c in
                c["autoRefreshLastSuccessAt"] = JSON(Tm.iso())
                c["autoRefreshLastError"] = ""
                c["autoRefreshConsecutiveFailures"] = 0
                c["autoRefreshLastResultCount"] = main["count"]
                c["autoRefreshHasP0"] = JSON(hasP0)
                c["autoRefreshEffectiveIntervalMin"] = JSON(iv)
                c["associationEnabled"] = JSON(assocEnabled || !termsToSearch.isEmpty)
                c["_entityAliasCounter"] = JSON(c["_entityAliasCounter"].i + 1)
                if !cands.isEmpty {
                    var order: [String] = c["associationTerms"].array.map { $0["term"].s }
                    var map: [String: JSON] = [:]
                    for t in c["associationTerms"].array { map[t["term"].s] = t }
                    for cd in cands.prefix(30) where map[cd["term"].s] == nil {
                        map[cd["term"].s] = ["term": cd["term"], "score": cd["score"], "sources": cd["sources"], "discoveredAt": cd["discoveredAt"],
                                             "addedAt": JSON(Tm.iso()), "searchCount": 0, "lastResultCount": 0, "lastFilteredCount": 0]
                        order.append(cd["term"].s)
                    }
                    for et in existing where map[et["term"].s] != nil {
                        var m = map[et["term"].s]!
                        for (k, v) in et.object { m[k] = v }
                        map[et["term"].s] = m
                    }
                    c["associationTerms"] = JSON(order.prefix(30).compactMap { map[$0] })
                }
            }
            LocalBus.shared.slug(slug, "search-complete", ["total": JSON(finalRs.count), "newCount": main["count"], "hasP0": JSON(hasP0), "timestamp": JSON(Tm.nowMs)])
            LocalBus.shared.slug(slug, "engine-status", ["running": true, "effectiveInterval": JSON(iv), "intervalReason": JSON(hasP0 ? "P0紧急加速" : "自适应调整"), "lastSearchAt": JSON(Tm.nowMs), "consecutiveFailures": 0])
            afterCollect(slug, kw: kw, broadcast: true)
        } catch {
            if let e = error as? EngineError, e.code == "JOB_RUNNING" { return }
            updateKeyword(slug) { c in
                c["autoRefreshLastError"] = JSON(error.localizedDescription.prefixStr(300))
                c["autoRefreshConsecutiveFailures"] = JSON(c["autoRefreshConsecutiveFailures"].int + 1)
            }
            LocalBus.shared.slug(slug, "engine-status", ["running": true, "error": JSON(error.localizedDescription.prefixStr(100)), "lastSearchAt": JSON(Tm.nowMs)])
        }
    }

    /// 采集后的公共收尾：广播 / 预警 / 追踪快照 / 自动评论 / 实体发现
    static func afterCollect(_ slug: String, kw: JSON, broadcast: Bool) {
        let rs = store.dayResults(slug, Tm.day())
        let hasP0 = rs.contains { $0["priority"].s == "P0" }
        let summary = Analysis.generateSummary(slug, kw)
        if broadcast {
            LocalBus.shared.global("keyword-updated", ["slug": JSON(slug), "name": kw["name"], "total": JSON(rs.count), "hasP0": JSON(hasP0)])
            if hasP0 {
                let p0 = rs.filter { $0["priority"].s == "P0" }
                LocalBus.shared.slug(slug, "alert", ["level": "P0", "count": JSON(p0.count), "topResult": JSON(p0.first?["title"].s.prefixStr(50) ?? "")])
                Alerts.notifyP0(slug: slug, name: kw["name"].s, p0: p0, confidence: summary?["confidence"].s)
            }
        }
        if let s = summary { Alerts.checkAndWrite(slug, s, name: kw["name"].s) }
        Tracking.autoSnapshot()
        if let ent = Analysis.entity(slug), ent["autoDiscover"].bool {
            var e = ent
            e["lastDiscoveryAt"] = JSON(Tm.iso())
            e["_lastDiscovery"] = Analysis.discover(rs, keyword: kw["name"].s, existingAliases: ent["aliases"].strings)
            store.write("results/\(slug)/entity.json", Analysis.ensureProfile(e))
        }
        Task.detached { await Comments.autoCollect(slug) }
    }

    // MARK: - 联想搜索

    static func runAssociationSearch(_ kw: JSON, maxDepth: Int, perLevel: Int, channels: [String]?) throws {
        let slug = kw["slug"].s
        let job: AssocJob = try locked {
            if let ex = assocJobs[slug], ex.status == "running" { throw APIError(status: 409, message: "联想搜索正在进行中") }
            let j = AssocJob(); assocJobs[slug] = j; return j
        }
        Task.detached {
            let name = kw["name"].s
            func setRound(_ r: JSON) { locked { job.currentRound = r; job.rounds.append(r) } }
            func finishRound(_ patch: JSON) {
                locked {
                    guard !job.rounds.isEmpty else { return }
                    var r = job.rounds[job.rounds.count - 1]
                    for (k, v) in patch.object { r[k] = v }
                    job.rounds[job.rounds.count - 1] = r
                }
            }
            _ = locked { job.searched.insert(name.lowercased()) }
            setRound(["term": JSON(name), "depth": 0, "isAssociation": false, "startedAt": JSON(Tm.nowMs), "resultCount": 0, "filteredCount": 0])
            let main = await collect(term: name, channels: channels, start: nil, end: nil, job: nil)
            finishRound(["resultCount": JSON(main.results.count), "filteredCount": JSON(main.results.count), "finishedAt": JSON(Tm.nowMs)])
            var cands = Analysis.extractAssociationTerms(main.results, primary: name)
            locked {
                job.allResults += main.results
                job.discovered = cands
                job.timelinePoints.append(["ts": JSON(Tm.nowMs), "term": JSON(name), "depth": 0, "resultCount": JSON(main.results.count), "cumulative": JSON(job.allResults.count), "isAssociation": false])
            }
            var current = Array(cands.prefix(perLevel))
            if maxDepth >= 1 {
                for depth in 1...maxDepth {
                    if current.isEmpty { break }
                    var next: [JSON] = []
                    for var cd in current {
                        let t = cd["term"].s
                        let skip: Bool = locked { job.searched.contains(t.lowercased()) }
                        if skip { continue }
                        _ = locked { job.searched.insert(t.lowercased()) }
                        setRound(["term": JSON(t), "depth": JSON(depth), "isAssociation": true, "startedAt": JSON(Tm.nowMs), "resultCount": 0, "filteredCount": 0])
                        let r = await collect(term: t, channels: channels, start: nil, end: nil, job: nil)
                        var filtered = Analysis.filterByRelevance(r.results, primary: name, assoc: t)
                        for i in filtered.indices { filtered[i]["_associationSource"] = JSON(t) }
                        finishRound(["resultCount": JSON(r.results.count), "filteredCount": JSON(filtered.count), "finishedAt": JSON(Tm.nowMs)])
                        cd["lastSearchedAt"] = JSON(Tm.iso()); cd["hitCount"] = JSON(filtered.count)
                        locked {
                            if let i = job.discovered.firstIndex(where: { $0["term"].s == t }) { job.discovered[i] = cd }
                            job.allResults += filtered
                            job.timelinePoints.append(["ts": JSON(Tm.nowMs), "term": JSON(t), "depth": JSON(depth), "resultCount": JSON(filtered.count), "rawCount": JSON(r.results.count), "cumulative": JSON(job.allResults.count), "isAssociation": true])
                        }
                        next += filtered
                    }
                    if depth < maxDepth && !next.isEmpty {
                        let searched: Set<String> = locked { job.searched }
                        let nc = Analysis.extractAssociationTerms(next, primary: name).filter { !searched.contains($0["term"].s.lowercased()) }
                        current = Array(nc.prefix(perLevel))
                        locked { job.discovered += nc }
                    } else { current = [] }
                }
            }
            let all: [JSON] = locked { job.allResults }
            var grouped: [String: [JSON]] = [:]
            for r in all { grouped[Tm.publishDate(r["created_time"], fallback: Tm.day()), default: []].append(r) }
            for (d, rs) in grouped { store.writeDay(slug, d, Analysis.mergeResults(store.dayResults(slug, d), rs)) }
            let pts: [JSON] = locked { job.timelinePoints }
            appendTimeline(slug, pts)
            cands = locked { job.discovered }
            updateKeyword(slug) { c in
                c["associationTerms"] = JSON(cands.prefix(30).map { t -> JSON in
                    ["term": t["term"], "score": t["score"], "sources": t["sources"], "discoveredAt": t["discoveredAt"], "lastSearchedAt": t["lastSearchedAt"],
                     "searchCount": JSON(t["lastSearchedAt"].truthy ? 1 : 0), "lastResultCount": JSON(t["hitCount"].int), "lastFilteredCount": JSON(t["hitCount"].int)]
                })
                c["associationEnabled"] = true
            }
            locked { job.status = "done"; job.finishedAt = Tm.nowMs; job.currentRound = .null }
        }
    }

    static func assocStatus(_ slug: String) -> JSON {
        guard let job = locked({ assocJobs[slug] }) else { return ["status": "idle"] }
        return locked {
            var b: JSON = ["status": JSON(job.status), "rounds": JSON(job.rounds), "currentRound": job.currentRound.isNull ? .null : ["term": job.currentRound["term"], "depth": job.currentRound["depth"]],
                           "discoveredTerms": JSON(job.discovered.map { ["term": $0["term"], "score": $0["score"], "count": $0["count"], "sources": $0["sources"], "hitCount": $0["hitCount"]] as JSON }),
                           "timelinePoints": JSON(job.timelinePoints), "totalResults": JSON(job.allResults.count), "elapsedMs": JSON(Tm.nowMs - job.startedAt), "startedAt": JSON(job.startedAt)]
            if let e = job.error { b["error"] = JSON(e) }
            if let f = job.finishedAt { b["finishedAt"] = JSON(f) }
            return b
        }
    }

    // MARK: - 时间线

    static func timelinePoint(_ results: [JSON], searchTerms: [String], assoc: [String], interval: Int?, factor: Double?, reasons: [String], trigger: String) -> JSON {
        var plats: [String: Int] = [:]
        var sen: [String: Int] = ["正面": 0, "负面": 0, "中性": 0]
        var pri: [String: Int] = ["P0": 0, "P1": 0, "P2": 0, "P3": 0]
        for r in results {
            plats[r.platformName, default: 0] += 1
            let s = (r["sentiment"].truthy ? r["sentiment"].s : r["msg_type"].str("中性")).trimmed
            if sen[s] != nil { sen[s]! += 1 } else { sen["中性"]! += 1 }
            let p = r["priority"].str("P2"); if pri[p] != nil { pri[p]! += 1 }
        }
        return ["ts": JSON(Tm.nowMs), "total": JSON(results.count), "platforms": JSON(plats), "sentiment": JSON(sen), "priority": JSON(pri),
                "searchTerms": JSON(searchTerms), "associationTerms": JSON(assoc), "adaptiveInterval": interval.map { JSON($0) } ?? .null,
                "adaptiveFactor": factor.map { JSON($0) } ?? .null, "adaptiveReasons": JSON(reasons), "trigger": JSON(trigger)]
    }

    static func appendTimeline(_ slug: String, _ pts: [JSON]) {
        var tl = store.timeline(slug)
        tl += pts
        if tl.count > 500 { tl = Array(tl.suffix(500)) }
        if tl.count >= 20 && tl.count % 50 < pts.count { tl = compress(tl) }
        store.write("results/\(slug)/timeline.json", JSON(tl))
    }

    static func compress(_ tl: [JSON]) -> [JSON] {
        let now = Tm.nowMs
        var recent: [JSON] = [], mid: [Int: [JSON]] = [:], long: [Int: [JSON]] = [:]
        for p in tl {
            let ts = p["ts"].num
            if ts >= now - 86_400_000 { recent.append(p) }
            else if ts >= now - 7 * 86_400_000 { mid[Int(ts / 3_600_000), default: []].append(p) }
            else { long[Int(ts / 86_400_000), default: []].append(p) }
        }
        var out: [JSON] = []
        for (k, ps) in long { var m = Analysis.mergeBuckets(ps, ts: Double(k) * 86_400_000); m["aggregated"] = "daily"; m["pointCount"] = JSON(ps.count); out.append(m) }
        for (k, ps) in mid { var m = Analysis.mergeBuckets(ps, ts: Double(k) * 3_600_000); m["aggregated"] = "hourly"; m["pointCount"] = JSON(ps.count); out.append(m) }
        out += recent
        out.sort { $0["ts"].num < $1["ts"].num }
        return out.count < tl.count ? out : tl
    }

    // MARK: - 数据保留（cleanupOldData → 过期日文件汇入 patterns 后删除）

    static var retentionDays: Int {
        let v = store.read("settings.json")["dataRetentionDays"].int
        return v > 0 ? v : 30
    }

    static func cleanupOldData(_ slug: String) {
        let cutoff = Tm.dayOffset(-retentionDays)
        for d in store.resultDates(slug) where d < cutoff {
            let rs = store.dayResults(slug, d)
            updatePatterns(slug, rs, d)
            store.remove("results/\(slug)/\(d).json")
        }
    }

    static func updatePatterns(_ slug: String, _ rs: [JSON], _ date: String) {
        store.update("results/\(slug)/patterns.json") { p in
            if !p.isObject { p = ["dailyStats": [], "weekdayAvg": [:], "platformDistribution": [:], "sentimentBaseline": [:], "recurringTopics": [:]] }
            let total = rs.count
            let eng = rs.reduce(0) { $0 + $1.engagement }
            var s: [String: Int] = ["positive": 0, "neutral": 0, "negative": 0]
            for r in rs { s[classifyBucket(r), default: 0] += 1 }
            var ds = p["dailyStats"].array
            if !ds.contains(where: { $0["date"].s == date }) {
                ds.append(["date": JSON(date), "total": JSON(total), "engagement": JSON(eng), "avgEngagement": JSON(Num.jsRound(eng / Double(max(total, 1)))),
                           "positiveRate": JSON(total > 0 ? Num.jsRound(Double(s["positive"]!) / Double(total) * 100) : 0),
                           "negativeRate": JSON(total > 0 ? Num.jsRound(Double(s["negative"]!) / Double(total) * 100) : 0)])
            }
            p["dailyStats"] = JSON(Array(ds.suffix(365)))
            var cal = Calendar(identifier: .gregorian); cal.timeZone = Tm.cst
            let dow = String(cal.component(.weekday, from: Tm.dayDate(date) ?? Date()) - 1)
            var w = p["weekdayAvg"][dow].isObject ? p["weekdayAvg"][dow] : ["count": 0, "totalVolume": 0, "totalEngagement": 0]
            w["count"] = JSON(w["count"].int + 1); w["totalVolume"] = JSON(w["totalVolume"].int + total); w["totalEngagement"] = JSON(w["totalEngagement"].num + eng)
            p["weekdayAvg"][dow] = w
            for r in rs where r["platform"].truthy { p["platformDistribution"][r["platform"].s] = JSON(p["platformDistribution"][r["platform"].s].int + 1) }
            var sb = p["sentimentBaseline"]
            if !sb["totalDays"].truthy { sb = ["totalDays": 0, "positive": 0, "neutral": 0, "negative": 0] }
            sb["totalDays"] = JSON(sb["totalDays"].int + 1)
            for k in ["positive", "neutral", "negative"] { sb[k] = JSON(sb[k].int + s[k]!) }
            p["sentimentBaseline"] = sb
            var rt = p["recurringTopics"].object
            for r in rs { for t in Rx.all("#([^#\\s]{1,30})#?", r.textTC).map({ $0[1].trimmed }) where !t.isEmpty { rt[t] = JSON((rt[t]?.int ?? 0) + 1) } }
            p["recurringTopics"] = JSON(rt.filter { $0.value.int >= 3 })
        }
    }

    // MARK: - 调度器（前台定时 + BGAppRefreshTask）

    /// 到期的关键词（按调度分排序）
    static func dueKeywords(now: Double = Tm.nowMs) -> [String] {
        keywords().filter { $0["autoRefreshEnabled"].bool }.compactMap { kw -> (String, Double)? in
            let s = scheduleInfo(kw, now: now)
            let next = Tm.parseMs(s["nextRunAt"].s)
            guard next > 0, next <= now else { return nil }
            var score = min(30, (now - next) / 60000 / 2)
            if kw["autoRefreshHasP0"].bool { score += 35 }
            if (locked { priorityBoosts[kw["slug"].s] ?? 0 }) > now { score += 40 }
            return (kw["slug"].s, score)
        }.sorted { $0.1 > $1.1 }.map { $0.0 }
    }

    /// 执行一轮到期任务，最多并发 2 个
    static func tick(maxJobs: Int = 4) async -> Int {
        let due = Array(dueKeywords().prefix(maxJobs))
        if due.isEmpty { return 0 }
        await withTaskGroup(of: Void.self) { g in
            var it = due.makeIterator()
            for _ in 0..<min(2, due.count) { if let s = it.next() { g.addTask { await triggerAutoRefresh(s) } } }
            while await g.next() != nil { if let s = it.next() { g.addTask { await triggerAutoRefresh(s) } } }
        }
        return due.count
    }

    private static var timer: Timer?
    @MainActor static func startForegroundScheduler() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task.detached { _ = await tick() }
        }
        Task.detached { _ = await tick() }
    }
    @MainActor static func stopForegroundScheduler() { timer?.invalidate(); timer = nil }
}
