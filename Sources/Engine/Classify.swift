import Foundation

/// 情感分析 / 优先级分级 / 类型分类 —— 移植自 collect.py、sentiment_analyzer.py、lib/sentiment.js
enum Sentiment {
    static let positive: [(String, Double)] = [
        ("牛逼", 2), ("厉害", 2), ("好看", 1.5), ("漂亮", 1.5), ("优秀", 2), ("获奖", 2.5),
        ("成功", 2), ("点赞", 1), ("支持", 1.5), ("喜欢", 1.5), ("爱了", 2), ("绝了", 1.5),
        ("太棒", 2), ("好帅", 1.5), ("好美", 1.5), ("实力", 1.5), ("敬业", 2), ("努力", 1.5),
        ("感动", 1.5), ("温暖", 1), ("正能量", 2), ("期待", 1), ("恭喜", 2), ("祝贺", 2),
        ("出圈", 1.5), ("封神", 2.5), ("炸裂", 2), ("惊艳", 2), ("宝藏", 1.5), ("良心", 1.5),
        ("高级", 1.5), ("大气", 1.5), ("有实力", 2), ("演技好", 2.5), ("唱功好", 2.5),
        ("好评", 2), ("口碑", 1.5), ("票房大卖", 2.5), ("收视第一", 2.5), ("破纪录", 2.5),
        ("人气", 1.5), ("顶流", 1.5), ("国民", 1.5), ("实至名归", 2.5),
    ]
    static let negative: [(String, Double)] = [
        ("丑闻", 3), ("争议", 1.5), ("失败", 2), ("差评", 2), ("翻车", 2.5), ("塌房", 3),
        ("辟谣", 1.5), ("造谣", 2), ("抄袭", 2.5), ("出轨", 3), ("劈腿", 3), ("家暴", 3),
        ("吸毒", 3), ("逃税", 3), ("偷税", 3), ("违法", 3), ("被捕", 3), ("拘留", 3),
        ("封杀", 2.5), ("下架", 2), ("解约", 2), ("道歉", 1.5), ("黑料", 2), ("实锤", 2.5),
        ("恶心", 2), ("垃圾", 2), ("难看", 1.5), ("尴尬", 1), ("油腻", 1.5), ("装逼", 1.5),
        ("炒作", 2), ("营销", 1), ("买热搜", 2), ("水军", 2), ("刷量", 2),
        ("崩了", 2), ("糊了", 2), ("凉了", 2), ("过气", 1.5), ("扑街", 2),
        ("骂", 1.5), ("怒", 1.5), ("滚", 2), ("恨", 2), ("讨厌", 1.5),
        ("耍大牌", 2), ("迟到", 1), ("不敬业", 2), ("假唱", 2.5), ("对口型", 2),
        ("人设崩塌", 3), ("口碑崩盘", 3), ("票房惨淡", 2.5), ("收视扑街", 2.5),
    ]
    static let negation = ["不", "没", "没有", "不是", "别", "未", "非", "无", "莫", "勿", "不太", "不怎么", "并不", "并非", "从不", "绝不"]
    static let irony = ["呵呵", "笑死", "可真行", "真棒啊", "好厉害啊", "牛啊牛啊", "6666", "真是绝了", "也是没谁了", "我就笑笑"]
    static let intensifiers: [(String, Double)] = [("太", 1.5), ("非常", 1.5), ("超级", 1.5), ("极其", 1.8), ("特别", 1.3), ("真的", 1.2), ("简直", 1.5), ("巨", 1.5)]
    static let posEmoji: Set<Character> = ["❤", "😍", "🥰", "👍", "🎉", "💪", "✨", "🔥", "💕", "😊", "🥳", "👏", "💯"]
    static let negEmoji: Set<Character> = ["😡", "🤮", "💔", "😤", "🤡", "🙄", "😒", "👎", "💩", "😠", "🤬"]

    /// 带分数的分析（供评论分析与学习统计用）
    static func score(_ text: String) -> (pos: Double, neg: Double) {
        if text.isEmpty { return (0, 0) }
        var pos = 0.0, neg = 0.0
        for ch in text {
            if posEmoji.contains(ch) { pos += 0.8 } else if negEmoji.contains(ch) { neg += 0.8 }
        }
        let ironyHit = irony.contains { text.contains($0) }
        for raw in Rx.split("[。！？!?\\n;；]", text) {
            let s = raw.trimmed
            if s.isEmpty { continue }
            let hasNeg = negation.contains { s.contains($0) }
            var intensity = 1.0
            for (w, m) in intensifiers where s.contains(w) { intensity = max(intensity, m) }
            for (w, wt) in positive where s.contains(w) {
                let sc = wt * intensity
                if hasNeg { neg += sc * 0.7 } else { pos += sc }
            }
            for (w, wt) in negative where s.contains(w) {
                let sc = wt * intensity
                if hasNeg { pos += sc * 0.5 } else { neg += sc }
            }
        }
        if ironyHit && pos > neg && pos > 2 {
            neg += pos * 0.6
            pos *= 0.3
        }
        return (pos, neg)
    }

