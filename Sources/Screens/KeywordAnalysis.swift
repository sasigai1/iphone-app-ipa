import SwiftUI
import Charts

struct AnalysisSection: View {
    let slug: String
    let reloadKey: Int

    var body: some View {
        RemoteSection(key: "ana-\(slug)-\(reloadKey)", fetch: {
            try await API.shared.many([
                "summary": "/api/keywords/\(slug)/summary",
                "narrative": "/api/keywords/\(slug)/narrative",
                "insights": "/api/keywords/\(slug)/insights",
                "predictions": "/api/keywords/\(slug)/predictions",
                "strategy": "/api/keywords/\(slug)/strategy",
                "spread": "/api/keywords/\(slug)/spread-analysis",
                "baseline": "/api/keywords/\(slug)/baseline"
            ])
        }) { d, _ in
            NarrativeCard(n: d["narrative"])
            InsightsCard(i: d["insights"])
            PredictionsCard(p: d["predictions"])
            SummaryDetailCard(s: d["summary"])
            SpreadCard(s: d["spread"], summary: d["summary"])
            BaselineCard(b: d["baseline"])
            StrategyCard(s: d["strategy"])
        }
    }
}

struct NarrativeCard: View {
    let n: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "态势研判", icon: "text.quote")
            let segs = n["segments"].array
            if segs.isEmpty {
                Text(n["narrative"].str("暂无研判")).font(.subheadline)
            } else {
                ForEach(Array(segs.enumerated()), id: \.offset) { _, s in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: icon(s["type"].str()))
                            .foregroundStyle(color(s["type"].str()))
                            .frame(width: 20)
                        Text(s["text"].str()).font(.subheadline)
                    }
                }
            }
        }
        .glass(tint: Theme.violet)
    }

    private func icon(_ t: String) -> String {
        switch t {
        case "warning": return "exclamationmark.triangle.fill"
        case "hot": return "flame.fill"
        case "action": return "hand.point.right.fill"
        case "alert", "danger": return "exclamationmark.octagon.fill"
        case "positive": return "hand.thumbsup.fill"
        case "spread": return "point.3.connected.trianglepath.dotted"
        default: return "circle.fill"
        }
    }

    private func color(_ t: String) -> Color {
        switch t {
        case "warning": return Theme.amber
        case "hot", "alert", "danger": return Theme.red
        case "action": return Theme.cyan
        case "positive": return Theme.green
        default: return Theme.violet
        }
    }
}

