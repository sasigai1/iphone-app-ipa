import Foundation

/// 设备端分析引擎 —— 逐项移植自 server.js（generateSummary / calculateBaseline / aggregateEvents / narrative / insights ...）
enum Analysis {
    static let store = Store.shared

    // MARK: - 读取辅助

    static func today() -> String { Tm.day() }
    static func todayResults(_ slug: String) -> [JSON] { store.dayResults(slug, today()) }
    static func readAll(_ slug: String) -> [JSON] { store.resultDates(slug).flatMap { store.dayResults(slug, $0) } }
    static func recentDays(_ slug: String, _ n: Int) -> [JSON] { store.resultDates(slug).prefix(n).flatMap { store.dayResults(slug, $0) } }
    static func hashtags(_ text: String) -> [String] { Rx.all("#([^#\\s]{2,25})#", text).map { $0[1].trimmed } }

    static func countBy(_ items: [JSON], _ key: (JSON) -> String) -> [String: Int] {
        var m: [String: Int] = [:]
        for r in items { m[key(r), default: 0] += 1 }
        return m
    }

    // MARK: - 中文分词 / 相似度

    static func segment(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var words: [String] = []
        for seg in Rx.split("[，。！？、；：\"\"''（）\\s,.\\-!?;:'\"()\\[\\]{}#@]+", text) where !seg.isEmpty {
            let chars = Array(seg)
            if chars.count <= 4 {
                if chars.count >= 2 { words.append(seg) }
            } else {
                for i in 0..<(chars.count - 1) { words.append(String(chars[i...i + 1])) }
            }
        }
        return words.filter { $0.count >= 2 }
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        let inter = a.intersection(b).count
        let union = a.count + b.count - inter
        return union > 0 ? Double(inter) / Double(union) : 0
    }

    static func titleSimilarity(_ a: String, _ b: String) -> Double {
        if a.isEmpty || b.isEmpty { return 0 }
        return jaccard(Set(segment(a)), Set(segment(b)))
    }

    // MARK: - 过滤

    static func filterByFreshness(_ results: [JSON], windowMs: Double = 7 * 86_400_000) -> [JSON] {
        let cutoff = Tm.nowMs - windowMs
        return results.filter { r in
            let ct = r["created_time"].s.trimmed
            if ct.isEmpty { return true }
            let ts = Tm.parseMs(ct)
            if ts <= 0 { return true }
            return ts >= cutoff
        }
    }

    static let domainWords = ["粉丝", "明星", "偶像", "应援", "演唱会", "综艺", "电视剧", "电影", "代言", "官宣", "热搜", "超话", "打榜", "出道", "回归", "新歌", "新剧", "路透", "饭圈", "站姐", "控评", "反黑", "后援会", "fan", "idol", "concert"]
    static let noiseWords = ["抽奖", "互赞", "互关", "引流", "福利群", "推广", "ad", "广告"]

    static func filterByRelevance(_ results: [JSON], primary primaryKw: String, assoc: String?) -> [JSON] {
        let primary = primaryKw.lowercased().trimmed
        if primary.isEmpty { return results }
        let a = (assoc ?? "").lowercased().trimmed
        let pTokens = Rx.split("[\\s,，、|/]+", primary).filter { !$0.isEmpty }
        let aTokens = Rx.split("[\\s,，、|/]+", a).filter { !$0.isEmpty }
        return results.filter { item in
            let title = item["title"].s.lowercased(), content = item["content"].s.lowercased()
            let text = [title, content, item["author"].s, item["platform"].s, item["url"].s].filter { !$0.isEmpty }.joined(separator: " ").lowercased()
            if text.contains(primary) { return true }
            let pHit = pTokens.contains { text.contains($0) }
            if a.isEmpty { return pHit }
            let aHit = aTokens.isEmpty ? text.contains(a) : aTokens.contains { text.contains($0) }
            if !aHit { return false }
            var score = 0
            if title.contains(a) { score += 3 }
            if title.contains(primary) { score += 3 }
            if content.contains(a) { score += 2 }
            if content.contains(primary) { score += 2 }
            if pHit { score += 2 }
            score += 1
            if domainWords.contains(where: { text.contains($0) }) { score += 1 }
            if noiseWords.contains(where: { text.contains($0) }) { score -= 1 }
            let eng = item.engagement
            if eng >= 100 { score += 1 }
            if eng >= 1000 { score += 1 }
            return pHit ? score >= 2 : score >= 4
        }
    }

    // MARK: - 合并去重（mergeResults）

    static func dedupKey(_ item: JSON) -> String {
        let platform = item["platform"].str("unknown").trimmed
        let id = item["id"].s.trimmed
        if !id.isEmpty { return "\(platform):\(id)" }
        let base = [item["title"].s.trimmed, item["content"].s.trimmed, item["url"].s.trimmed].first { !$0.isEmpty } ?? ""
        if !base.isEmpty { return "\(platform):\(base.prefixStr(120).lowercased())" }
        return "\(platform):fallback:\(item["author"].s.trimmed.lowercased()):\(item["created_time"].s.trimmed)"
    }

