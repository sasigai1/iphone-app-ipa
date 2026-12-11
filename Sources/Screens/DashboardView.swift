import SwiftUI
import Charts

struct CatPoint: Identifiable {
    let id = UUID()
    let label: String
    let value: Double
    let series: String
}

struct TimePoint: Identifiable {
    let id = UUID()
    let date: Date
    let value: Double
    let series: String
}

struct DashboardView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        RemotePage("总览", fetch: {
            try await API.shared.many([
                "ov": "/api/dashboard/overview",
                "alerts": "/api/alerts/pending",
                "sys": "/api/system/stats",
                "plat": "/api/platforms/overview"
            ])
        }) { d, reload in
            DashboardContent(d: d, reload: reload)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 6) {
                    StatusDot(color: app.liveConnected ? Theme.green : Color.gray, pulse: app.liveConnected)
                    Text(app.liveConnected ? "实时" : "离线").font(.caption.weight(.semibold))
                        .foregroundStyle(app.liveConnected ? Theme.green : .secondary)
                }
            }
        }
    }
}

struct DashboardContent: View {
    @EnvironmentObject var app: AppState
    let d: JSON
    let reload: () -> Void

    var keywords: [JSON] { d["ov"]["keywords"].array }
    var alerts: [JSON] { d["alerts"].array }

