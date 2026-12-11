import Foundation

/// 详情页各分析模块（叙事 / 洞察 / 预测 / 热度 / 传播 / 策略 / 实体 / 历史 / 规律 / 里程碑 / 对比 / 总览）
extension Analysis {

    // MARK: 叙事 narrative
    static func narrative(_ slug: String, name: String) -> JSON {
        var all: [JSON] = []
        for i in 0...2 { all += store.dayResults(slug, Tm.dayOffset(-i)) }
        var seen = Set<String>()
        all = all.filter { r in
            let k = r["id"].truthy ? r["id"].s : (r["url"].truthy ? r["url"].s : r["title"].s + r["platform"].s)
            if seen.contains(k) { return false }
            seen.insert(k); return true
        }
        let cutoff = Tm.nowMs - 86_400_000
        var results = all
        let withTime = all.filter { $0["created_time"].truthy }
        if Double(withTime.count) > Double(all.count) * 0.5 {
            let f = all.filter { r in
                if !r["created_time"].truthy { return true }
                let t = Tm.parseMs(r["created_time"].s)
                return t <= 0 || t >= cutoff
            }
            if !f.isEmpty { results = f }
        }
        if results.isEmpty { results = all }
        results = results.filter { r in
            let txt = r.textTC.trimmed
            if txt.isEmpty { return false }
            var plain = Rx.replace("https?://\\S+", txt, "")
            plain = Rx.replace("[\\s\\p{P}\\p{S}]+", plain, "")
            if plain.count < 4 { return false }
            if Rx.test("^(转发微博|全文|网页链接|原图|视频)$", plain, .caseInsensitive) { return false }
            return true
        }
        if results.isEmpty { return ["narrative": "暂无数据。", "segments": []] }
        func influence(_ r: JSON) -> Double {
            var b = r["likes"].num * 0.15 + r["comments"].num * 0.45 + r["shares"].num * 0.4
            switch r["priority"].s { case "P0": b += 30; case "P1": b += 15; case "P2": b += 6; default: break }
            let p = r["platform"].s
            b += (p == "微博" || p == "Twitter/X") ? 6 : (p == "抖音" || p == "小红书" ? 4 : 2)
            return b
        }
        func topBy(_ a: [JSON]) -> JSON? { a.max { influence($0) < influence($1) } }
        var segs: [JSON] = []
        let total = Double(results.count)
        let negC = results.filter { classifyBucket($0) == "negative" }.count
        let negRate = Double(negC) / total
        let bl = calculateBaseline(slug)
        let blNeg = (bl?["baseline"]["avgNegativeRate"].num ?? 0) / 100
        let volCV: Double = {
            let arr = (bl?["dailyStats"].array ?? []).map { $0["total"].num }.filter { $0 > 0 }
            if arr.count < 2 { return 0 }
            let m = Num.avg(arr); return m > 0 ? Num.stddev(arr) / m : 0
        }()
        let dyn = dynThresholds(baselineNegRate: blNeg * 100, volumeCV: volCV)
        let nw = dyn.negWarn / 100, na = dyn.negAlert / 100
        let overall = negRate > na ? "需要关注" : negRate > nw ? "有波动" : "整体平稳"
        segs.append(["type": "overview", "text": JSON("最近24小时\(name)相关舆情\(overall)，共\(results.count)条内容。"), "filter": nil])
        let mid = Tm.nowMs - 12 * 3_600_000
        var first = 0, second = 0
        for r in results {
            let t = Tm.parseMs(r["created_time"].s)
            if t > 0 { if t < mid { first += 1 } else { second += 1 } }
        }
        if first + second >= 10 {
            let ratio = first > 0 ? Num.jsRound(Double(second - first) / Double(first) * 100) : (second > 0 ? 100 : 0)
            if ratio >= 35 { segs.append(["type": "trend", "text": JSON("近12小时声量明显上行（较前12小时+\(ratio)%）。"), "filter": nil]) }
            else if ratio <= -30 { segs.append(["type": "trend", "text": JSON("近12小时声量回落（较前12小时\(ratio)%），热度正在降温。"), "filter": nil]) }
        }
        var topicPlats: [String: Set<String>] = [:]
        for r in results { for t in Rx.all("#([^#]+)#", r.textTC).map({ $0[1] }) { topicPlats[t, default: []].insert(r["platform"].s) } }
        let cross = topicPlats.filter { $0.value.count >= 2 }.map { (topic, plats) -> (String, Set<String>, [JSON], Double, Double) in
            let tr = results.filter { $0.textTC.contains(topic) }
            let eng = tr.reduce(0) { $0 + $1.engagement }
            return (topic, plats, tr, eng, Double(plats.count) * 20 + Double(tr.count) * 2 + log10(eng + 10) * 10)
        }.sorted { $0.4 > $1.4 }
        if let t = cross.first {
            segs.append(["type": "cross_platform", "text": JSON("#\(t.0)# 话题跨\(t.1.count)个平台传播（\(t.1.sorted().joined(separator: "、"))），共\(t.2.count)条，总互动\(Num.fmtEng(t.3))。"), "filter": ["topic": JSON(t.0)]])
        }
        let p0 = results.filter { $0["priority"].s == "P0" }, p1 = results.filter { $0["priority"].s == "P1" }
        if let top = topBy(p0) {
            segs.append(["type": "alert", "text": JSON("🚨 发现\(p0.count)条P0级内容，最严重的是\"\(top["title"].s.prefixStr(30))\"（\(top["platform"].s)），需要立即关注。"), "filter": ["priority": "P0"]])
        } else if let top = topBy(p1) {
            segs.append(["type": "warning", "text": JSON("⚠️ \(p1.count)条P1级内容需要关注，重点是\"\(top["title"].s.prefixStr(24))\"。"), "filter": ["priority": "P1"]])
        }
        let avgEng = results.reduce(0) { $0 + $1.engagement } / total
        let mult: Double = volCV > 0.6 ? 6 : volCV > 0.3 ? 5 : 4
        let hot = results.filter { $0.engagement > avgEng * mult }
        if let top = topBy(hot) {
            let te = top.engagement
            let m = avgEng > 0 ? max(1, Num.jsRound(te / avgEng)) : 1
            segs.append(["type": "hot", "text": JSON("🔥 \"\(top["title"].s.prefixStr(25))\"互动量\(Num.fmtEng(te))，是平均值的\(m)倍。"), "filter": ["hot": true]])
        }
        let negs = results.filter { classifyBucket($0) == "negative" }
        if !negs.isEmpty && negRate > max(0.08, nw * 0.6) {
            let topPlat = countBy(negs) { $0["platform"].s }.max { $0.value < $1.value }?.key ?? "未知"
            segs.append(["type": "negative", "text": JSON("负面内容\(negs.count)条（占\(Num.jsRound(negRate * 100))%），主要来自\(topPlat)。"), "filter": ["sentiment": "negative"]])
        }
        let pc = countBy(results) { $0["platform"].s }
        if let tp = pc.max(by: { $0.value < $1.value }) {
            segs.append(["type": "platform", "text": JSON("声量最大的平台是\(tp.key)（\(tp.value)条），\(pc.count)个平台有数据。"), "filter": ["platform": JSON(tp.key)]])
        }
        if let b = bl, b["comparison"].isObject {
            let c = b["comparison"]
            if c["volumeChange"].num > dyn.volumeWarn {
                segs.append(["type": "baseline", "text": JSON("声量较7天均值高\(c["volumeChange"].int)%（基线\(b["baseline"]["avgVolume"].int)条/天）。"), "filter": nil])
            } else if c["volumeChange"].num < -max(20, Double(Num.jsRound(dyn.volumeWarn * 0.6))) {
                segs.append(["type": "baseline", "text": JSON("声量较7天均值低\(abs(c["volumeChange"].int))%，低于正常水平。"), "filter": nil])
            }
            if c["negativeRateChange"].num > max(8, Double(Num.jsRound(dyn.negWarn * 0.4))) {
                segs.append(["type": "warning", "text": JSON("负面率\(b["today"]["negativeRate"].int)%，较基线高\(c["negativeRateChange"].int)个百分点，需要关注。"), "filter": ["sentiment": "negative"]])
            }
            if c["engagementChange"].num > max(80, dyn.volumeWarn) && b["baseline"]["avgEngagement"].num > 0 {
                segs.append(["type": "hot", "text": JSON(String(format: "互动量是日常的%.1f倍。", b["today"]["totalEngagement"].num / b["baseline"]["avgEngagement"].num)), "filter": nil])
            }
        }
        if !p0.isEmpty || negRate > na {
            segs.append(["type": "action", "text": "建议立即查看P0与负面高传播内容，优先核查来源并准备回应口径。", "filter": ["priority": "P0"]])
        } else if !cross.isEmpty || !hot.isEmpty {
            segs.append(["type": "action", "text": "建议持续跟踪头部话题扩散路径，关注是否向更多平台外溢。", "filter": nil])
        } else {
            segs.append(["type": "action", "text": "建议保持常规监测节奏，重点观察晚间时段是否出现新波动。", "filter": nil])
        }
        var seenT = Set<String>(), compact: [JSON] = []
        for s in segs where !seenT.contains(s["type"].s) {
            seenT.insert(s["type"].s); compact.append(s)
            if compact.count >= 6 { break }
        }
        return ["narrative": JSON(compact.map { $0["text"].s }.joined(separator: " ")), "segments": JSON(compact)]
    }