    static func mergeResults(_ existing: [JSON], _ incoming: [JSON]) -> [JSON] {
        var order: [String] = []
        var map: [String: JSON] = [:]
        for it in existing {
            let k = dedupKey(it)
            if map[k] == nil { order.append(k) }
            map[k] = it
        }
        let now = Tm.iso()
        for it in incoming {
            let k = dedupKey(it)
            if var prev = map[k] {
                let p = prev
                for (kk, v) in it.object where v.truthy || v == .number(0) || v == .bool(false) {
                    if case .string(let s) = v, s.isEmpty { continue }
                    prev[kk] = v
                }
                prev["_firstSeenAt"] = p["_firstSeenAt"].truthy ? p["_firstSeenAt"] : JSON(now)
                if p["_userMarked"].truthy { prev["_userMarked"] = p["_userMarked"]; prev["_markedAt"] = p["_markedAt"] }
                if p["_correctedAt"].truthy { prev["sentiment"] = p["sentiment"]; prev["_correctedAt"] = p["_correctedAt"] }
                map[k] = prev
            } else {
                var n = it
                if !n["_firstSeenAt"].truthy { n["_firstSeenAt"] = JSON(now) }
                map[k] = n
                order.append(k)
            }
        }
        return order.compactMap { map[$0] }
    }

    // MARK: - 自适应优先级阈值

    static func adaptiveThresholds(_ slug: String) -> (p0: Double, p1: Double, p2: Double, sample: Int, mode: String) {
        var scores: [Double] = []
        for d in store.resultDates(slug).prefix(14) {
            for r in store.dayResults(slug, d) {
                if let s = r["priority_score"].double, s.isFinite { scores.append(s) }
                if scores.count >= 4000 { break }
            }
            if scores.count >= 4000 { break }
        }
        if scores.count < 80 { return (60, 30, 5, scores.count, scores.isEmpty ? "default" : "insufficient_history") }
        let q45 = Num.percentile(scores, 0.45), q75 = Num.percentile(scores, 0.75)
        let q90 = Num.percentile(scores, 0.90), q97 = Num.percentile(scores, 0.97)
        var p0 = Double(Num.jsRound(q97 * 0.7 + q90 * 0.3))
        var p1 = Double(Num.jsRound(q75)), p2 = Double(Num.jsRound(q45))
        p0 = max(50, min(85, p0))
        p1 = max(20, min(p0 - 10, p1))
        p2 = max(-5, min(p1 - 6, p2))
        return (p0, p1, p2, scores.count, "adaptive")
    }

    static func applyAdaptivePriority(_ slug: String, _ results: [JSON]) -> [JSON] {
        if results.isEmpty { return results }
        let th = adaptiveThresholds(slug)
        func f(_ d: Double) -> String { d == d.rounded() ? String(Int(d)) : String(d) }
        return results.map { r0 in
            guard let score = r0["priority_score"].double else { return r0 }
            var r = r0
            let p = score >= th.p0 ? "P0" : score >= th.p1 ? "P1" : score >= th.p2 ? "P2" : "P3"
            var reasons = r["priority_reasons"].strings
            reasons.append("自适应阈值(P0≥\(f(th.p0))/P1≥\(f(th.p1))/P2≥\(f(th.p2)))")
            r["priority"] = JSON(p)
            r["priority_adaptive"] = ["mode": JSON(th.mode), "sample": JSON(th.sample), "thresholds": ["p0": JSON(th.p0), "p1": JSON(th.p1), "p2": JSON(th.p2)]]
            r["priority_reasons"] = JSON(Array(reasons.suffix(6)))
            return r
        }
    }

    // MARK: - 基线

    static func dynThresholds(baselineNegRate: Double, volumeCV: Double) -> (negWarn: Double, negAlert: Double, volumeWarn: Double, volumeAlert: Double) {
        let negWarn = Double(Num.jsRound(Num.clamp(baselineNegRate + 8, 18, 35)))
        let negAlert = Double(Num.jsRound(Num.clamp(baselineNegRate + 15, 30, 55)))
        let volumeWarn = Double(Num.jsRound(Num.clamp(80 + volumeCV * 120, 80, 250)))
        let volumeAlert = Double(Num.jsRound(Num.clamp(volumeWarn + 80, 140, 380)))
        return (negWarn, negAlert, volumeWarn, volumeAlert)
    }

