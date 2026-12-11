import SwiftUI
import Charts

struct TrendsSection: View {
    let slug: String
    let reloadKey: Int
    @State private var range = "24h"
    @State private var period = "24h"

    var body: some View {
        RemoteSection(key: "trends-\(slug)-\(reloadKey)", fetch: {
            try await API.shared.many([
                "chart": "/api/keywords/\(slug)/chart-data",
                "heat": "/api/keywords/\(slug)/heat-analysis"
            ])
        }) { d, _ in
            let chart = d["chart"]
            let series = (range == "24h" ? chart["summary"]["last24h"] : chart["summary"]["last7d"]).array
            Picker("范围", selection: $range) {
                Text("近24小时").tag("24h")
                Text("近7天").tag("7d")
            }
            .pickerStyle(.segmented)
            if series.isEmpty {
                EmptyState(icon: "chart.xyaxis.line", title: "暂无趋势数据", message: "采集几轮后这里会出现声量、平台、情感与优先级趋势")
            } else {
                VolumeChart(series: series, unit: range == "24h" ? Calendar.Component.hour : .day)
                StackedChart(title: "平台分布", icon: "square.stack.3d.up.fill", series: series, field: "platforms", colors: nil)
                StackedChart(title: "情感趋势", icon: "face.smiling", series: series, field: "sentiment",
                             colors: ["正面": Theme.green, "中性": Color.gray.opacity(0.55), "负面": Theme.red])
                StackedChart(title: "优先级趋势", icon: "flag.fill", series: series, field: "priority",
                             colors: ["P0": Theme.red, "P1": Theme.amber, "P2": Theme.cyan, "P3": Color.gray.opacity(0.5)])
            }
            HeatCard(h: d["heat"])
            CompareCard(slug: slug, period: $period)
            ActivityCard(activity: chart["activity"].array)
        }
    }
}

struct VolumeChart: View {
    let series: [JSON]
    let unit: Calendar.Component

    var body: some View {
        let pts = series.compactMap { p -> TimePoint? in
            guard let d = p["ts"].date else { return nil }
            return TimePoint(date: d, value: p["total"].num, series: "声量")
        }
        let total = series.reduce(0) { $0 + $1["total"].num }
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "声量趋势", icon: "waveform.path.ecg", trailing: "合计 \(Fmt.number(total))")
            Chart(pts) { p in
                AreaMark(x: .value("时间", p.date), y: .value("数量", p.value))
                    .foregroundStyle(LinearGradient(colors: [Theme.cyan.opacity(0.45), Theme.cyan.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.catmullRom)
                LineMark(x: .value("时间", p.date), y: .value("数量", p.value))
                    .foregroundStyle(Theme.cyan)
                    .lineStyle(StrokeStyle(lineWidth: 2.2))
                    .interpolationMethod(.catmullRom)
            }
            .frame(height: 180)
        }
        .glass()
    }
}

struct StackedChart: View {
    let title: String
    let icon: String
    let series: [JSON]
    let field: String
    let colors: [String: Color]?