    // MARK: 洞察 insights
    static func insights(_ slug: String, name: String) -> JSON {
        let today = todayResults(slug)
        if today.isEmpty {
            return ["summary": JSON("\(name)近24小时暂无新数据。"), "keyFindings": [], "riskAssessment": ["level": "low", "factors": ["暂无数据"], "recommendation": "等待数据采集"], "topContent": []]
        }
        let total = Double(today.count)
        var pos = 0, neg = 0, eng = 0.0
        var pri: [String: Int] = ["P0": 0, "P1": 0, "P2": 0, "P3": 0]
        for r in today {
            let s = r["sentiment"].str("中性").trimmed
            if s == "正面" { pos += 1 } else if s == "负面" { neg += 1 }
            eng += r.engagement
            let p = r["priority"].str("P2"); if pri[p] != nil { pri[p]! += 1 }
        }
        let posP = Num.jsRound(Double(pos) / total * 100), negP = Num.jsRound(Double(neg) / total * 100)
        let plats = countBy(today) { $0.platformName }.sorted { $0.value > $1.value }
        let topPlats = plats.prefix(2).map { $0.key }
        let yEng = store.dayResults(slug, Tm.dayOffset(-1)).reduce(0) { $0 + $1.engagement }
        let engChange = yEng > 0 ? Num.jsRound((eng - yEng) / yEng * 100) : 0
        let sDesc = posP > 60 ? "以正面为主" : negP > 40 ? "以负面为主" : "以中性为主"
        let eDesc = engChange > 0 ? "上升\(engChange)%" : engChange < 0 ? "下降\(abs(engChange))%" : "持平"
        let summary = "\(name)近24小时舆情\(sDesc)(正面\(posP)%)，主要集中在\(topPlats.joined(separator: "和"))。互动量较昨日\(eDesc)，共\(today.count)条提及。"
        var findings: [JSON] = []
        if abs(engChange) > 50 { findings.append(["type": "trend", "text": JSON("互动量24小时内\(eDesc)"), "severity": JSON(abs(engChange) > 100 ? "warning" : "info")]) }
        if negP > 15 { findings.append(["type": "sentiment", "text": JSON("负面情感占比\(negP)%"), "severity": JSON(negP > 30 ? "warning" : "info")]) }
        if plats.count > 3 { findings.append(["type": "spread", "text": JSON("话题已扩散到\(plats.count)个平台"), "severity": "info"]) }
        if pri["P0"]! > 0 { findings.append(["type": "priority", "text": JSON("发现\(pri["P0"]!)条P0紧急舆情"), "severity": "critical"]) }
        if pri["P1"]! > 0 { findings.append(["type": "priority", "text": JSON("发现\(pri["P1"]!)条P1重要舆情"), "severity": "warning"]) }
        var level = "low", factors: [String] = [], rec: [String] = []
        if pri["P0"]! > 0 || negP > 40 {
            level = "high"
            if pri["P0"]! > 0 { factors.append("存在P0紧急舆情") }
            if negP > 40 { factors.append("负面情感占比过高") }
            rec.append("建议立即关注并制定应对方案")
        } else if negP > 25 || engChange > 200 {
            level = "medium"
            if negP > 25 { factors.append("负面情感偏多") }
            if engChange > 200 { factors.append("声量异常突增") }
            rec.append("建议密切关注舆情走向")
        } else {
            factors += ["负面情感占比较低", "无敏感话题"]
            rec.append("持续监控，暂无需干预")
        }
        let top: [JSON] = today.sorted { $0.engagement > $1.engagement }.prefix(3).enumerated().map { i, r in
            ["title": JSON(r["title"].s), "platform": JSON(r["platform"].s), "url": JSON(r["url"].s), "author": JSON(r["author"].s),
             "engagement": JSON(r.engagement), "priority": JSON(r["priority"].str("P2")), "sentiment": JSON(r["sentiment"].str("中性")),
             "reason": JSON(i == 0 ? "互动量最高" : r["priority"].s == "P0" ? "P0紧急" : "高互动")]
        }
        return ["summary": JSON(summary), "keyFindings": JSON(findings),
                "riskAssessment": ["level": JSON(level), "factors": JSON(factors), "recommendation": JSON(rec.joined(separator: "；"))],
                "topContent": JSON(top),
                "stats": ["total": JSON(today.count), "posPercent": JSON(posP), "negPercent": JSON(negP), "totalEngagement": JSON(eng), "platformCount": JSON(plats.count)]]
    }