    static func calculateBaseline(_ slug: String) -> JSON? {
        var daily: [JSON] = []
        for i in 0..<7 {
            let ds = Tm.dayOffset(-i)
            let rel = "results/\(slug)/\(ds).json"
            guard store.exists(rel) else { continue }
            let results = store.dayResults(slug, ds)
            var pos = 0, neg = 0, neu = 0
            var eng = 0.0
            var plats: [String: Int] = [:]
            for r in results {
                let s = (r["sentiment"].truthy ? r["sentiment"].s : r["msg_type"].s).lowercased()
                if s.contains("正面") || s.contains("positive") || s.contains("偏正") { pos += 1 }
                else if s.contains("负面") || s.contains("negative") || s.contains("偏负") || s.contains("中偏负") { neg += 1 }
                else { neu += 1 }
                eng += r.engagement
                plats[r["platform"].s, default: 0] += 1
            }
            let n = results.count
            daily.append([
                "date": JSON(ds), "daysAgo": JSON(i), "total": JSON(n), "positive": JSON(pos), "negative": JSON(neg), "neutral": JSON(neu),
                "positiveRate": JSON(n > 0 ? Num.jsRound(Double(pos) / Double(n) * 100) : 0),
                "negativeRate": JSON(n > 0 ? Num.jsRound(Double(neg) / Double(n) * 100) : 0),
                "totalEngagement": JSON(eng), "avgEngagement": JSON(n > 0 ? Num.jsRound(eng / Double(n)) : 0),
                "platforms": JSON(plats),
            ])
        }
        let valid = daily.filter { $0["total"].int > 0 }
        if valid.isEmpty { return nil }
        let c = Double(valid.count)
        let baseline: JSON = [
            "days": JSON(valid.count),
            "avgVolume": JSON(Num.jsRound(valid.reduce(0) { $0 + $1["total"].num } / c)),
            "avgEngagement": JSON(Num.jsRound(valid.reduce(0) { $0 + $1["totalEngagement"].num } / c)),
            "avgPositiveRate": JSON(Num.jsRound(valid.reduce(0) { $0 + $1["positiveRate"].num } / c)),
            "avgNegativeRate": JSON(Num.jsRound(valid.reduce(0) { $0 + $1["negativeRate"].num } / c)),
            "maxVolume": JSON(valid.map { $0["total"].num }.max() ?? 0),
            "minVolume": JSON(valid.map { $0["total"].num }.min() ?? 0),
            "maxEngagement": JSON(valid.map { $0["totalEngagement"].num }.max() ?? 0),
        ]
        let todayStats = daily.first { $0["daysAgo"].int == 0 } ?? daily.first
        var comparison: JSON = .null
        if let t = todayStats, t["total"].int > 0 {
            let avgV = baseline["avgVolume"].num, avgE = baseline["avgEngagement"].num
            let vc = avgV > 0 ? Num.jsRound((t["total"].num - avgV) / avgV * 100) : 0
            let ec = avgE > 0 ? Num.jsRound((t["totalEngagement"].num - avgE) / avgE * 100) : 0
            let nrc = t["negativeRate"].int - baseline["avgNegativeRate"].int
            var reasons: [String] = []
            if abs(vc) > 50 { reasons.append(vc > 0 ? "声量较基线高\(vc)%" : "声量较基线低\(abs(vc))%") }
            if nrc > 10 { reasons.append("负面率较基线高\(nrc)个百分点") }
            if ec > 100 { reasons.append("互动量较基线高\(ec)%") }
            comparison = [
                "volumeChange": JSON(vc), "engagementChange": JSON(ec), "negativeRateChange": JSON(nrc),
                "positiveRateChange": JSON(t["positiveRate"].int - baseline["avgPositiveRate"].int),
                "volumeVsMax": JSON(baseline["maxVolume"].num > 0 ? Num.jsRound(t["total"].num / baseline["maxVolume"].num * 100) : 0),
                "isAnomalous": JSON(!reasons.isEmpty), "anomalyReasons": JSON(reasons),
            ]
        }
        return ["baseline": baseline, "today": todayStats ?? .null, "comparison": comparison, "dailyStats": JSON(daily)]
    }

    // MARK: - 用户行为学习阈值

    static func adaptiveAlertThresholds() -> JSON? {
        let behaviors = store.read("alert-behavior.json").array
        if behaviors.count < 10 { return nil }
        let weekAgo = Tm.nowMs - 7 * 86_400_000
        let recent = behaviors.filter { Tm.parseMs($0["at"]) > weekAgo }
        if recent.count < 5 { return nil }
        let total = Double(recent.count)
        let ack = Double(recent.filter { $0["action"].s == "ack" }.count) / total
        let pin = Double(recent.filter { $0["action"].s == "pin" }.count) / total
        let snooze = Double(recent.filter { $0["action"].s == "snooze" }.count) / total
        var adj = 0
        if ack > 0.7 { adj = 15 } else if ack > 0.5 { adj = 8 } else if pin > 0.4 { adj = -10 } else if pin > 0.2 { adj = -5 }
        return ["alertThresholdAdjust": JSON(adj), "basedOn": JSON(recent.count), "ackRatio": JSON(Num.jsRound(ack * 100)),
                "pinRatio": JSON(Num.jsRound(pin * 100)), "snoozeRatio": JSON(Num.jsRound(snooze * 100))]
    }

    // MARK: - 概况（generateSummary）

    static let knownCelebs = ["胡歌", "王俊凯", "王源", "易烊千玺", "杨幂", "赵丽颖", "迪丽热巴", "肖战", "王一博", "蔡徐坤", "鹿晗", "张艺兴", "黄子韬",
                              "周杰伦", "林俊杰", "薛之谦", "华晨宇", "邓紫棋", "李现", "杨洋", "朱一龙", "龚俊", "刘亦菲", "杨紫", "关晓彤", "鞠婧祎",
                              "虞书欣", "赵露思", "白鹿", "谭松韵", "宋茜", "唐嫣", "刘诗诗", "范冰冰", "章子怡", "巩俐", "周迅", "汤唯", "舒淇",
                              "成龙", "吴京", "黄渤", "沈腾", "贾玲", "张译", "吴磊"]