    /// 返回 正面/负面/中性
    static func classify(_ text: String) -> String {
        let (p, n) = score(text)
        let diff = p - n
        if diff > 1.5 { return "正面" }
        if diff < -1.5 { return "负面" }
        return "中性"
    }

    /// 用户校准学习：同标题已被用户纠正过的直接沿用
    static func classifyWithLearning(_ text: String, title: String) -> String {
        if let c = Learning.correctedSentiment(title: title) { return c }
        return classify(text)
    }
}

enum Priority {
    static let critical: [(String, Double, String)] = [
        ("官宣", 50, "官方宣布"), ("获奖", 45, "获奖消息"), ("热搜第", 50, "热搜榜单"), ("丑闻", 55, "负面丑闻"),
        ("塌房", 55, "塌房事件"), ("翻车", 45, "翻车事件"), ("道歉", 50, "公开道歉"), ("声明", 40, "官方声明"),
        ("法院", 55, "法律纠纷"), ("被捕", 60, "刑事相关"), ("离婚", 45, "婚姻变动"), ("恋情", 40, "恋情曝光"),
        ("争议", 40, "争议事件"), ("辟谣", 35, "辟谣声明"), ("抄袭", 40, "抄袭指控"), ("出轨", 55, "出轨传闻"),
        ("封杀", 50, "封杀限制"), ("解约", 45, "解约事件"),
    ]
    static let important: [(String, Double, String)] = [
        ("收视率", 20, "收视数据"), ("票房", 20, "票房数据"), ("代言", 18, "品牌代言"), ("品牌", 12, "品牌相关"),
        ("预告", 12, "作品预告"), ("首映", 18, "首映活动"), ("杀青", 15, "杀青消息"), ("开机", 15, "开机消息"),
        ("热搜", 25, "登上热搜"), ("央视", 20, "央视报道"), ("新华社", 22, "新华社报道"), ("人民日报", 22, "人民日报报道"),
        ("独家", 15, "独家报道"), ("专访", 15, "专访报道"), ("颁奖", 18, "颁奖典礼"), ("红毯", 12, "红毯亮相"),
        ("综艺", 10, "综艺相关"), ("上映", 12, "作品上映"), ("播出", 10, "作品播出"),
    ]
    static let low: [(String, Double, String)] = [
        ("路人", -8, "路人视角"), ("偶然", -5, "偶然提及"), ("突然想到", -8, "随意联想"), ("以前", -5, "回忆旧事"),
        ("好久没", -5, "久远话题"), ("表情包", -6, "表情包引用"), ("壁纸", -6, "壁纸分享"),
    ]
    static let authority: [(String, Double)] = [
        ("央视", 15), ("新华社", 15), ("人民日报", 15), ("环球时报", 12), ("澎湃", 10), ("新京报", 10),
        ("南方都市报", 10), ("界面", 8), ("凤凰", 8), ("观察者", 8),
    ]
    static let boostWords = ["丑闻", "争议", "失败", "差评", "翻车", "塌房", "辟谣", "造谣", "抄袭", "出轨", "被骂", "道歉", "举报", "违法", "封杀", "暴雷"]
    static let riskSevere = ["违法", "刑拘", "警方通报", "封杀", "塌房", "出轨", "家暴", "吸毒", "偷税", "抄袭"]
    static let riskRumor = ["爆料", "网传", "传闻", "疑似", "辟谣", "回应", "澄清", "道歉"]
    static let riskBusiness = ["解约", "撤代言", "索赔", "诉讼", "起诉", "违约"]
    static let riskNoise = ["抽奖", "福利", "开箱", "穿搭", "同款", "测评", "种草", "直播间"]
    static let applySevere = ["塌房", "违法", "封杀", "出轨", "抄袭", "举报", "辟谣", "造谣", "道歉"]

    static func fmtNum(_ n: Double) -> String { n >= 10000 ? String(format: "%.1f万", n / 10000) : String(Int(n)) }