    var body: some View {
        var pts: [TimePoint] = []
        var totals: [String: Double] = [:]
        for p in series {
            guard let d = p["ts"].date else { continue }
            for (k, v) in p[field].object {
                pts.append(TimePoint(date: d, value: v.num, series: k))
                totals[k, default: 0] += v.num
            }
        }
        let keys = totals.sorted { $0.value > $1.value }.map { $0.key }
        let domain = colors.map { c in c.keys.sorted() } ?? keys
        let range = colors.map { c in c.keys.sorted().map { c[$0] ?? .gray } } ?? keys.enumerated().map { Theme.color(for: $0.offset) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, icon: icon)
            if pts.isEmpty {
                Text("暂无数据").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart(pts) { p in
                    BarMark(x: .value("时间", p.date), y: .value("数量", p.value))
                        .foregroundStyle(by: .value("类别", p.series))
                }
                .chartForegroundStyleScale(domain: domain, range: range)
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(height: 190)
                Flow {
                    ForEach(keys.prefix(12), id: \.self) { k in
                        Text("\(k) \(Fmt.number(totals[k] ?? 0))").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .glass()
    }
}

struct HeatCard: View {
    let h: JSON
    var body: some View {
        let pts = h["heatHistory"].array.compactMap { p -> TimePoint? in
            guard let d = p["ts"].date else { return nil }
            return TimePoint(date: d, value: p["heat"].num, series: "热度")
        }
        let trend = h["heatTrend"].str()
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "热度分析", icon: "flame.fill")
            if !h["__error"].isNull {
                Text(h["__error"].str()).font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(h["currentHeat"].int)").font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [Theme.amber, Theme.red], startPoint: .top, endPoint: .bottom))
                    VStack(alignment: .leading) {
                        Text("当前热度").font(.caption).foregroundStyle(.secondary)
                        Pill(text: trend == "rising" ? "上升" : trend == "falling" ? "下降" : "平稳",
                             color: trend == "rising" ? Theme.red : trend == "falling" ? Theme.green : Theme.cyan,
                             icon: trend == "rising" ? "arrow.up.right" : trend == "falling" ? "arrow.down.right" : "arrow.right")
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("6h 预测 \(h["prediction"]["next6h"].int)").font(.caption.weight(.semibold))
                        Text("24h 预测 \(h["prediction"]["next24h"].int)").font(.caption.weight(.semibold))
                        Text("置信 \(Int(h["prediction"]["confidence"].num * 100))%").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if !pts.isEmpty {
                    Chart(pts) { p in
                        LineMark(x: .value("时间", p.date), y: .value("热度", p.value))
                            .foregroundStyle(Theme.amber)
                            .interpolationMethod(.monotone)
                        PointMark(x: .value("时间", p.date), y: .value("热度", p.value))
                            .foregroundStyle(Theme.red)
                            .symbolSize(14)
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 140)
                }
                let factors = h["heatFactors"].sortedNumericPairs
                if !factors.isEmpty {
                    ForEach(factors, id: \.0) { f in
                        HStack {
                            Text(factorName(f.0)).font(.caption).frame(width: 70, alignment: .leading)
                            ProgressView(value: min(f.1, 100), total: 100).tint(Theme.amber)
                            Text("\(Int(f.1))").font(.caption2.monospacedDigit()).frame(width: 30, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .glass(tint: Theme.amber)
    }

    private func factorName(_ k: String) -> String {
        switch k {
        case "volume": return "声量"
        case "engagement": return "互动"
        case "sentiment_intensity": return "情绪强度"
        case "cross_platform": return "跨平台"
        default: return k
        }
    }
}

struct CompareCard: View {
    let slug: String
    @Binding var period: String

    var body: some View {
        RemoteSection(key: "cmp-\(slug)-\(period)", fetch: {
            try await API.shared.get("/api/keywords/\(slug)/compare", ["period": period])
        }) { c, _ in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "环比对比", icon: "arrow.left.arrow.right")
                    Picker("", selection: $period) {
                        Text("24h").tag("24h")
                        Text("48h").tag("48h")
                        Text("7d").tag("7d")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                HStack(spacing: 10) {
                    cmp("声量", c["current"]["volume"], c["previous"]["volume"], c["changes"]["volume"])
                    cmp("互动", c["current"]["engagement"], c["previous"]["engagement"], c["changes"]["engagement"])
                    cmp("情感", c["current"]["sentiment"], c["previous"]["sentiment"], c["changes"]["sentiment"])
                }
                ForEach(Array(c["anomalies"].array.enumerated()), id: \.offset) { _, a in
                    Label(a.string ?? a["text"].str(a["message"].str(a["description"].str())), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Theme.amber)
                }
            }
            .glass()
        }
    }

    private func cmp(_ t: String, _ cur: JSON, _ prev: JSON, _ ch: JSON) -> some View {
        let s = ch.str("0%")
        let up = !s.hasPrefix("-") && s != "0%"
        return VStack(alignment: .leading, spacing: 4) {
            Text(t).font(.caption).foregroundStyle(.secondary)
            Text(Fmt.number(cur)).font(.system(size: 18, weight: .bold, design: .rounded))
            Text("上期 \(Fmt.number(prev))").font(.caption2).foregroundStyle(.secondary)
            Text(s).font(.caption.weight(.bold)).foregroundStyle(s == "0%" ? Color.secondary : (up ? Theme.red : Theme.green))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.subtle))
    }
}

struct ActivityCard: View {
    let activity: [JSON]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "采集活动", icon: "list.bullet.rectangle", trailing: "\(activity.count) 次")
            if activity.isEmpty { Text("暂无采集记录").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(activity.reversed().prefix(12).enumerated()), id: \.offset) { _, a in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: a["trigger"].str() == "auto" ? "bolt.circle.fill" : "hand.tap.fill")
                        .foregroundStyle(a["priority"]["P0"].int > 0 ? Theme.red : Theme.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(a["trigger"].str() == "auto" ? "自动" : "手动")采集 \(a["total"].int) 条" + (a["priority"]["P0"].int > 0 ? " · P0 \(a["priority"]["P0"].int)" : ""))
                            .font(.caption.weight(.semibold))
                        let terms = a["searchTerms"].strings + a["associationTerms"].strings
                        if !terms.isEmpty { Text(terms.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Fmt.time(a["ts"])).font(.caption2).foregroundStyle(.secondary)
                        if a["adaptiveInterval"].exists { Text("间隔 \(a["adaptiveInterval"].int)m").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .glass()
    }
}