    static func platformState(_ h: JSON) -> (String, String) {
        let err = h["lastError"].s
        let fails = h["consecutiveFailures"].int
        if h["totalSuccesses"].int == 0 && h["totalFailures"].int >= 10 { return ("unconfigured", "未配置或依赖缺失") }
        if h["cookieExpired"].bool || Rx.test("登录已过期|cookie|auth|unauthorized", err, .caseInsensitive) || fails >= 3 {
            return ("down", err.isEmpty ? "登录失效或连续失败" : err)
        }
        if Rx.test("验证码|限流|403|安全验证|captcha|rate\\s*limit|forbidden", err, .caseInsensitive) || fails >= 1 {
            return ("degraded", err.isEmpty ? "触发风控或限流" : err)
        }
        return ("healthy", "可用")
    }

    static func generateSummary(_ slug: String, _ keyword: JSON) -> JSON? {
        let dates = store.resultDates(slug)
        if dates.isEmpty { return nil }
        let todayResults = todayResults(slug)
        let fresh = filterByFreshness(todayResults, windowMs: 3 * 86_400_000)
        var pos = 0, neg = 0, neu = 0
        var pri: [String: Int] = ["P0": 0, "P1": 0, "P2": 0, "P3": 0]
        for r in fresh {
            let s = r["sentiment"].str("中性").trimmed
            if s == "正面" { pos += 1 } else if s == "负面" { neg += 1 } else { neu += 1 }
            let p = r["priority"].str("P2")
            if pri[p] != nil { pri[p]! += 1 }
        }
        let total = fresh.count
        let posPct = total > 0 ? Num.jsRound(Double(pos) / Double(total) * 100) : 0
        let negPct = Double(total > 0 ? Num.jsRound(Double(neg) / Double(total) * 100) : 0)

        let timeline = store.timeline(slug)
        let sevenAgo = Tm.nowMs - 7 * 86_400_000
        let totals7 = timeline.filter { $0["ts"].num >= sevenAgo }.map { $0["total"].num }.filter { $0 >= 0 }
        let avg7 = totals7.isEmpty ? 0 : Double(Num.jsRound(Num.avg(totals7)))
        let sd7 = totals7.count > 1 ? Num.stddev(totals7) : 0
        let cv = avg7 > 0 ? sd7 / avg7 : 0
        let change = avg7 > 0 ? Double(Num.jsRound((Double(total) - avg7) / avg7 * 1000)) / 10 : 0
        let trend = change > 10 ? "up" : change < -10 ? "down" : "stable"
        let baselineData = calculateBaseline(slug)
        let baselineNeg = baselineData?["baseline"]["avgNegativeRate"].num ?? 0
        let dyn = dynThresholds(baselineNegRate: baselineNeg, volumeCV: cv)

        // 热门话题 + 关键人物
        var topicCounts: [String: Int] = [:]
        var persons: [String: Int] = [:]
        let kwName = keyword["name"].s
        for r in todayResults {
            let text = r.textTC
            for t in hashtags(text) { topicCounts["#\(t)#", default: 0] += 1 }
            let full = text + " " + r["author"].s
            for m in Rx.all("@([^\\s@#,，。！？!?:：;；\\n]{2,15})", full) {
                let n = m[1].trimmed
                if n.lowercased() != kwName.lowercased() && n.count >= 2 { persons[n, default: 0] += 1 }
            }
            for c in knownCelebs where c != kwName && full.contains(c) { persons[c, default: 0] += 1 }
        }
        let hotTopics = topicCounts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(3).map { $0.key }
        let keyPersons: [JSON] = persons.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.prefix(8).map { ["name": JSON($0.key), "mentions": JSON($0.value)] }

        // 传播路径
        let spreadPath = buildSpreadPath(todayResults, total: total)

        // 风险
        let p0 = pri["P0"]!, p1 = pri["P1"]!
        var risk = 0.0
        risk += p0 > 0 ? 100 : 0
        risk += p1 > 0 ? 20 : 0
        risk += negPct >= dyn.negAlert ? 45 : negPct >= dyn.negWarn ? 20 : 0
        risk += change >= dyn.volumeAlert ? 35 : change >= dyn.volumeWarn ? 15 : 0
        risk += (p1 > 0 && neg > pos) ? 10 : 0
        let adj = adaptiveAlertThresholds()?["alertThresholdAdjust"].num ?? 0
        let alertTh = 80 + adj, warnTh = 35 + floor(adj / 2)
        let status: String, statusText: String, emoji: String
        func i(_ d: Double) -> String { String(Int(d)) }
        if risk >= alertTh {
            status = "alert"; emoji = "🔴"
            statusText = p0 > 0 ? "发现高优先级舆情" : (negPct >= dyn.negAlert ? "负面舆情占比过高（>\(i(dyn.negAlert))%）" : "声量异常突增（>\(i(dyn.volumeAlert))%）")
        } else if risk >= warnTh {
            status = "warning"; emoji = "⚠️"
            statusText = negPct >= dyn.negWarn ? "负面舆情偏多（>\(i(dyn.negWarn))%）" : (change >= dyn.volumeWarn ? "声量明显上升（>\(i(dyn.volumeWarn))%）" : "存在重要舆情需关注")
        } else {
            status = "normal"; statusText = "舆情平稳"; emoji = "✅"
        }
        var reasons: [String] = []
        if change >= dyn.volumeWarn { reasons.append("声量突增") }
        if negPct >= dyn.negWarn { reasons.append("负面上升") }
        if p0 > 0 { reasons.append("P0触发") }
        if p1 >= 3 { reasons.append("P1密集") }
        if hotTopics.count >= 2 { reasons.append("跨话题扩散") }
        if Set(todayResults.map { $0.platformName }).count >= 3 { reasons.append("跨平台扩散") }
        let hints = status == "alert" ? ["先核实源头", "准备回应口径", "盯评论区拐点"] : status == "warning" ? ["持续观察30-60分钟", "关注是否跨平台外溢", "跟进高互动内容"] : ["常规巡检", "关注晚间波动"]
        let summaryText = "今日 \(total) 条提及 · 正面 \(posPct)% · \(p0 > 0 ? "\(p0) 条P0" : "无 P0")"

        // 地震预警
        var quakeReasons: [String] = []
        let changeStr = change == change.rounded() ? String(Int(change)) : String(change)
        if change >= max(50, dyn.volumeWarn) { quakeReasons.append("声量较7日均值上升 \(changeStr)%") }
        let negDelta = Num.round1(negPct - baselineNeg)
        if negDelta >= max(8, dyn.negWarn * 0.4) { quakeReasons.append("负面率较基线上升 \(negDelta)pp") }
        if p0 > 0 { quakeReasons.append("出现 \(p0) 条 P0") }
        if p1 >= 3 { quakeReasons.append("高风险内容增多（P1=\(p1)）") }
        var quakeScore = 0.0
        quakeScore += change >= max(80, dyn.volumeAlert) ? 35 : change >= max(50, dyn.volumeWarn) ? 18 : 0
        quakeScore += negDelta >= max(12, dyn.negAlert * 0.5) ? 30 : negDelta >= max(8, dyn.negWarn * 0.4) ? 15 : 0
        quakeScore += p0 > 0 ? 30 : 0
        quakeScore += p1 >= 3 ? 10 : 0
        let quakeLevel = quakeScore >= 70 ? "critical" : quakeScore >= 45 ? "warning" : quakeScore >= 25 ? "watch" : "none"

        // 平台
        let health = store.read("platform-health.json")
        var platforms: [String: JSON] = [:]
        for (plat, count) in countBy(todayResults, { $0.platformName }) {
            let h = health[plat]
            let (state, reason) = platformState(h)
            platforms[plat] = ["count": JSON(count), "healthy": JSON(state == "healthy"), "state": JSON(state), "stateReason": JSON(reason), "lastSuccess": h["lastSuccessAt"]]
        }
        let sched = Engine.scheduleInfo(keyword)
        let engine: JSON = ["enabled": sched["enabled"], "effectiveInterval": sched["effectiveIntervalMinutes"], "intervalReason": sched["intervalReason"],
                            "nextRunAt": sched["nextRunAt"], "lastRunAt": sched["lastRunAt"]]

        // 置信度
        let states = platforms.values.map { $0["state"].s }
        let degraded = states.filter { $0 == "degraded" }.count, down = states.filter { $0 == "down" }.count
        let diversity = Set(todayResults.map { $0.platformName }).count
        let fallbackHits = todayResults.filter { $0["search_method"].s.contains("降级") }.count
        let fallbackRatio = total > 0 ? Double(fallbackHits) / Double(total) : 0
        let highEng = todayResults.filter { $0.engagement >= 2000 }.count
        let coverage: Double = total >= 300 ? 20 : total >= 120 ? 16 : total >= 50 ? 11 : total >= 20 ? 6 : 2
        let cross: Double = diversity >= 6 ? 20 : diversity >= 4 ? 15 : diversity >= 3 ? 10 : diversity >= 2 ? 6 : 2
        let riskEv: Double = p0 > 0 ? min(25, 12 + Double(p0) * 4) : (p1 >= 10 ? 14 : p1 >= 3 ? 8 : 3)
        let sentSig: Double = negPct >= dyn.negAlert ? 15 : negPct >= dyn.negWarn ? 9 : posPct >= 60 ? 3 : 5
        let engSup: Double = highEng >= 8 ? 12 : highEng >= 4 ? 8 : highEng >= 1 ? 4 : 1
        let platPen = min(14, Double(down * 5 + degraded * 2))
        let fbPen: Double = fallbackRatio >= 0.5 ? 10 : fallbackRatio >= 0.25 ? 6 : fallbackRatio > 0 ? 2 : 0
        let dataConf = max(0, min(100, Num.jsRound((coverage + cross + engSup) * 1.35 - platPen - fbPen)))
        let riskConf = max(0, min(100, Num.jsRound((riskEv + sentSig) * 2.35 + (p0 > 0 ? 8 : 0))))
        let conf = max(0, min(100, Num.jsRound(Double(riskConf) * 0.55 + Double(dataConf) * 0.45)))
        func grade(_ v: Int) -> String { v >= 72 ? "A" : v >= 48 ? "B" : "C" }
        var confReasons: [String] = []
        if diversity >= 4 { confReasons.append("跨平台证据充分") }
        if p0 > 0 { confReasons.append("存在\(p0)条P0证据") }
        if negPct >= dyn.negWarn { confReasons.append("负面信号明显") }
        if fallbackRatio >= 0.25 { confReasons.append("降级结果占比较高") }
        if down > 0 { confReasons.append("部分平台不可用") }

        return [
            "status": JSON(status), "statusText": JSON(statusText), "statusEmoji": JSON(emoji), "summary": JSON(summaryText),
            "reasons": JSON(Array(reasons.prefix(5))), "actionHints": JSON(Array(hints.prefix(3))), "hotTopics": JSON(Array(hotTopics)),
            "baseline": ["avg7d": JSON(avg7), "changePercent": JSON(change), "trend": JSON(trend)],
            "sentiment": ["positive": JSON(pos), "negative": JSON(neg), "neutral": JSON(neu), "positivePercent": JSON(posPct)],
            "priority": JSON(pri), "platforms": JSON(platforms),
            "confidence": JSON(grade(conf)), "confidenceScore": JSON(conf),
            "riskConfidence": JSON(grade(riskConf)), "riskConfidenceScore": JSON(riskConf),
            "dataConfidence": JSON(grade(dataConf)), "dataConfidenceScore": JSON(dataConf),
            "confidenceReasons": JSON(Array(confReasons.prefix(4))),
            "certaintyLevel": JSON(grade(conf)), "certaintyScore": JSON(conf),
            "keyPersons": JSON(keyPersons), "spreadPath": JSON(spreadPath),
            "quake": ["level": JSON(quakeLevel), "score": JSON(quakeScore), "reasons": JSON(Array(quakeReasons.prefix(3)))],
            "riskScore": JSON(risk),
            "engine": engine,
        ]
    }