    // MARK: 预测 predictions
    static func predictions(_ slug: String) -> JSON {
        let today = todayResults(slug)
        if today.isEmpty { return ["predictions": []] }
        var preds: [JSON] = []
        var tp: [String: (Set<String>, Double)] = [:]
        for r in today {
            for t in hashtags(r.textTC) {
                var e = tp[t] ?? ([], 0); e.0.insert(r.platformName); e.1 += r.engagement; tp[t] = e
            }
        }
        let allP = ["微博", "知乎", "小红书", "抖音", "Twitter/X", "新闻媒体", "百度贴吧", "B站", "微信公众号", "快手", "豆瓣"]
        for (topic, info) in tp.sorted(by: { $0.value.1 > $1.value.1 }) where info.0.count <= 2 && info.1 > 5000 {
            let missing = allP.filter { !info.0.contains($0) }.prefix(3)
            preds.append(["type": "spread", "icon": "🔮",
                          "text": JSON("话题 #\(topic)# 目前仅在\(info.0.sorted().joined(separator: "、"))出现(互动\(Num.fmtEng(info.1)))，可能在2-4小时内扩散到\(missing.joined(separator: "、"))"),
                          "confidence": JSON(min(0.9, 0.5 + info.1 / 50000))])
        }
        let tl = store.timeline(slug)
        if tl.count >= 2 {
            let totals = tl.suffix(3).map { $0["total"].num }
            let a = totals[totals.count - 2], b = totals[totals.count - 1]
            if b > a && a > 0 {
                let g = Num.jsRound((b - a) / a * 100)
                if g > 50, let top = today.max(by: { $0.engagement < $1.engagement }), top.engagement > 100 {
                    preds.append(["type": "engagement", "icon": "📈",
                                  "text": JSON("内容「\(top["title"].s.prefixStr(30))」互动量增长迅速(+\(g)%)，预计6小时内突破\(Num.fmtEng(top.engagement * 2))"),
                                  "confidence": JSON(min(0.85, 0.4 + Double(g) / 500))])
                }
            }
        }
        let h = Tm.hourCST()
        var act: (String, String, Double)?
        if h < 12 { act = ("12:00", "14:00", 0.7) } else if h < 18 { act = ("20:00", "22:00", 0.8) } else if h < 20 { act = ("20:00", "23:00", 0.85) }
        if let a = act {
            preds.append(["type": "activity", "icon": "📡", "text": JSON("根据社交媒体活跃规律，\(a.0)-\(a.1) 为高活跃时段，引擎已准备加速"), "confidence": JSON(a.2)])
        }
        return ["predictions": JSON(Array(preds.prefix(5)))]
    }

    // MARK: 热度 heat-analysis
    static func heat(_ slug: String) -> JSON {
        let tl = store.timeline(slug)
        let today = todayResults(slug)
        let vol = min(100, Double(today.count) * 2)
        let eng = today.reduce(0) { $0 + $1.engagement }
        let engS = min(100, log2(eng + 1) * 8)
        var si = 0.0
        if !today.isEmpty {
            let pn = today.filter { ["正面", "负面"].contains($0["sentiment"].str("中性").trimmed) }.count
            si = min(100, Double(pn) / Double(today.count) * 100)
        }
        let cp = min(100, Double(Set(today.map { $0.platformName }).count) * 15)
        let cur = Num.jsRound(vol * 0.3 + engS * 0.4 + si * 0.2 + cp * 0.1)
        let hist: [JSON] = tl.suffix(20).map { p in
            let v = min(100, p["total"].num * 2)
            let e = min(100, log2(p["total"].num * 50 + 1) * 8)
            let c = min(100, Double(p["platforms"].object.count) * 15)
            return ["ts": p["ts"], "heat": JSON(Num.jsRound(v * 0.3 + e * 0.4 + 50 * 0.2 + c * 0.1))]
        }
        var trend = "stable"
        if hist.count >= 2 {
            let a = Num.avg(hist.suffix(3).map { $0["heat"].num })
            if Double(cur) > a * 1.2 { trend = "rising" } else if Double(cur) < a * 0.8 { trend = "falling" }
        }
        let c = Double(cur)
        return ["currentHeat": JSON(min(100, cur)), "heatTrend": JSON(trend), "heatHistory": JSON(hist),
                "heatFactors": ["volume": JSON(Num.jsRound(vol)), "engagement": JSON(Num.jsRound(engS)), "sentiment_intensity": JSON(Num.jsRound(si)), "cross_platform": JSON(Num.jsRound(cp))],
                "prediction": ["next6h": JSON(Num.jsRound(trend == "rising" ? c * 1.1 : trend == "falling" ? c * 0.85 : c * 0.95)),
                               "next24h": JSON(Num.jsRound(trend == "rising" ? c * 0.9 : trend == "falling" ? c * 0.6 : c * 0.75)),
                               "confidence": JSON(hist.count >= 3 ? 0.6 : 0.3)]]
    }