    static func engagementScore(_ likes: Double, _ comments: Double, _ shares: Double) -> (Double, [String]) {
        var score = 0.0
        var reasons: [String] = []
        for (th, pts, label) in [(100000.0, 40.0, "爆款"), (50000, 30, "高热"), (10000, 20, ""), (5000, 12, ""), (1000, 6, ""), (100, 2, "")] where likes >= th {
            score += pts
            if !label.isEmpty { reasons.append("点赞\(fmtNum(likes))(\(label))") } else if pts >= 12 { reasons.append("点赞\(fmtNum(likes))") }
            break
        }
        for (th, pts, label) in [(10000.0, 15.0, "热议"), (1000, 8, ""), (100, 3, "")] where comments >= th {
            score += pts
            if !label.isEmpty { reasons.append("评论\(fmtNum(comments))(\(label))") } else if pts >= 8 { reasons.append("评论\(fmtNum(comments))") }
            break
        }
        for (th, pts, label) in [(10000.0, 15.0, "大量传播"), (1000, 8, ""), (100, 3, "")] where shares >= th {
            score += pts
            if !label.isEmpty { reasons.append("转发\(fmtNum(shares))(\(label))") } else if pts >= 8 { reasons.append("转发\(fmtNum(shares))") }
            break
        }
        let total = likes + comments + shares
        if total <= 5 { score -= 10; reasons.append("互动极低") } else if total <= 20 { score -= 5 }
        return (min(60, max(-15, score)), reasons)
    }

    static func keywordScore(_ text: String) -> (Double, [String]) {
        var score = 0.0
        var reasons: [String] = []
        var matched = Set<String>()
        for list in [critical, important, low] {
            for (kw, pts, label) in list where text.contains(kw) && !matched.contains(label) {
                score += pts; reasons.append(label); matched.insert(label)
            }
        }
        return (min(60, max(-20, score)), reasons)
    }

    static func sourceScore(_ text: String, _ author: String) -> (Double, [String]) {
        let combined = text + " " + author
        for (src, pts) in authority where combined.contains(src) { return (pts, ["权威来源(\(src))"]) }
        return (0, [])
    }

    static func sentimentBoost(_ text: String) -> (Double, [String]) {
        let n = boostWords.filter { text.contains($0) }.count
        if n >= 3 { return (15, ["多重负面信号"]) }
        if n >= 2 { return (10, ["负面信号"]) }
        if n >= 1 { return (5, []) }
        return (0, [])
    }

    static func riskPattern(_ text: String) -> (Double, [String]) {
        var score = 0.0
        var reasons: [String] = []
        let severe = riskSevere.filter { text.contains($0) }.count
        let rumor = riskRumor.filter { text.contains($0) }.count
        let business = riskBusiness.filter { text.contains($0) }.count
        let noise = riskNoise.filter { text.contains($0) }.count
        if severe >= 2 { score += 14; reasons.append("重大风险词聚集") } else if severe == 1 { score += 8 }
        if rumor >= 2 { score += 4; reasons.append("舆情链路形成") }
        if business >= 1 { score += 6; reasons.append("商务风险") }
        if noise >= 2 && severe == 0 && business == 0 { score -= 8; reasons.append("营销噪声") } else if noise >= 1 && severe == 0 { score -= 3 }
        return (max(-8, min(20, score)), reasons)
    }

    static func virality(_ likes: Double, _ comments: Double, _ shares: Double) -> (Double, [String]) {
        var score = 0.0
        var reasons: [String] = []
        let base = max(1, likes)
        let cr = comments / base, sr = shares / base
        if cr >= 0.2 { score += 6; reasons.append("评论率高") } else if cr >= 0.08 { score += 3 }
        if sr >= 0.1 { score += 6; reasons.append("转发率高") } else if sr >= 0.04 { score += 3 }
        if cr >= 0.1 && sr >= 0.05 { score += 3; reasons.append("扩散活跃") }
        return (min(15, score), reasons)
    }

    static func platformScore(_ p: String) -> (Double, [String]) {
        if ["微博", "Twitter/X", "Twitter"].contains(p) { return (6, ["高扩散平台(\(p))"]) }
        if ["抖音", "小红书", "B站"].contains(p) { return (4, ["高活跃平台(\(p))"]) }
        if ["知乎", "百度贴吧", "微信公众号"].contains(p) { return (2, []) }
        if p == "新闻媒体" { return (5, ["媒体信源"]) }
        return (0, [])
    }

    static func recency(_ created: String) -> (Double, [String]) {
        let ms = Tm.parseMs(created)
        if ms <= 0 { return (0, []) }
        let hours = (Tm.nowMs - ms) / 3_600_000
        if hours <= 2 { return (8, ["时效性高(2h内)"]) }
        if hours <= 8 { return (5, ["时效性较高"]) }
        if hours <= 24 { return (2, []) }
        if hours > 72 { return (-3, ["旧内容"]) }
        return (0, [])
    }