    static func emptySummary(_ text: String) -> JSON {
        ["status": "normal", "statusText": JSON(text), "statusEmoji": "✅", "summary": JSON(text == "暂无数据" ? "暂无搜索数据" : text), "hotTopics": [],
         "baseline": ["avg7d": 0, "changePercent": 0, "trend": "stable"],
         "sentiment": ["positive": 0, "negative": 0, "neutral": 0, "positivePercent": 0],
         "priority": ["P0": 0, "P1": 0, "P2": 0, "P3": 0], "platforms": [:],
         "engine": ["enabled": false, "effectiveInterval": 0, "intervalReason": "", "nextRunAt": nil, "lastRunAt": nil]]
    }

    static func buildSpreadPath(_ todayResults: [JSON], total: Int) -> [JSON] {
        struct Cand { let r: JSON; let fp: Set<String>; let ts: Double }
        let cands = todayResults.filter { $0["title"].s.count >= 4 }
            .map { r in Cand(r: r, fp: Set(segment((r["title"].s + " " + r["content"].s.prefixStr(100)).trimmed)), ts: r.resultTs) }
            .filter { $0.fp.count >= 2 }
            .sorted { $0.ts < $1.ts }
            .prefix(400)
        let arr = Array(cands)
        var assigned = Set<Int>()
        var clusters: [(title: String, members: Int, plats: [String: (first: Double, count: Int)])] = []
        for i in 0..<arr.count where clusters.count < 20 {
            if assigned.contains(i) { continue }
            let seed = arr[i]
            var plats: [String: (first: Double, count: Int)] = [seed.r.platformName: (seed.ts, 1)]
            var members = 1
            assigned.insert(i)
            for j in (i + 1)..<max(i + 1, arr.count) where !assigned.contains(j) {
                let c = arr[j]
                if jaccard(seed.fp, c.fp) >= 0.35 {
                    assigned.insert(j)
                    members += 1
                    let p = c.r.platformName
                    var cur = plats[p] ?? (c.ts, 0)
                    cur.count += 1
                    if c.ts > 0 && (cur.first == 0 || c.ts < cur.first) { cur.first = c.ts }
                    plats[p] = cur
                }
            }
            if plats.count >= 2 { clusters.append((seed.r["title"].s, members, plats)) }
        }
        var path: [JSON] = clusters.map { c in
            let chain: [JSON] = c.plats.map { (p, info) -> JSON in
                ["platform": JSON(p), "firstSeen": JSON(info.first > 0 ? Tm.isoMs(info.first) : ""), "count": JSON(info.count)]
            }.sorted { $0["firstSeen"].s < $1["firstSeen"].s }
            return ["event": JSON(c.title.prefixStr(50)), "platformCount": JSON(c.plats.count), "totalMentions": JSON(c.members), "chain": JSON(chain)]
        }.sorted { $0["totalMentions"].int > $1["totalMentions"].int }
        path = Array(path.prefix(5))
        if path.isEmpty {
            var simple: [String: (first: String, count: Int)] = [:]
            for r in todayResults {
                let p = r.platformName
                let t = r["created_time"].truthy ? r["created_time"].s : r["searched_at"].s
                var cur = simple[p] ?? (t, 0)
                cur.count += 1
                if !t.isEmpty && (cur.first.isEmpty || t < cur.first) { cur.first = t }
                simple[p] = cur
            }
            let chain: [JSON] = simple.filter { $0.value.count > 0 }.sorted { $0.value.first < $1.value.first }
                .map { ["platform": JSON($0.key), "firstSeen": JSON($0.value.first), "count": JSON($0.value.count)] }
            if !chain.isEmpty { path.append(["event": "综合", "platformCount": JSON(chain.count), "totalMentions": JSON(total), "chain": JSON(chain)]) }
        }
        return path
    }