    // MARK: 传播 spread-analysis
    static func spread(_ slug: String, name: String) -> JSON {
        let all = readAll(slug)
        if all.isEmpty { return ["keyword": JSON(name), "firstSeen": nil, "spreadPath": [], "crossPlatformDelay": "无数据", "dominantPlatform": nil] }
        let withTime = all.map { r -> (JSON, Double) in
            let raw = r["created_time"].truthy ? r["created_time"].s : r["searched_at"].s
            return (r, Tm.parseMs(raw))
        }.filter { $0.1 > 0 }.sorted { $0.1 < $1.1 }
        var pm: [String: [(JSON, Double)]] = [:]
        var order: [String] = []
        for x in withTime {
            let p = x.0.platformName
            if pm[p] == nil { order.append(p) }
            pm[p, default: []].append(x)
        }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = Tm.cst
        var path: [JSON] = order.map { p in
            let items = pm[p]!
            let first = Date(timeIntervalSince1970: items[0].1 / 1000)
            var hb: [Int: Int] = [:]
            for it in items { hb[cal.component(.hour, from: Date(timeIntervalSince1970: it.1 / 1000)), default: 0] += 1 }
            let peak = hb.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value } ?? (key: 0, value: 0)
            return ["platform": JSON(p), "firstTime": JSON(Tm.iso(first)),
                    "firstTimeShort": JSON(String(format: "%02d:%02d", cal.component(.hour, from: first), cal.component(.minute, from: first))),
                    "count": JSON(items.count), "peakTime": JSON(String(format: "%02d:00", peak.key)), "peakCount": JSON(peak.value)]
        }
        path.sort { Tm.parseMs($0["firstTime"].s) < Tm.parseMs($1["firstTime"].s) }
        var firstSeen: JSON = .null
        if let f = path.first, let w = withTime.first {
            firstSeen = ["platform": f["platform"], "time": f["firstTime"], "post": ["title": w.0["title"], "url": w.0["url"], "author": w.0["author"]]]
        }
        var delay = "无数据"
        if path.count >= 2 {
            let f = Tm.parseMs(path[0]["firstTime"].s)
            let ds = path.dropFirst().map { Tm.parseMs($0["firstTime"].s) - f }
            delay = "平均跨平台传播延迟: \(Num.jsRound(Num.avg(ds) / 60000))分钟"
        }
        let dom = path.max { $0["count"].int < $1["count"].int }
        return ["keyword": JSON(name), "firstSeen": firstSeen, "spreadPath": JSON(path), "crossPlatformDelay": JSON(delay), "dominantPlatform": dom?["platform"] ?? .null]
    }

    // MARK: 策略 strategy（content_strategy.py）
    static let contentTypes: [(String, [String])] = [
        ("演技", ["演技", "演员", "表演", "角色", "电影", "电视剧", "拍摄", "导演", "剧情", "票房"]),
        ("颜值", ["颜值", "帅", "美", "好看", "长相", "五官", "气质", "素颜", "造型"]),
        ("穿搭", ["穿搭", "穿着", "搭配", "时尚", "品牌", "衣服", "造型", "机场", "look", "私服"]),
        ("综艺", ["综艺", "节目", "真人秀", "录制", "嘉宾", "主持", "搞笑", "游戏"]),
        ("音乐", ["音乐", "新歌", "专辑", "演唱会", "歌曲", "mv", "唱歌", "歌词", "巡演"]),
        ("代言", ["代言", "品牌", "广告", "合作", "推广", "代言人", "官宣", "联名"]),
        ("公益", ["公益", "慈善", "捐款", "志愿", "爱心", "基金"]),
        ("私生活", ["恋情", "结婚", "女友", "男友", "约会", "私生活", "感情", "家庭"]),
        ("粉丝互动", ["粉丝", "应援", "打call", "超话", "生日", "周年", "见面会"]),
    ]

    static func strategy(_ slug: String, name: String, days: Int) -> JSON {
        var all: [JSON] = []
        for i in 0..<days { all += store.dayResults(slug, Tm.dayOffset(-i)) }
        if all.isEmpty { return ["contentTypes": [:], "timing": [:], "recommendations": [], "totalAnalyzed": 0, "message": "数据不足，无法生成策略建议"] }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = Tm.cst
        var hourE: [Int: (Int, Double)] = [:], wdE: [Int: (Int, Double)] = [:]
        struct TS { var count = 0; var likes = 0.0; var comments = 0.0; var shares = 0.0; var pos = 0; var neg = 0; var plats: [String: Int] = [:]; var top: [JSON] = [] }
        var types: [String: TS] = [:]
        for r in all {
            let e = r.engagement
            let ms = Tm.parseMs(r["created_time"].s)
            if ms > 0 {
                let d = Date(timeIntervalSince1970: ms / 1000)
                let h = cal.component(.hour, from: d), wd = (cal.component(.weekday, from: d) + 5) % 7
                var a = hourE[h] ?? (0, 0); a.0 += 1; a.1 += e; hourE[h] = a
                var b = wdE[wd] ?? (0, 0); b.0 += 1; b.1 += e; wdE[wd] = b
            }
            let text = r.textTC.lowercased()
            let matched = contentTypes.map { ($0.0, $0.1.filter { text.contains($0) }.count) }.filter { $0.1 >= 1 }.sorted { $0.1 > $1.1 }.prefix(3).map { $0.0 }
            let s = (r["sentiment"].truthy ? r["sentiment"].s : r["msg_type"].s).lowercased()
            for t in (matched.isEmpty ? ["其他"] : Array(matched)) {
                var st = types[t] ?? TS()
                st.count += 1; st.likes += r["likes"].num; st.comments += r["comments"].num; st.shares += r["shares"].num
                st.plats[r["platform"].str("未知"), default: 0] += 1
                if s.contains("正面") || s.contains("positive") || s.contains("偏正") { st.pos += 1 } else if s.contains("负面") || s.contains("negative") || s.contains("偏负") { st.neg += 1 }
                st.top.append(["title": JSON(r["title"].s.prefixStr(60)), "engagement": JSON(e), "platform": JSON(r["platform"].str("未知"))])
                types[t] = st
            }
        }
        var ct: [(String, JSON)] = []
        for (t, st) in types where st.count >= 2 {
            let n = Double(st.count)
            let best = st.plats.max { $0.value < $1.value }?.key ?? "未知"
            ct.append((t, ["count": JSON(st.count), "avgLikes": JSON(Num.jsRound(st.likes / n)), "avgComments": JSON(Num.jsRound(st.comments / n)),
                           "avgShares": JSON(Num.jsRound(st.shares / n)), "avgEngagement": JSON(Num.jsRound((st.likes + st.comments + st.shares) / n)),
                           "positiveRate": JSON(Num.jsRound(Double(st.pos) / n * 100)), "negativeRate": JSON(Num.jsRound(Double(st.neg) / n * 100)),
                           "bestPlatform": JSON(best), "platforms": JSON(st.plats),
                           "topContent": JSON(Array(st.top.sorted { $0["engagement"].num > $1["engagement"].num }.prefix(3)))]))
        }
        ct.sort { $0.1["avgEngagement"].num > $1.1["avgEngagement"].num }
        var bestHours: [String: JSON] = [:]
        for (h, v) in hourE.filter({ $0.value.0 >= 3 }).sorted(by: { $0.value.1 / Double($0.value.0) > $1.value.1 / Double($1.value.0) }).prefix(5) {
            bestHours[String(h)] = JSON(Num.jsRound(v.1 / Double(v.0)))
        }
        let wdNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        var bestWd: [String: JSON] = [:]
        for (w, v) in wdE where v.0 >= 3 { bestWd[wdNames[w]] = JSON(Num.jsRound(v.1 / Double(v.0))) }
        let timing: JSON = ["bestHours": JSON(bestHours), "bestWeekdays": JSON(bestWd)]
        var recs: [JSON] = []
        for (t, s) in ct.prefix(3) where s["avgEngagement"].num > 0 {
            recs.append(["type": "high_engagement", "priority": "medium", "title": JSON("\(t)类内容表现优秀"),
                         "suggestion": JSON("建议多发\(t)类内容，平均互动量\(s["avgEngagement"].int)，最佳平台\(s["bestPlatform"].s)"),
                         "data": ["contentType": JSON(t), "avgEngagement": s["avgEngagement"], "bestPlatform": s["bestPlatform"]]])
        }
        for (t, s) in ct where s["negativeRate"].num > 40 && s["count"].int >= 5 {
            recs.append(["type": "counter_negative", "priority": "high", "title": JSON("\(t)话题负面率偏高(\(s["negativeRate"].int)%)"),
                         "suggestion": JSON("建议发布正面\(t)相关内容扭转印象，优先在\(s["bestPlatform"].s)发布"),
                         "data": ["contentType": JSON(t), "negativeRate": s["negativeRate"]]])
        }
        if let bh = bestHours.max(by: { $0.value.num < $1.value.num }) {
            recs.append(["type": "timing", "priority": "low", "title": JSON("最佳发布时间：\(bh.key)点"),
                         "suggestion": JSON("\(bh.key)点发布的内容平均互动量\(bh.value.int)，建议优先在此时段发布"), "data": timing])
        }
        if let bd = bestWd.max(by: { $0.value.num < $1.value.num }) {
            recs.append(["type": "timing", "priority": "low", "title": JSON("最佳发布日：\(bd.key)"), "suggestion": JSON("\(bd.key)发布的内容平均互动量\(bd.value.int)"), "data": timing])
        }
        var recentP: [String: Int] = [:]
        let weekAgo = Tm.nowMs - 7 * 86_400_000
        for r in all where Tm.parseMs(r["created_time"].s) >= weekAgo { recentP[r["platform"].s, default: 0] += 1 }
        for p in Set(all.map { $0["platform"].s }).sorted() where !p.isEmpty && (recentP[p] ?? 0) < 3 {
            recs.append(["type": "platform_gap", "priority": "medium", "title": JSON("\(p)近期内容较少"),
                         "suggestion": JSON("\(p)近7天仅\(recentP[p] ?? 0)条内容，建议增加发布频率维持存在感"), "data": ["platform": JSON(p), "recentCount": JSON(recentP[p] ?? 0)]])
        }
        let order = ["high": 0, "medium": 1, "low": 2]
        recs = recs.enumerated().sorted { (order[$0.element["priority"].s] ?? 9, $0.offset) < (order[$1.element["priority"].s] ?? 9, $1.offset) }.map { $0.element }
        var ctObj: [String: JSON] = [:]
        for (k, v) in ct { ctObj[k] = v }
        return ["contentTypes": JSON(ctObj), "contentTypeOrder": JSON(ct.map { $0.0 }), "timing": timing, "recommendations": JSON(recs), "totalAnalyzed": JSON(all.count), "daysAnalyzed": JSON(days), "keyword": JSON(name)]
    }

    // MARK: 时段对比 compare（单关键词）
    static func periodCompare(_ slug: String, period: String) -> JSON {
        let hours: Double = period == "7d" ? 168 : period == "48h" ? 48 : 24
        let cur = Tm.nowMs - hours * 3_600_000, prev = cur - hours * 3_600_000
        let all = readAll(slug)
        func t(_ r: JSON) -> Double { Tm.parseMs(r["searched_at"].truthy ? r["searched_at"].s : r["created_time"].s) }
        let c = all.filter { t($0) >= cur }, p = all.filter { let x = t($0); return x >= prev && x < cur }
        func m(_ rs: [JSON]) -> JSON {
            let pos = rs.filter { $0["sentiment"].s.trimmed == "正面" }.count
            let tot = Double(max(rs.count, 1))
            return ["volume": JSON(rs.count), "engagement": JSON(rs.reduce(0) { $0 + $1.engagement }), "sentiment": JSON(Num.round2(Double(pos) / tot))]
        }
        let cm = m(c), pmv = m(p)
        func pct(_ a: Double, _ b: Double) -> String {
            if b == 0 { return a > 0 ? "+∞" : "0%" }
            let v = (a - b) / b * 100
            return (v > 0 ? "+" : "") + String(format: "%.1f", v) + "%"
        }
        var anomalies: [JSON] = []
        for k in ["volume", "engagement"] {
            let a = cm[k].num, b = pmv[k].num
            if b != 0 && abs((a - b) / b * 100) > 100 { anomalies.append(["metric": JSON(k), "change": JSON(pct(a, b)), "isAnomaly": true, "reason": "远超正常波动范围"]) }
        }
        return ["period": JSON(period), "current": cm, "previous": pmv,
                "changes": ["volume": JSON(pct(cm["volume"].num, pmv["volume"].num)), "engagement": JSON(pct(cm["engagement"].num, pmv["engagement"].num)), "sentiment": JSON(pct(cm["sentiment"].num, pmv["sentiment"].num))],
                "anomalies": JSON(anomalies)]
    }

    // MARK: 实体
    static func entity(_ slug: String) -> JSON? {
        let e = store.read("results/\(slug)/entity.json")
        if !e.isObject { return nil }
        return ensureProfile(e)
    }
    static func ensureProfile(_ e0: JSON) -> JSON {
        var e = e0
        if !e["profile"].isObject { e["profile"] = ["sourceAffinity": [:], "aliasAffinity": [:], "platformAffinity": [:], "updatedAt": nil] }
        for k in ["sourceAffinity", "aliasAffinity", "platformAffinity"] where !e["profile"][k].isObject { e["profile"][k] = [:] }
        return e
    }

    static let celebNames = ["胡歌", "王俊凯", "王源", "易烊千玺", "杨幂", "赵丽颖", "迪丽热巴", "肖战", "王一博", "蔡徐坤", "鹿晗", "吴亦凡", "张艺兴", "黄子韬",
                             "周杰伦", "林俊杰", "薛之谦", "华晨宇", "邓紫棋", "李现", "杨洋", "朱一龙", "龚俊", "张新成", "刘亦菲", "杨紫", "关晓彤", "鞠婧祎",
                             "虞书欣", "赵露思", "白鹿", "谭松韵", "宋茜", "唐嫣", "刘诗诗", "范冰冰", "李冰冰", "章子怡", "巩俐", "周迅", "汤唯", "舒淇",
                             "成龙", "李连杰", "甄子丹", "吴京", "黄渤", "沈腾", "贾玲", "张译", "吴磊", "张子枫", "欧阳娜娜", "周也", "赵今麦", "张婧仪"]

    /// entity_discover.py
    static func discover(_ results: [JSON], keyword: String, existingAliases: [String]) -> JSON {
        let aliasSet = Set(existingAliases.map { $0.lowercased() })
        var author: [String: Double] = [:], tag: [String: Double] = [:], mention: [String: Double] = [:], person: [String: Double] = [:]
        let kw = keyword.trimmed
        let family = kw.isEmpty ? "" : String(kw.prefix(1))
        func weight(_ r: JSON) -> Double {
            var w = 1.0
            let ms = Tm.parseMs(r["created_time"].s)
            if ms > 0 {
                let h = max(0, (Tm.nowMs - ms) / 3_600_000)
                w = h <= 6 ? 1.25 : h <= 24 ? 1.15 : h <= 72 ? 1.0 : h <= 168 ? 0.85 : 0.7
            }
            let sc = r["likes"].num * 0.2 + r["comments"].num * 0.8 + r["shares"].num
            w *= sc >= 20000 ? 1.35 : sc >= 5000 ? 1.2 : sc >= 1000 ? 1.1 : 1.0
            let p = r["platform"].s
            w *= ["微博", "Twitter/X", "Twitter"].contains(p) ? 1.2 : ["抖音", "小红书", "B站"].contains(p) ? 1.1 : 1.0
            return w
        }
        func official(_ s: String) -> Bool { ["官方", "工作室", "后援会", "影迷会", "官博", "Studio", "office"].contains { s.contains($0) } }
        for r in results {
            let w = weight(r)
            let a = r["author"].s.trimmed
            if !a.isEmpty { author[a, default: 0] += w }
            let text = r.textTC.trimmed
            var tags = Set(Rx.all("#([^#\\s]{2,30})#", text).map { $0[1].trimmed })
            tags.formUnion(Rx.all("(?<!\\w)#([^#\\s]{2,30})(?!\\w)", text).map { $0[1].trimmed })
            for t in tags where !kw.isEmpty && t.contains(kw) { tag[t, default: 0] += w }
            for m in Rx.all("@([\\w\\u4e00-\\u9fa5\\-·]{2,30})", text) where !m[1].trimmed.isEmpty { mention[m[1].trimmed, default: 0] += w }
            for c in celebNames where c != kw && text.contains(c) && (kw.isEmpty || text.contains(kw)) { person[c, default: 0] += w }
        }
        func conf(_ s: Double, _ m: Double) -> Double { m <= 0 ? 0 : Num.round2(min(1, s / m)) }
        var accounts: [JSON] = [], hashtagsOut: [JSON] = [], persons: [JSON] = [], aliases: [JSON] = []
        let ai = author.sorted { $0.value > $1.value }.prefix(15)
        if let mx = ai.first?.value {
            for (n, s) in ai where s >= 1.8 && (kw.isEmpty || n.contains(kw) || official(n)) {
                accounts.append(["name": JSON(n), "count": JSON(Num.jsRound(s)), "confidence": JSON(conf(s * (official(n) ? 1.15 : 1), mx)), "type": "weibo_account"])
            }
        }
        let ti = tag.sorted { $0.value > $1.value }.prefix(20)
        if let mx = ti.first?.value {
            for (t, s) in ti where s >= 1.6 {
                hashtagsOut.append(["tag": JSON("#\(t)#"), "count": JSON(Num.jsRound(s)), "type": "hashtag", "platform": "weibo", "confidence": JSON(conf(s, mx))])
            }
        }
        let pi = person.sorted { $0.value > $1.value }.prefix(12)
        if let mx = pi.first?.value {
            for (p, s) in pi where s >= 1.8 { persons.append(["name": JSON(p), "count": JSON(Num.jsRound(s)), "confidence": JSON(conf(s, mx)), "type": "related_person"]) }
        }
        let mi = mention.sorted { $0.value > $1.value }.prefix(30)
        if let mx = mi.first?.value {
            for (m, s) in mi {
                if s < 2 || (!kw.isEmpty && (kw.contains(m) || m.contains(kw))) || aliasSet.contains(m.lowercased()) || m.count > 8 { continue }
                let cn = m.unicodeScalars.contains { $0.value >= 0x4e00 && $0.value <= 0x9fa5 }
                let c: Double
                if !family.isEmpty && m.contains(family) && cn { c = conf(s, mx) } else { if s < 3 { continue }; c = conf(s * 0.85, mx) }
                aliases.append(["alias": JSON(m), "count": JSON(Num.jsRound(s)), "confidence": JSON(c)])
            }
        }
        return ["accounts": JSON(Array(accounts.prefix(8))), "hashtags": JSON(Array(hashtagsOut.prefix(12))), "related_persons": JSON(Array(persons.prefix(8))), "aliases": JSON(Array(aliases.prefix(8)))]
    }

    static func entitySuggestions(_ slug: String, name: String) -> JSON {
        let all = recentDays(slug, 3)
        if all.isEmpty { return ["suggestions": []] }
        let e = entity(slug)
        let existing = (e?["sources"].array ?? []).map { $0["name"].truthy ? $0["name"].s : ($0["tag"].truthy ? $0["tag"].s : $0["id"].s) }
        let sa = e?["profile"]["sourceAffinity"] ?? .null, aa = e?["profile"]["aliasAffinity"] ?? .null, pa = e?["profile"]["platformAffinity"] ?? .null
        var authorC: [String: Double] = [:], tagC: [String: Double] = [:], personC: [String: Double] = [:]
        for r in all {
            let eng = r["likes"].num * 0.2 + r["comments"].num * 0.8 + r["shares"].num
            var w = 1.0
            if eng >= 5000 { w += 0.3 } else if eng >= 1000 { w += 0.15 }
            let p = r["platform"].s, a = r["author"].s.trimmed, text = r.textTC
            if p == "微博" || p == "Twitter/X" { w += 0.15 }
            if pa[p].num > 0 { w += min(0.35, pa[p].num / 120) }
            if sa[a].num > 0 { w += min(0.45, sa[a].num / 100) }
            for (al, sc) in aa.object where !al.isEmpty && text.contains(al) { w += min(0.3, sc.num / 120); break }
            if !a.isEmpty { authorC[a, default: 0] += w }
            var tags = Set(Rx.all("#([^#\\s]{2,25})#", text).map { $0[1] })
            tags.formUnion(Rx.all("(?:^|\\s)#([^#\\s]{2,25})(?=\\s|$)", text).map { $0[1] })
            for t in tags where !name.isEmpty && t.trimmed.contains(name) { tagC["#\(t.trimmed)#", default: 0] += w }
            for c in celebNames where c != name && text.contains(c) && (name.isEmpty || text.contains(name)) { personC[c, default: 0] += w }
        }
        var out: [JSON] = []
        for (a, s) in authorC.sorted(by: { $0.value > $1.value }).prefix(8) where s >= 2 && !name.isEmpty && (a.contains(name) || Rx.test("官方|工作室|后援会", a)) && !existing.contains(a) {
            out.append(["type": "weibo_account", "name": JSON(a), "count": JSON(Num.jsRound(s)), "confidence": JSON(min(s / 6, 1))])
        }
        for (t, s) in tagC.sorted(by: { $0.value > $1.value }).prefix(12) where s >= 2 && !existing.contains(t) {
            out.append(["type": "hashtag", "tag": JSON(t), "count": JSON(Num.jsRound(s)), "platform": "weibo", "confidence": JSON(min(s / 8, 1))])
        }
        for (p, s) in personC.sorted(by: { $0.value > $1.value }).prefix(8) where s >= 2 && !existing.contains(p) {
            out.append(["type": "related_person", "name": JSON(p), "count": JSON(Num.jsRound(s)), "confidence": JSON(min(s / 6, 1))])
        }
        return ["suggestions": JSON(out)]
    }

    // MARK: 历史 / 规律 / 里程碑
    static func history(_ slug: String, start: String, end: String) -> JSON {
        var days: [JSON] = []
        var grand = 0
        for d in store.resultDates(slug).sorted() {
            if !start.isEmpty && d < start { continue }
            if !end.isEmpty && d > end { continue }
            let rs = store.dayResults(slug, d)
            grand += rs.count
            var pos = 0, neg = 0, neu = 0
            for r in rs {
                let s = r["sentiment"].str("中性")
                if s == "正面" || s == "偏正面" { pos += 1 } else if ["负面", "偏负面", "中偏负"].contains(s) { neg += 1 } else { neu += 1 }
            }
            var tf: [String: Int] = [:]
            for r in rs { let t = r["title"].s.prefixStr(40); if !t.isEmpty { tf[t, default: 0] += 1 } }
            let top: [JSON] = tf.sorted { $0.value > $1.value }.prefix(3).map { ["title": JSON($0.key), "count": JSON($0.value)] }
            days.append(["date": JSON(d), "count": JSON(rs.count), "sentiment": ["pos": JSON(pos), "neg": JSON(neg), "neu": JSON(neu)],
                         "platforms": JSON(countBy(rs) { $0["platform"].str("未知") }), "topTitles": JSON(top)])
        }
        return ["days": JSON(days), "total": JSON(grand)]
    }

    static func patterns(_ slug: String) -> JSON {
        let files = Array(store.resultDates(slug).prefix(14))
        if files.isEmpty { return ["weekday": [], "hourly": [], "insight": ""] }
        var wc = [Int](repeating: 0, count: 7), wd = [Int](repeating: 0, count: 7), hc = [Int](repeating: 0, count: 24)
        var total = 0
        var cal = Calendar(identifier: .gregorian); cal.timeZone = Tm.cst
        for f in files {
            guard let date = Tm.dayDate(f) else { continue }
            let dow = cal.component(.weekday, from: date.addingTimeInterval(12 * 3600)) - 1
            wd[dow] += 1
            let rs = store.dayResults(slug, f)
            wc[dow] += rs.count
            total += rs.count
            for r in rs {
                let ms = Tm.parseMs(r["created_time"].s)
                if ms > 0 { hc[cal.component(.hour, from: Date(timeIntervalSince1970: ms / 1000))] += 1 }
            }
        }
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let avg: [JSON] = (0..<7).map { ["day": JSON(names[$0]), "avg": JSON(wd[$0] > 0 ? Num.jsRound(Double(wc[$0]) / Double(wd[$0])) : 0), "total": JSON(wc[$0])] }
        let peak = avg.reduce(avg[0]) { $0["avg"].num >= $1["avg"].num ? $0 : $1 }
        let peakHour = hc.firstIndex(of: hc.max() ?? 0) ?? 0
        var insight = ""
        if total > 20 {
            insight = "过去\(files.count)天分析：\(peak["day"].s)声量最高（日均\(peak["avg"].int)条）"
            if hc.reduce(0, +) > 0 { insight += "，\(peakHour):00 是发布高峰时段" }
        }
        return ["weekday": JSON(avg), "hourly": JSON((0..<24).map { ["hour": JSON($0), "count": JSON(hc[$0])] as JSON }),
                "peakDay": peak["day"], "peakHour": JSON(peakHour), "insight": JSON(insight), "analyzedDays": JSON(files.count)]
    }

    static func milestones(_ slug: String) -> JSON {
        let files = store.resultDates(slug).sorted()
        if files.count < 2 { return ["milestones": []] }
        let daily = files.map { ($0, store.dayResults(slug, $0)) }
        var ms: [JSON] = []
        for i in 1..<daily.count {
            let prev = daily[i - 1], cur = daily[i]
            if prev.1.isEmpty { continue }
            let ch = Double(cur.1.count - prev.1.count) / Double(prev.1.count) * 100
            if ch >= 100 && cur.1.count >= 20 {
                var tf: [String: Int] = [:]
                for r in cur.1 { let t = r["title"].s.prefixStr(50); if t.count > 4 { tf[t, default: 0] += 1 } }
                let top = tf.max { $0.value < $1.value }?.key ?? ""
                var pos = 0, neg = 0
                for r in cur.1 {
                    let s = r["sentiment"].s
                    if s == "正面" || s == "偏正面" { pos += 1 } else if ["负面", "偏负面", "中偏负"].contains(s) { neg += 1 }
                }
                ms.append(["date": JSON(cur.0), "count": JSON(cur.1.count), "prevCount": JSON(prev.1.count), "changePercent": JSON(Num.jsRound(ch)),
                           "title": JSON(top), "sentiment": JSON(neg > pos ? "负面主导" : pos > neg ? "正面主导" : "中性"),
                           "level": JSON(ch >= 300 ? "critical" : ch >= 200 ? "warning" : "notice")])
            }
        }
        return ["milestones": JSON(Array(ms.reversed()))]
    }

    // MARK: 结果互动趋势 result-trends
    static func resultTrends(_ slug: String) -> JSON {
        let today = todayResults(slug), yest = store.dayResults(slug, Tm.dayOffset(-1))
        func rid(_ r: JSON) -> String { r["id"].truthy ? r["id"].s : (r["_id"].truthy ? r["_id"].s : r["url"].s) }
        var prev: [String: Double] = [:]
        for r in yest { let k = rid(r); if !k.isEmpty { prev[k] = r.engagement } }
        var trends: [String: JSON] = [:]
        for r in today {
            let k = rid(r); if k.isEmpty { continue }
            let cur = r.engagement
            var trend = "stable", vel = "slow", delta = 0.0
            if let p = prev[k], p > 0 {
                delta = cur - p
                let pct = delta / p * 100
                if pct > 100 || delta > 1000 { trend = "exploding"; vel = "fast" }
                else if pct > 20 { trend = "rising"; vel = delta > 500 ? "fast" : "moderate" }
                else if pct < -20 { trend = "declining"; vel = "slow" }
            } else if prev[k] == nil && cur > 100 {
                trend = "rising"; vel = cur > 500 ? "fast" : "moderate"; delta = cur
            }
            trends[k] = ["engagementDelta": JSON(delta), "trend": JSON(trend), "velocity": JSON(vel)]
        }
        return ["trends": JSON(trends)]
    }

    // MARK: 图表 chart-data（precomputeChartData）
    static func mergeBuckets(_ points: [JSON], ts: Double) -> JSON {
        var plats: [String: Double] = [:]
        var sen: [String: Double] = ["正面": 0, "负面": 0, "中性": 0]
        var pri: [String: Double] = ["P0": 0, "P1": 0, "P2": 0, "P3": 0]
        for p in points {
            for (k, v) in p["platforms"].object { plats[k, default: 0] += v.num }
            for (k, v) in p["sentiment"].object where sen[k] != nil { sen[k]! += v.num }
            for (k, v) in p["priority"].object where pri[k] != nil { pri[k]! += v.num }
        }
        return ["ts": JSON(ts), "total": JSON(points.reduce(0) { $0 + $1["total"].num }), "platforms": JSON(plats), "sentiment": JSON(sen), "priority": JSON(pri)]
    }

    static func chartData(_ slug: String) -> JSON {
        let tl = store.timeline(slug).filter { $0["total"].double != nil }
        let now = Tm.nowMs
        let last24: [JSON] = tl.filter { $0["platforms"].isObject && $0["ts"].num >= now - 86_400_000 }.suffix(48).map {
            ["ts": $0["ts"], "total": $0["total"], "platforms": $0["platforms"], "sentiment": $0["sentiment"].isObject ? $0["sentiment"] : [:],
             "priority": $0["priority"].isObject ? $0["priority"] : [:], "associationTerms": $0["associationTerms"].isArray ? $0["associationTerms"] : []]
        }
        var buckets: [Int: [JSON]] = [:]
        for p in tl where p["platforms"].isObject && p["ts"].num >= now - 7 * 86_400_000 { buckets[Int(p["ts"].num / 86_400_000), default: []].append(p) }
        let last7: [JSON] = buckets.keys.sorted().suffix(7).map { mergeBuckets(buckets[$0]!, ts: Double($0) * 86_400_000) }
        let activity: [JSON] = tl.suffix(50).map {
            ["ts": $0["ts"], "trigger": JSON($0["trigger"].str("auto")), "total": JSON($0["total"].num), "searchTerms": $0["searchTerms"].isArray ? $0["searchTerms"] : [],
             "associationTerms": $0["associationTerms"].isArray ? $0["associationTerms"] : [], "adaptiveInterval": $0["adaptiveInterval"],
             "priority": $0["priority"].isObject ? $0["priority"] : [:], "sentiment": $0["sentiment"].isObject ? $0["sentiment"] : [:]]
        }
        return ["updatedAt": JSON(now), "summary": ["last24h": JSON(last24), "last7d": JSON(last7)], "activity": JSON(activity)]
    }

    // MARK: 总览 dashboard / 多关键词对比
    static func dashboard() -> JSON {
        let kws = Engine.keywords()
        let today = Tm.day()
        let out: [JSON] = kws.map { kw in
            let slug = kw["slug"].s
            let sm = generateSummary(slug, kw) ?? [:]
            let daily: [JSON] = (0...6).reversed().map { i in
                let ds = Tm.dayOffset(-i)
                return ["date": JSON(ds), "count": JSON(store.dayResults(slug, ds).count)]
            }
            var ps: [String: JSON] = [:]
            for r in store.dayResults(slug, today) {
                let p = r["platform"].str("未知")
                var e = ps[p] ?? ["positive": 0, "negative": 0, "neutral": 0]
                let s = r["sentiment"].str("中性")
                let k = (s == "正面" || s == "偏正面") ? "positive" : ["负面", "偏负面", "中偏负"].contains(s) ? "negative" : "neutral"
                e[k] = JSON(e[k].int + 1)
                ps[p] = e
            }
            return ["slug": JSON(slug), "name": kw["name"], "stats": Engine.keywordStats(slug),
                    "status": JSON(sm["status"].str("normal")), "statusText": JSON(sm["statusText"].str("平稳")), "statusEmoji": JSON(sm["statusEmoji"].str("✅")),
                    "confidence": JSON(sm["confidence"].str("C")), "riskScore": JSON(sm["riskScore"].num), "quake": sm["quake"].isObject ? sm["quake"] : [:],
                    "keyPersons": JSON(Array(sm["keyPersons"].array.prefix(3))), "spreadPath": JSON(Array(sm["spreadPath"].array.prefix(2))),
                    "dailyCounts": JSON(daily), "platformSentiment": JSON(ps), "enabled": JSON(kw["autoRefreshEnabled"].bool)]
        }
        return ["keywords": JSON(out), "generatedAt": JSON(Tm.iso())]
    }

    static func multiCompare(slugs: [String], range: Int) throws -> JSON {
        let kws = Engine.keywords()
        let colors = ["#6366f1", "#f43f5e", "#22c55e", "#f59e0b", "#06b6d4"]
        var matched: [JSON] = []
        for (i, s) in slugs.prefix(5).enumerated() {
            if let k = kws.first(where: { $0["slug"].s == s }) { matched.append(["slug": JSON(s), "name": k["name"], "color": JSON(colors[i % 5])]) }
        }
        if matched.isEmpty { throw APIError(status: 404, message: "未找到匹配的关键词") }
        let dates = (0..<range).reversed().map { Tm.dayOffset(-$0) }
        var daily: [String: JSON] = [:], summary: [String: JSON] = [:]
        var allPlats = Set<String>()
        var perKwPlats: [String: [String: Int]] = [:]
        var vols: [String: [Double]] = [:]
        for kw in matched {
            let slug = kw["slug"].s
            var tv = 0, te = 0.0, tp = 0, tn = 0, tu = 0
            var pt: [String: Int] = [:]
            var dv: [Double] = []
            for d in dates {
                let rs = store.dayResults(slug, d)
                var p = 0, n = 0, u = 0, e = 0.0
                var pl: [String: Int] = [:]
                for r in rs {
                    let s = r["sentiment"].str("中性").trimmed
                    if s == "正面" { p += 1 } else if s == "负面" { n += 1 } else { u += 1 }
                    e += r.engagement
                    pl[r.platformName, default: 0] += 1
                    allPlats.insert(r.platformName)
                }
                var day = daily[d] ?? [:]
                day[slug] = ["total": JSON(rs.count), "positive": JSON(p), "negative": JSON(n), "neutral": JSON(u), "engagement": JSON(e), "platforms": JSON(pl)]
                daily[d] = day
                dv.append(Double(rs.count)); tv += rs.count; te += e; tp += p; tn += n; tu += u
                for (k, c) in pl { pt[k, default: 0] += c }
            }
            perKwPlats[slug] = pt; vols[slug] = dv
            let ta = tp + tn + tu
            let mean = dates.isEmpty ? 0 : Double(tv) / Double(dates.count)
            let sd = Num.stddev(dv)
            let half = dates.count / 2
            let a1 = Num.avg(Array(dv.prefix(half))), a2 = Num.avg(Array(dv.suffix(from: half)))
            let cv = mean > 0 ? sd / mean * 100 : 100
            summary[slug] = ["totalVolume": JSON(tv), "avgDaily": JSON(Num.round1(mean)), "totalEngagement": JSON(te),
                             "avgPositiveRate": JSON(ta > 0 ? Num.jsRound(Double(tp) / Double(ta) * 100) : 0),
                             "avgNegativeRate": JSON(ta > 0 ? Num.jsRound(Double(tn) / Double(ta) * 100) : 0),
                             "volumeTrend": JSON(a1 > 0 ? Num.jsRound((a2 - a1) / a1 * 100) : 0), "platforms": JSON(pt),
                             "stability": JSON(Num.round1(max(0, 100 - cv)))]
        }
        let maxV = max(1, matched.map { summary[$0["slug"].s]!["totalVolume"].num }.max() ?? 1)
        let maxE = max(1, matched.map { summary[$0["slug"].s]!["totalEngagement"].num }.max() ?? 1)
        for kw in matched {
            let slug = kw["slug"].s
            var s = summary[slug]!
            let cov = allPlats.isEmpty ? 0 : Double(perKwPlats[slug]!.count) / Double(allPlats.count) * 100
            s["platformCoverage"] = JSON(Num.jsRound(cov))
            let ci = s["totalVolume"].num / maxV * 100 * 0.30 + s["avgPositiveRate"].num * 0.25 + s["totalEngagement"].num / maxE * 100 * 0.20 + Double(Num.jsRound(cov)) * 0.15 + s["stability"].num * 0.10
            s["competitiveIndex"] = JSON(Num.round1(ci))
            summary[slug] = s
        }
        let totalAll = matched.reduce(0) { $0 + summary[$1["slug"].s]!["totalVolume"].num }
        var sov: [String: JSON] = [:]
        for kw in matched { let s = kw["slug"].s; sov[s] = JSON(totalAll > 0 ? Num.round1(summary[s]!["totalVolume"].num / totalAll * 100) : 0) }
        return ["keywords": JSON(matched), "daily": JSON(daily), "summary": JSON(summary), "shareOfVoice": JSON(sov), "dates": JSON(dates), "allPlatforms": JSON(allPlats.sorted())]
    }

    // MARK: 评论汇总
    static func commentsSummary(_ slug: String) -> JSON {
        let files = store.list("results/\(slug)/comments").filter { $0.hasSuffix(".json") }
        var total = 0
        var sen: [String: Int] = ["positive": 0, "neutral": 0, "negative": 0]
        var kw: [String: Int] = [:]
        for f in files {
            let d = store.read("results/\(slug)/comments/\(f)")
            let cs = d["comments"].array
            total += cs.count
            for c in cs { let s = c["sentiment"].str("neutral"); if sen[s] != nil { sen[s]! += 1 } }
            for k in d["summary"]["keywords"].array { kw[k["word"].s, default: 0] += k["count"].int }
        }
        func pct(_ n: Int) -> Int { total > 0 ? Num.jsRound(Double(n) / Double(total) * 100) : 0 }
        return ["totalFiles": JSON(files.count), "totalComments": JSON(total), "sentiment": JSON(sen),
                "sentimentPercent": ["positive": JSON(pct(sen["positive"]!)), "neutral": JSON(pct(sen["neutral"]!)), "negative": JSON(pct(sen["negative"]!))],
                "keywords": JSON(kw.sorted { $0.value > $1.value }.prefix(20).map { ["word": JSON($0.key), "count": JSON($0.value)] as JSON })]
    }

    // MARK: 波动 / 智能调频
    static func volatility(_ slug: String) -> JSON? {
        let files = Array(store.resultDates(slug).prefix(7))
        if files.count < 2 { return nil }
        let counts = files.map { Double(store.dayResults(slug, $0).count) }
        let a = Num.avg(counts), sd = Num.stddev(counts)
        let cv = a > 0 ? sd / a : 0
        let surge = a > 0 ? (counts[0] - a) / a : 0
        return ["avg": JSON(Num.jsRound(a)), "stddev": JSON(Num.jsRound(sd)), "cv": JSON(Num.round2(cv)), "surge": JSON(Num.jsRound(surge * 100)), "todayCount": JSON(counts[0])]
    }

    static func smartInterval(_ slug: String, base: Int) -> JSON {
        guard let v = volatility(slug) else { return ["interval": JSON(base), "reason": "数据不足", "volatility": nil] }
        var iv = base, reason = "常规"
        let surge = v["surge"].int, cv = v["cv"].num
        let cvs = cv == cv.rounded() ? String(Int(cv)) : String(cv)
        if surge >= 80 { iv = max(2, Int(floor(Double(base) * 0.3))); reason = "声量激增\(surge)%，高频采集" }
        else if surge >= 40 { iv = max(3, Int(floor(Double(base) * 0.5))); reason = "声量上升\(surge)%，加速采集" }
        else if cv >= 0.8 { iv = max(3, Int(floor(Double(base) * 0.6))); reason = "高波动(CV=\(cvs))，保持敏感" }
        else if cv <= 0.15 && surge <= 10 { iv = min(30, Int(floor(Double(base) * 1.5))); reason = "低波动(CV=\(cvs))，节省资源" }
        return ["interval": JSON(iv), "reason": JSON(reason), "volatility": v]
    }
}