struct InsightsCard: View {
    let i: JSON
    var body: some View {
        let risk = i["riskAssessment"]
        let level = risk["level"].str("low")
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "智能洞察", icon: "lightbulb.fill")
                Pill(text: level == "high" ? "高风险" : level == "medium" ? "中风险" : "低风险", color: Theme.statusColor(level), filled: level == "high")
            }
            Text(i["summary"].str("—")).font(.subheadline)
            ForEach(Array(i["keyFindings"].array.enumerated()), id: \.offset) { _, f in
                Label(f["text"].str(), systemImage: f["severity"].str() == "warning" ? "exclamationmark.circle.fill" : "info.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(f["severity"].str() == "warning" ? Theme.amber : Color.primary)
            }
            if !risk["factors"].strings.isEmpty {
                Flow { ForEach(risk["factors"].strings, id: \.self) { Pill(text: $0, color: Theme.statusColor(level)) } }
            }
            if risk["recommendation"].exists {
                Label(risk["recommendation"].str(), systemImage: "hand.point.right.fill").font(.footnote).foregroundStyle(Theme.cyan)
            }
            if i["stats"].exists {
                HStack {
                    KVMini("总量", "\(i["stats"]["total"].int)")
                    KVMini("正面", "\(i["stats"]["posPercent"].int)%")
                    KVMini("负面", "\(i["stats"]["negPercent"].int)%")
                    KVMini("互动", Fmt.number(i["stats"]["totalEngagement"]))
                    KVMini("平台", "\(i["stats"]["platformCount"].int)")
                }
            }
            let top = i["topContent"].array
            if !top.isEmpty {
                Divider().opacity(0.3)
                Text("最值得关注").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                ForEach(Array(top.enumerated()), id: \.offset) { _, t in
                    Button { Presenter.open(t["url"].str()) } label: {
                        HStack(alignment: .top) {
                            Pill(text: t["reason"].str(), color: Theme.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t["title"].str()).font(.footnote.weight(.semibold)).lineLimit(2).foregroundStyle(Color.primary)
                                Text("\(t["platform"].str()) · \(t["author"].str()) · 互动 \(Fmt.number(t["engagement"]))").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .glass()
    }
}

struct KVMini: View {
    let k: String
    let v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        VStack(spacing: 2) {
            Text(v).font(.system(size: 14, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
            Text(k).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct PredictionsCard: View {
    let p: JSON
    var body: some View {
        let list = p["predictions"].array
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "趋势预测", icon: "crystal.ball")
            if list.isEmpty { Text("暂无可靠预测").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(list.enumerated()), id: \.offset) { _, x in
                HStack(alignment: .top, spacing: 10) {
                    Text(x["icon"].str("🔮"))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(x["text"].str()).font(.subheadline)
                        if x["confidence"].exists {
                            HStack {
                                ProgressView(value: min(1, x["confidence"].num)).tint(Theme.violet)
                                Text("\(Int(x["confidence"].num * 100))%").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .glass()
    }
}

struct SummaryDetailCard: View {
    let s: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "舆情概况", icon: "doc.text.magnifyingglass")
            HStack(spacing: 8) {
                ConfidenceGauge(title: "综合", grade: s["confidence"].str("—"), score: s["confidenceScore"].num)
                ConfidenceGauge(title: "风险", grade: s["riskConfidence"].str("—"), score: s["riskConfidenceScore"].num)
                ConfidenceGauge(title: "数据", grade: s["dataConfidence"].str("—"), score: s["dataConfidenceScore"].num)
                ConfidenceGauge(title: "确定性", grade: s["certaintyLevel"].str("—"), score: s["certaintyScore"].num)
            }
            if !s["confidenceReasons"].strings.isEmpty {
                Flow { ForEach(s["confidenceReasons"].strings, id: \.self) { Pill(text: $0, color: Theme.violet) } }
            }
            if !s["actionHints"].strings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("行动建议").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    ForEach(s["actionHints"].strings, id: \.self) { Label($0, systemImage: "checkmark.circle").font(.footnote) }
                }
            }
            if !s["hotTopics"].array.isEmpty {
                Text("热门话题").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Flow {
                    ForEach(Array(s["hotTopics"].array.enumerated()), id: \.offset) { _, t in
                        Pill(text: t.string ?? t["topic"].str(t["tag"].str(t["name"].str())), color: Theme.pink, icon: "number")
                    }
                }
            }
            if !s["keyPersons"].array.isEmpty {
                Text("关键人物").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Flow {
                    ForEach(Array(s["keyPersons"].array.enumerated()), id: \.offset) { _, p in
                        Pill(text: "\(p["name"].str()) ×\(p["mentions"].int)", color: Theme.cyan, icon: "person.fill")
                    }
                }
            }
            let platforms = s["platforms"].sortedNumericPairs
            if !platforms.isEmpty {
                Text("平台分布").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Chart(platforms.prefix(8).map { CatPoint(label: $0.0, value: $0.1, series: "n") }) { p in
                    BarMark(x: .value("数量", p.value), y: .value("平台", p.label))
                        .foregroundStyle(Theme.accentGradient)
                        .annotation(position: .trailing) { Text(Fmt.number(p.value)).font(.caption2).foregroundStyle(.secondary) }
                }
                .frame(height: CGFloat(max(80, min(platforms.count, 8) * 26)))
            }
            let q = s["quake"]
            if q["level"].exists && q["level"].str() != "none" {
                HStack {
                    Image(systemName: "waveform.path").foregroundStyle(Theme.amber)
                    Text("舆情震荡 \(q["level"].str()) · \(q["score"].int)").font(.footnote.weight(.semibold))
                }
                ForEach(q["reasons"].strings, id: \.self) { Text("· " + $0).font(.caption).foregroundStyle(.secondary) }
            }
            if s["engine"].exists {
                Text("引擎：\(s["engine"]["enabled"].bool ? "运行" : "暂停") · 间隔 \(s["engine"]["effectiveInterval"].int) 分钟 · \(s["engine"]["intervalReason"].str())")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .glass()
    }
}

struct ConfidenceGauge: View {
    let title: String
    let grade: String
    let score: Double
    var body: some View {
        let c = grade == "A" ? Theme.green : grade == "B" ? Theme.cyan : grade == "C" ? Theme.amber : Theme.red
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(c.opacity(0.2), lineWidth: 5)
                Circle().trim(from: 0, to: CGFloat(min(100, max(0, score)) / 100))
                    .stroke(c, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(grade).font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundStyle(c)
            }
            .frame(width: 46, height: 46)
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text("\(Int(score))").font(.caption2.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
    }
}

struct SpreadCard: View {
    let s: JSON
    let summary: JSON
    var body: some View {
        let path = s["spreadPath"].array
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "传播路径", icon: "point.3.connected.trianglepath.dotted")
            if s["firstSeen"].exists {
                VStack(alignment: .leading, spacing: 4) {
                    Text("首发：\(s["firstSeen"]["platform"].str()) · \(Fmt.time(s["firstSeen"]["time"]))").font(.footnote.weight(.semibold))
                    Button { Presenter.open(s["firstSeen"]["post"]["url"].str()) } label: {
                        Text(s["firstSeen"]["post"]["title"].str()).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                    }
                }
            }
            if path.isEmpty { Text("暂无传播数据").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(path.enumerated()), id: \.offset) { idx, p in
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 0) {
                        Text("\(idx + 1)").font(.caption2.bold()).foregroundStyle(.white)
                            .frame(width: 20, height: 20).background(Circle().fill(Theme.color(for: idx)))
                        if idx < path.count - 1 { Rectangle().fill(Theme.color(for: idx).opacity(0.4)).frame(width: 2, height: 22) }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p["platform"].str()).font(.subheadline.weight(.semibold))
                        Text("首现 \(p["firstTimeShort"].str(Fmt.time(p["firstTime"]))) · \(p["count"].int) 条 · 峰值 \(p["peakTime"].str("—")) (\(p["peakCount"].int))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if s["crossPlatformDelay"].exists { Label(s["crossPlatformDelay"].str(), systemImage: "timer").font(.caption).foregroundStyle(.secondary) }
            if s["dominantPlatform"].exists { Label("主阵地：\(s["dominantPlatform"].str())", systemImage: "crown.fill").font(.caption).foregroundStyle(Theme.amber) }
            let clusters = summary["spreadPath"].array
            if !clusters.isEmpty {
                Divider().opacity(0.3)
                Text("跨平台事件链").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                ForEach(Array(clusters.enumerated()), id: \.offset) { _, c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(c["event"].str()) · \(c["platformCount"].int) 平台 · \(c["totalMentions"].int) 条").font(.caption.weight(.semibold))
                        Text(c["chain"].array.map { "\($0["platform"].str())(\($0["count"].int))" }.joined(separator: " → "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .glass()
    }
}

struct BaselineCard: View {
    let b: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "基线对比", icon: "ruler")
            if b["baseline"].isNull {
                Text(b["message"].str("数据不足，无法计算基线")).font(.footnote).foregroundStyle(.secondary)
            } else {
                let base = b["baseline"]
                let today = b["today"]
                let cmp = b["comparison"]
                HStack {
                    KVMini("基线日均", Fmt.number(base["avgCount"].exists ? base["avgCount"] : base["avgVolume"]))
                    KVMini("今日", Fmt.number(today["count"].exists ? today["count"] : today["total"]))
                    KVMini("声量变化", "\(cmp["volumeChange"].int)%")
                    KVMini("负面率变化", "\(cmp["negativeRateChange"].int)pp")
                }
                let pts = b["dailyStats"].array.compactMap { d -> TimePoint? in
                    guard let dt = d["date"].date else { return nil }
                    return TimePoint(date: dt, value: d["count"].exists ? d["count"].num : d["total"].num, series: "日量")
                }
                if !pts.isEmpty {
                    Chart(pts) { p in
                        BarMark(x: .value("日期", p.date, unit: .day), y: .value("数量", p.value))
                            .foregroundStyle(Theme.violet.gradient)
                    }
                    .frame(height: 140)
                }
                DisclosureGroup("全部基线字段") { JSONTree(json: .object(["baseline": base, "today": today, "comparison": cmp])) }
                    .font(.caption)
            }
        }
        .glass()
    }
}

struct StrategyCard: View {
    let s: JSON
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "内容策略", icon: "target", trailing: s["totalAnalyzed"].exists ? "分析 \(s["totalAnalyzed"].int) 条" : nil)
            if s["message"].exists && s["recommendations"].array.isEmpty {
                Text(s["message"].str()).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(s["recommendations"].array.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(r["title"].str()).font(.subheadline.weight(.semibold))
                        Spacer()
                        Pill(text: r["priority"].str("medium"), color: Theme.statusColor(r["priority"].str()))
                    }
                    Text(r["suggestion"].str()).font(.caption).foregroundStyle(.secondary)
                }
            }
            let types = s["contentTypes"].object.sorted { $0.value["avgEngagement"].num > $1.value["avgEngagement"].num }
            if !types.isEmpty {
                Divider().opacity(0.3)
                ForEach(types, id: \.key) { t in
                    HStack {
                        Text(t.key).font(.caption.weight(.semibold)).frame(width: 70, alignment: .leading)
                        Text("\(t.value["count"].int)条").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Text("均互动 \(Fmt.number(t.value["avgEngagement"]))").font(.caption2)
                        Text("正\(t.value["positiveRate"].int)% 负\(t.value["negativeRate"].int)%").font(.caption2).foregroundStyle(.secondary)
                        Text(t.value["bestPlatform"].str()).font(.caption2).foregroundStyle(Theme.cyan)
                    }
                }
            }
            if !s["timing"].object.isEmpty {
                DisclosureGroup("发布时机") { JSONTree(json: s["timing"]) }.font(.caption)
            }
        }
        .glass()
    }
}