    // MARK: - 事件聚合

    static func lifecycle(_ ts: [Double]) -> String {
        let s = ts.filter { $0 > 0 }.sorted()
        if s.count < 2 { return "new" }
        let span = s.last! - s.first!
        let recent = Double(s.filter { $0 >= Tm.nowMs - 4 * 3_600_000 }.count) / Double(s.count)
        if span < 2 * 3_600_000 { return "new" }
        if recent > 0.6 { return "rising" }
        if recent > 0.3 { return "peak" }
        return "declining"
    }

    static func aggregateEvents(_ results: [JSON]) -> JSON {
        if results.isEmpty {
            return ["events": [], "ungrouped": [], "stats": ["totalEvents": 0, "totalResults": 0, "groupedResults": 0, "ungroupedResults": 0, "crossPlatformEvents": 0]]
        }
        var work = results
        if results.count > 200 {
            let cutoff = Tm.nowMs - 86_400_000
            let recent = results.filter { $0.resultTs >= cutoff }
            work = recent.isEmpty ? Array(results.prefix(200)) : Array(recent.prefix(600))
        }
        let resultTags = work.map { hashtags($0.textTC) }
        var tagIndex: [String: Set<Int>] = [:]
        for (i, tags) in resultTags.enumerated() { for t in tags { tagIndex[t, default: []].insert(i) } }
        var groups: [[String]] = []
        var tagToGroup: [String: Int] = [:]
        for (tag, set) in tagIndex.sorted(by: { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }) {
            if tagToGroup[tag] != nil { continue }
            var merged = false
            for gi in 0..<groups.count {
                var gr = Set<Int>()
                for gt in groups[gi] { gr.formUnion(tagIndex[gt] ?? []) }
                let overlap = Double(set.intersection(gr).count) / Double(min(set.count, max(gr.count, 1)))
                let first = groups[gi][0]
                if overlap > 0.3 || tag.contains(first) || first.contains(tag) {
                    groups[gi].append(tag); tagToGroup[tag] = gi; merged = true; break
                }
            }
            if !merged { tagToGroup[tag] = groups.count; groups.append([tag]) }
        }
        var assigned = Set<Int>()
        var clusters: [(idx: [Int], tags: [String])] = []
        for g in groups {
            var ev = Set<Int>()
            for t in g { ev.formUnion(tagIndex[t] ?? []) }
            assigned.formUnion(ev)
            clusters.append((ev.sorted(), g))
        }
        let untagged = (0..<work.count).filter { !assigned.contains($0) }
        let lim = Array(untagged.prefix(150))
        var simAssigned = Set<Int>()
        let segs = Dictionary(uniqueKeysWithValues: lim.map { ($0, Set(segment(work[$0]["title"].s))) })
        for (i, ri) in lim.enumerated() {
            if simAssigned.contains(ri) { continue }
            let ta = work[ri]["title"].s, tsA = work[ri].resultTs
            var cl = [ri]
            simAssigned.insert(ri)
            for rj in lim.dropFirst(i + 1) where !simAssigned.contains(rj) {
                let tb = work[rj]["title"].s, tsB = work[rj].resultTs
                if tsA > 0 && tsB > 0 && abs(tsA - tsB) > 86_400_000 { continue }
                if !ta.isEmpty && !tb.isEmpty && (ta.count > tb.count * 3 || tb.count > ta.count * 3) { continue }
                if jaccard(segs[ri] ?? [], segs[rj] ?? []) > 0.3 { cl.append(rj); simAssigned.insert(rj) }
            }
            if cl.count >= 2 { assigned.formUnion(cl); clusters.append((cl, [])) }
        }
        var events: [JSON] = []
        for (n, c) in clusters.enumerated() {
            let items = c.idx.map { work[$0] }
            var plats: [String: Int] = [:]
            var details: [String: JSON] = [:]
            var sen: [String: Int] = ["正面": 0, "负面": 0, "中性": 0]
            var pri: [String: Int] = ["P0": 0, "P1": 0, "P2": 0, "P3": 0]
            var totalEng = 0.0
            var ts: [Double] = []
            for it in items {
                let p = it.platformName
                plats[p, default: 0] += 1
                let e = it.engagement
                var d = details[p] ?? ["count": 0, "totalEngagement": 0, "topResult": nil, "topEngagement": 0]
                d["count"] = JSON(d["count"].int + 1)
                d["totalEngagement"] = JSON(d["totalEngagement"].num + e)
                if e > d["topEngagement"].num {
                    d["topEngagement"] = JSON(e)
                    d["topResult"] = ["title": it["title"], "author": it["author"], "url": it["url"], "engagement": JSON(e)]
                }
                details[p] = d
                let s = (it["sentiment"].truthy ? it["sentiment"].s : it["msg_type"].str("中性")).trimmed
                if sen[s] != nil { sen[s]! += 1 } else { sen["中性"]! += 1 }
                let pp = it["priority"].str("P3")
                if pri[pp] != nil { pri[pp]! += 1 }
                totalEng += e
                let t = it.resultTs
                if t > 0 { ts.append(t) }
            }
            let total = Double(max(items.count, 1))
            let posR = Double(sen["正面"]!) / total, negR = Double(sen["负面"]!) / total, neuR = Double(sen["中性"]!) / total
            let label = posR > 0.5 ? "正面" : negR > 0.3 ? "偏负面" : negR > 0.1 ? "中偏负" : posR > 0.2 ? "偏正面" : "中性"
            let sorted = items.sorted { $0.engagement > $1.engagement }
            let top = sorted.first
            let mainTag = c.tags.sorted { (tagIndex[$0]?.count ?? 0) > (tagIndex[$1]?.count ?? 0) }.first
            let name = mainTag.map { "#\($0)#" } ?? (top?["title"].s ?? "未命名事件").prefixStr(30)
            let maxP = pri["P0"]! > 0 ? "P0" : pri["P1"]! > 0 ? "P1" : pri["P2"]! > 0 ? "P2" : "P3"
            let heat = Num.jsRound(Double(plats.count) * log2(totalEng + 1) * (1 + Double(min(items.count, 50)) / 10))
            let vts = ts.sorted()
            events.append([
                "id": JSON("evt_\(n)"), "name": JSON(name.isEmpty ? "未命名事件" : name),
                "hashtags": JSON(mainTag.map { ["#\($0)#"] } ?? []), "tags": JSON(c.tags),
                "platforms": JSON(plats), "platformDetails": JSON(details), "platformCount": JSON(plats.count),
                "totalCount": JSON(items.count), "totalEngagement": JSON(totalEng), "maxPriority": JSON(maxP),
                "sentiment": JSON(sen),
                "sentimentPercent": ["positive": JSON(Num.jsRound(posR * 100)), "neutral": JSON(Num.jsRound(neuR * 100)), "negative": JSON(Num.jsRound(negR * 100))],
                "sentimentLabel": JSON(label), "heatScore": JSON(min(100, heat)), "lifecycle": JSON(lifecycle(ts)),
                "firstSeen": vts.first.map { JSON(Tm.isoMs($0)) } ?? .null, "lastSeen": vts.last.map { JSON(Tm.isoMs($0)) } ?? .null,
                "topContent": top.map { t -> JSON in
                    ["title": t["title"], "content": t["content"], "platform": t["platform"], "author": t["author"], "engagement": JSON(t.engagement), "url": t["url"]]
                } ?? .null,
                "results": JSON(sorted),
            ])
        }
        events.sort { $0["heatScore"].num > $1["heatScore"].num }
        let ungrouped = work.enumerated().filter { !assigned.contains($0.offset) }.map { $0.element }
        return ["events": JSON(events), "ungrouped": JSON(ungrouped),
                "stats": ["totalEvents": JSON(events.count), "totalResults": JSON(work.count), "groupedResults": JSON(work.count - ungrouped.count),
                          "ungroupedResults": JSON(ungrouped.count), "crossPlatformEvents": JSON(events.filter { $0["platformCount"].int > 1 }.count)]]
    }