    var body: some View {
        hero
        tiles
        if !app.liveEvents.isEmpty { liveFeed }
        heatMatrix
        platformSentiment
        riskRanking
        alertsTimeline
        if let g = d["ov"]["generatedAt"].date {
            Text("数据生成于 \(Fmt.fullTime(g))").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
    }

    // MARK: 雷达主卡
    private var hero: some View {
        let alertN = keywords.filter { $0["status"].str() == "alert" }.count
        let warnN = keywords.filter { ["warning", "watch"].contains($0["status"].str()) }.count
        let normalN = keywords.count - alertN - warnN
        let state: (String, Color, String) = alertN > 0 ? ("高危", Theme.red, "\(alertN) 个关键词出现高优先级舆情")
            : warnN > 0 ? ("关注", Theme.amber, "\(warnN) 个关键词需关注") : ("平稳", Theme.green, "所有监测对象舆情平稳")
        return HStack(spacing: 16) {
            ZStack {
                Circle().stroke(state.1.opacity(0.25), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: keywords.isEmpty ? 0 : CGFloat(normalN) / CGFloat(max(1, keywords.count)))
                    .stroke(AngularGradient(colors: [state.1, Theme.cyan, state.1], center: .center), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(state.0).font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(state.1)
                    Text("态势").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 92, height: 92)
            VStack(alignment: .leading, spacing: 8) {
                Text(state.2).font(.headline).lineLimit(2)
                HStack(spacing: 6) {
                    Pill(text: "高危 \(alertN)", color: Theme.red, icon: "exclamationmark.octagon.fill")
                    Pill(text: "关注 \(warnN)", color: Theme.amber, icon: "eye.fill")
                    Pill(text: "平稳 \(normalN)", color: Theme.green, icon: "checkmark.seal.fill")
                }
            }
        }
        .glass(padding: 16, radius: 22, tint: state.1)
    }

    private var tiles: some View {
        let sys = d["sys"]
        let plats = d["plat"]["platforms"].array
        let healthy = plats.filter { $0["enabled"].bool && $0["state"].str() == "healthy" }.count
        let enabled = plats.filter { $0["enabled"].bool }.count
        let engines = keywords.filter { $0["enabled"].bool }.count
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            StatTile(title: "关键词", value: "\(keywords.count)", icon: "scope", color: Theme.cyan, sub: "引擎运行 \(engines)")
            StatTile(title: "待处理预警", value: "\(alerts.count)", icon: "bell.badge.fill", color: alerts.isEmpty ? Theme.green : Theme.red, sub: "P0 \(alerts.filter { $0["priority"]["P0"].int > 0 }.count)")
            StatTile(title: "平台健康", value: plats.isEmpty ? "—" : "\(healthy)/\(enabled)", icon: "waveform.path.ecg", color: healthy == enabled ? Theme.green : Theme.amber, sub: "已启用平台")
            StatTile(title: "累计搜索", value: Fmt.number(sys["totalSearches"]), icon: "magnifyingglass", color: Theme.violet)
            StatTile(title: "数据量", value: sys["dataSize"].str("—"), icon: "internaldrive.fill", color: Theme.blue, sub: "\(sys["fileCount"].int) 文件")
            StatTile(title: "错误", value: "\(sys["errorCount"].int)", icon: "ladybug.fill", color: sys["errorCount"].int > 0 ? Theme.amber : Theme.green, sub: "运行 \(sys["uptime"].str("—"))")
        }
    }

    private var liveFeed: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "实时动态", icon: "bolt.horizontal.fill", trailing: "LIVE")
            ForEach(app.liveEvents.prefix(6)) { e in
                HStack(spacing: 10) {
                    StatusDot(color: e.color)
                    Text(e.title).font(.subheadline).lineLimit(2)
                    Spacer()
                    Text(Fmt.relative(e.at)).font(.caption2).foregroundStyle(.secondary)
                }
                .onTapGesture {
                    if let s = e.data["slug"].string { app.routeSlug = s; app.selectedTab = 1 }
                }
            }
        }
        .glass()
    }

    // MARK: 热力矩阵
    private var heatMatrix: some View {
        let maxV = max(1, keywords.flatMap { $0["dailyCounts"].array.map { $0["count"].num } }.max() ?? 1)
        let days = keywords.first?["dailyCounts"].array.map { $0["date"].str() } ?? []
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "近7日声量热力", icon: "square.grid.3x3.fill")
            if keywords.isEmpty {
                Text("还没有关键词，去「关键词」添加监测对象").font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 4) {
                    Text("").frame(width: 64, alignment: .leading)
                    ForEach(days, id: \.self) { day in
                        Text(String(day.suffix(5))).font(.system(size: 9)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                }
                ForEach(keywords, id: \.self) { k in
                    HStack(spacing: 4) {
                        Text(k["name"].str()).font(.caption.weight(.medium)).lineLimit(1).frame(width: 64, alignment: .leading)
                        ForEach(Array(k["dailyCounts"].array.enumerated()), id: \.offset) { _, c in
                            let v = c["count"].num
                            let t = v / maxV
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(v == 0 ? AnyShapeStyle(Theme.subtle) : AnyShapeStyle(heatColor(t)))
                                .frame(height: 24)
                                .frame(maxWidth: .infinity)
                                .overlay(Text(v > 0 ? Fmt.number(v) : "").font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.9)))
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { app.routeSlug = k["slug"].str(); app.selectedTab = 1 }
                }
                HStack(spacing: 4) {
                    Text("低").font(.caption2).foregroundStyle(.secondary)
                    ForEach([0.1, 0.3, 0.5, 0.7, 0.9], id: \.self) { t in
                        RoundedRectangle(cornerRadius: 2).fill(heatColor(t)).frame(width: 18, height: 8)
                    }
                    Text("高").font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .glass()
    }

    private func heatColor(_ t: Double) -> Color {
        if t < 0.33 { return Theme.cyan.opacity(0.35 + t) }
        if t < 0.66 { return Theme.violet.opacity(0.5 + t * 0.5) }
        if t < 0.85 { return Theme.amber.opacity(0.9) }
        return Theme.red
    }

    // MARK: 平台 × 情感
    private var platformSentiment: some View {
        var agg: [String: (Double, Double, Double)] = [:]
        for k in keywords {
            for (p, v) in k["platformSentiment"].object {
                let cur = agg[p] ?? (0, 0, 0)
                agg[p] = (cur.0 + v["positive"].num, cur.1 + v["neutral"].num, cur.2 + v["negative"].num)
            }
        }
        let sorted = agg.sorted { ($0.value.0 + $0.value.1 + $0.value.2) > ($1.value.0 + $1.value.1 + $1.value.2) }
        var pts: [CatPoint] = []
        for (p, v) in sorted.prefix(10) {
            pts.append(CatPoint(label: p, value: v.0, series: "正面"))
            pts.append(CatPoint(label: p, value: v.1, series: "中性"))
            pts.append(CatPoint(label: p, value: v.2, series: "负面"))
        }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "今日 平台 × 情感", icon: "chart.bar.xaxis")
            if pts.isEmpty {
                Text("今日暂无采集数据").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart(pts) { p in
                    BarMark(x: .value("数量", p.value), y: .value("平台", p.label))
                        .foregroundStyle(by: .value("情感", p.series))
                }
                .chartForegroundStyleScale(["正面": Theme.green, "中性": Color.gray.opacity(0.55), "负面": Theme.red])
                .frame(height: CGFloat(max(120, sorted.prefix(10).count * 30)))
            }
        }
        .glass()
    }

    private var riskRanking: some View {
        let ranked = keywords.sorted { a, b in
            let ra = statusRank(a["status"].str()), rb = statusRank(b["status"].str())
            if ra != rb { return ra > rb }
            return a["riskScore"].num > b["riskScore"].num
        }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "风险排行", icon: "flame.fill")
            if ranked.isEmpty {
                Text("暂无关键词").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(ranked.prefix(8), id: \.self) { k in
                Button {
                    Haptics.tap()
                    app.routeSlug = k["slug"].str()
                    app.selectedTab = 1
                } label: {
                    HStack(spacing: 10) {
                        StatusDot(color: Theme.statusColor(k["status"].str()), pulse: k["status"].str() == "alert")
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(k["name"].str()).font(.subheadline.weight(.semibold))
                                if k["quake"]["level"].exists && k["quake"]["level"].str() != "none" {
                                    Pill(text: "震荡 \(k["quake"]["level"].str())", color: Theme.amber, icon: "waveform.path")
                                }
                            }
                            Text(k["quake"]["reasons"].strings.first ?? k["statusText"].str())
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(k["stats"]["total"].int) 条").font(.caption.weight(.bold))
                            Pill(text: "可信 \(k["confidence"].str("C"))", color: Theme.violet)
                        }
                    }
                    .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
                if k != ranked.prefix(8).last { Divider().opacity(0.4) }
            }
        }
        .glass()
    }

    private func statusRank(_ s: String) -> Int {
        switch s { case "alert": return 3; case "warning", "watch": return 2; default: return 1 }
    }

    private var alertsTimeline: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "预警时间线", icon: "clock.badge.exclamationmark.fill", trailing: "\(alerts.count) 条").padding(.bottom, 10)
            if alerts.isEmpty {
                HStack { Image(systemName: "checkmark.shield.fill").foregroundStyle(Theme.green); Text("当前无待处理预警").font(.footnote) }
            }
            ForEach(Array(alerts.prefix(8).enumerated()), id: \.offset) { i, a in
                let c = a["priority"]["P0"].int > 0 ? Theme.red : Theme.statusColor(a["status"].str())
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        Circle().fill(c).frame(width: 10, height: 10).shadow(color: c, radius: 4).padding(.top, 4)
                        if i < min(alerts.count, 8) - 1 {
                            Rectangle().fill(c.opacity(0.3)).frame(width: 2).frame(maxHeight: .infinity)
                        }
                    }
                    .frame(width: 12)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(a["name"].str(a["slug"].str())).font(.subheadline.weight(.bold))
                            Text(a["statusText"].str()).font(.caption).foregroundStyle(c)
                            Spacer()
                            Text(Fmt.time(a["createdAt"])).font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(a["summary"].str()).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.bottom, 14)
                }
                .contentShape(Rectangle())
                .onTapGesture { app.selectedTab = 2 }
            }
        }
        .glass()
    }
}