    /// classify_priority → (priority, score, reasons)
    static func classify(_ e: JSON) -> (String, Double, [String]) {
        let text = (e["title"].s + " " + e["content"].s).lowercased()
        let likes = e["likes"].num, comments = e["comments"].num, shares = e["shares"].num
        let parts = [
            engagementScore(likes, comments, shares), keywordScore(text), sourceScore(text, e["author"].s),
            sentimentBoost(text), virality(likes, comments, shares), platformScore(e["platform"].s),
            recency(e["created_time"].s),
        ]
        let s8 = riskPattern(text)
        let total = parts.reduce(0) { $0 + $1.0 } + s8.0
        var reasons = parts.flatMap { $0.1 } + s8.1
        var forced: String?
        let severe = applySevere.filter { text.contains($0) }.count
        let t = likes + comments + shares
        if severe >= 2 && (t >= 5000 || comments >= 1000) { forced = "P0"; reasons.append("强负面且高传播") }
        else if total >= 85 { forced = "P0"; reasons.append("综合分极高") }
        else if severe >= 2 && total >= 35 { forced = "P1"; reasons.append("强负面信号") }
        let cr = comments / max(1, likes)
        if forced == nil && s8.0 >= 8 && cr >= 0.12 && total >= 30 { forced = "P1"; reasons.append("高争议传播形态") }
        let p = forced ?? (total >= 60 ? "P0" : total >= 30 ? "P1" : total >= 5 ? "P2" : "P3")
        return (p, total, Array(reasons.prefix(6)))
    }
}

enum MsgType {
    static let map: [(String, [String])] = [
        ("影视动态", ["收视", "票房", "电影", "电视剧", "杀青", "开机", "预告", "首映", "播出", "上映"]),
        ("综艺活动", ["综艺", "活动", "电影节", "颁奖", "红毯", "晚会"]),
        ("品牌代言", ["代言", "品牌", "广告", "商务", "合作"]),
        ("热搜话题", ["热搜", "#", "话题", "热议"]),
        ("粉丝互动", ["超话", "粉丝", "应援", "打榜"]),
        ("采访报道", ["采访", "报道", "专访", "独家"]),
        ("日常生活", ["生日", "儿子", "家庭", "隐私", "日常"]),
    ]
    static func classify(_ text: String) -> String {
        for (name, kws) in map where kws.contains(where: { text.contains($0) }) { return name }
        return "其他"
    }
}

/// collect.py main() 的去重 + 分级分类流水线
enum Pipeline {
    static func norm(_ s: String) -> String { Rx.replace("\\s+", s.trimmed, " ") }

    static func process(_ entries: [JSON]) -> [JSON] {
        var results: [JSON] = []
        var seenIds: [String: Int] = [:]
        var seenFp = Set<String>()
        for var e in entries {
            let platform = norm(e["platform"].s)
            let eid = norm(e["id"].s)
            let title = norm(e["title"].s), content = norm(e["content"].s), url = norm(e["url"].s)
            var idKey = ""
            if !eid.isEmpty {
                idKey = "\(platform):\(eid)"
                if let idx = seenIds[idKey] {
                    if e.engagement > results[idx].engagement { results[idx] = classifyEntry(e) }
                    continue
                }
            }
            var base = title.isEmpty ? content : title
            if base.isEmpty { base = url }
            var fpKey = ""
            if !base.isEmpty {
                fpKey = "\(platform):\(base.prefixStr(120).lowercased())"
                if seenFp.contains(fpKey) { continue }
            }
            if !idKey.isEmpty { seenIds[idKey] = results.count }
            if !fpKey.isEmpty { seenFp.insert(fpKey) }
            e = classifyEntry(e)
            results.append(e)
        }
        let order = ["P0": 0, "P1": 1, "P2": 2, "P3": 3]
        return results.enumerated().sorted { a, b in
            let pa = order[a.element["priority"].s] ?? 3, pb = order[b.element["priority"].s] ?? 3
            return pa == pb ? a.offset < b.offset : pa < pb
        }.map { $0.element }
    }

    static func classifyEntry(_ entry: JSON) -> JSON {
        var e = entry
        let full = e["title"].s + " " + e["content"].s
        let (p, sc, rs) = Priority.classify(e)
        e["priority"] = JSON(p)
        e["priority_score"] = JSON(sc)
        e["priority_reasons"] = JSON(rs)
        e["sentiment"] = JSON(Sentiment.classifyWithLearning(full, title: e["title"].s))
        e["msg_type"] = JSON(MsgType.classify(full))
        return e
    }

    /// _extract_entry_date + 日期过滤（无法解析的保留）
    static func filterByDateRange(_ entries: [JSON], start: String?, end: String?) -> [JSON] {
        if start == nil && end == nil { return entries }
        return entries.filter { e in
            let raw = e["created_time"].s.trimmed
            if raw.isEmpty { return true }
            let ms = Tm.parseMs(raw)
            let d: String
            if let m = Rx.first("^(\\d{4}-\\d{2}-\\d{2})", raw) { d = m[1] } else if ms > 0 { d = Tm.day(Date(timeIntervalSince1970: ms / 1000)) } else { return true }
            if let s = start, d < s { return false }
            if let en = end, d > en { return false }
            return true
        }
    }
}