    // MARK: - 联想词提取

    static let assocStop: Set<String> = ["的", "了", "是", "在", "我", "有", "和", "就", "不", "人", "都", "一", "一个", "上", "也", "很", "到", "说", "要", "去", "你", "会", "着", "没有", "看", "好", "自己", "这"]

    static func extractAssociationTerms(_ results: [JSON], primary: String) -> [JSON] {
        if results.isEmpty { return [] }
        let p = primary.lowercased()
        var cands: [String: (count: Int, eng: Double, sources: Set<String>, display: String)] = [:]
        func add(_ term: String, _ eng: Double, _ src: String) {
            let k = term.lowercased()
            var e = cands[k] ?? (0, 0, [], term)
            e.count += 1; e.eng += eng; e.sources.insert(src)
            cands[k] = e
        }
        for it in results {
            let text = it.textTC
            let eng = it.engagement
            for m in Rx.all("#([^#\\s]{2,25})#", text) {
                let clean = m[1].trimmed
                if clean.lowercased().contains(p) {
                    let ev = clean.lowercased().replacingOccurrences(of: p, with: "").trimmed
                    if ev.count >= 2 { add(ev, eng, "hashtag_event") }
                    add(clean, eng, "hashtag")
                } else if clean.count >= 2 { add(clean, eng, "hashtag") }
            }
            for m in Rx.all("@([^\\s:：,，@]{2,20})", text) {
                let n = m[1].trimmed
                if !n.lowercased().contains(p) && n.count >= 2 { add(n, eng, "mention") }
            }
            for m in Rx.all("[\\u4e00-\\u9fa5]{2,6}", text) {
                let ph = m[0]
                if !ph.contains(primary) && !assocStop.contains(ph) && ph.count >= 2 { add(ph, eng, "phrase") }
            }
        }
        let now = Tm.iso()
        var scored: [JSON] = []
        for (_, v) in cands where v.display.count >= 2 {
            let score = Double(v.count) * 3 + log2(v.eng + 1) * 2
            scored.append(["term": JSON(v.display), "score": JSON(Num.round2(score)), "count": JSON(v.count), "sources": JSON(v.sources.sorted()),
                           "discoveredAt": JSON(now), "lastSearchedAt": nil, "hitCount": 0, "missCount": 0])
        }
        scored.sort { $0["score"].num > $1["score"].num }
        return Array(scored.prefix(15))
    }
}
