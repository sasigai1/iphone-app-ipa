import SwiftUI
import Charts

// MARK: - 事件聚类

struct EventsSection: View {
    let slug: String
    let reloadKey: Int
    @State private var date = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("范围", selection: $date) {
                Text("今日").tag("")
                Text("全部日期").tag("all")
            }
            .pickerStyle(.segmented)
            RemoteSection(key: "ev-\(slug)-\(date)-\(reloadKey)", fetch: {
                try await API.shared.get("/api/keywords/\(slug)/events", date.isEmpty ? [:] : ["date": date])
            }) { d, _ in
                let st = d["stats"]
                HStack(spacing: 10) {
                    StatTile(title: "事件", value: "\(st["totalEvents"].int)", icon: "sparkles.rectangle.stack.fill", color: Theme.violet)
                    StatTile(title: "跨平台", value: "\(st["crossPlatformEvents"].int)", icon: "point.3.connected.trianglepath.dotted", color: Theme.amber)
                    StatTile(title: "已归类", value: "\(st["groupedResults"].int)/\(st["totalResults"].int)", icon: "tray.full.fill", color: Theme.cyan)
                }
                if d["events"].array.isEmpty {
                    EmptyState(icon: "sparkles.rectangle.stack", title: "暂无事件", message: "系统会把相似内容自动聚类成事件")
                }
                ForEach(Array(d["events"].array.enumerated()), id: \.offset) { _, e in
                    EventCard(e: e, slug: slug)
                }
                if !d["ungrouped"].array.isEmpty {
                    DisclosureGroup("未归类内容（\(d["ungrouped"].array.count)）") {
                        VStack(spacing: 10) {
                            ForEach(Array(d["ungrouped"].array.prefix(30).enumerated()), id: \.offset) { _, r in
                                ResultRow(r: r, slug: slug)
                            }
                        }
                        .padding(.top, 8)
                    }
                    .glass()
                }
            }
        }
    }
}

struct EventCard: View {
    let e: JSON
    let slug: String
    @State private var expanded = false

    var body: some View {
        let pri = e["maxPriority"].str("P3")
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(e["name"].str("未命名事件")).font(.headline).lineLimit(2)
                    HStack(spacing: 6) {
                        Pill(text: pri, color: Theme.priorityColor(pri), filled: pri == "P0")
                        Pill(text: e["sentimentLabel"].str("—"), color: Theme.sentimentColor(e["sentimentLabel"].str()))
                        Pill(text: lifecycle(e["lifecycle"].str()), color: Theme.statusColor(e["lifecycle"].str()))
                    }
                }
                Spacer()
                VStack(spacing: 0) {
                    Text("\(e["heatScore"].int)").font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(Theme.amber)
                    Text("热度").font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 14) {
                Label("\(e["totalCount"].int) 条", systemImage: "doc.on.doc")
                Label("\(e["platformCount"].int) 平台", systemImage: "square.stack.3d.up")
                Label(Fmt.number(e["totalEngagement"]), systemImage: "heart")
                Spacer()
                Text("\(Fmt.time(e["firstSeen"])) → \(Fmt.time(e["lastSeen"]))")
            }
            .font(.caption2).foregroundStyle(.secondary)
            SentimentBar(pos: e["sentimentPercent"]["positive"].num, neu: e["sentimentPercent"]["neutral"].num, neg: e["sentimentPercent"]["negative"].num)
            let plats = e["platforms"].sortedNumericPairs
            if !plats.isEmpty {
                Flow { ForEach(plats, id: \.0) { p in Pill(text: "\(p.0) \(Int(p.1))", color: Theme.cyan, icon: Theme.platformIcon(p.0)) } }
            }
            if e["topContent"].exists {
                Button { Presenter.open(e["topContent"]["url"].str()) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("代表内容").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        Text(e["topContent"]["title"].str(e["topContent"]["content"].str())).font(.footnote).lineLimit(2).multilineTextAlignment(.leading)
                            .foregroundStyle(Color.primary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.subtle))
                }
                .buttonStyle(.plain)
            }
            if !e["results"].array.isEmpty {
                Button { withAnimation(.spring()) { expanded.toggle() } } label: {
                    Label(expanded ? "收起" : "查看全部 \(e["results"].array.count) 条", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                if expanded {
                    ForEach(Array(e["results"].array.prefix(40).enumerated()), id: \.offset) { _, r in
                        ResultRow(r: r, slug: slug)
                    }
                }
            }
        }
        .glass(tint: pri == "P0" ? Theme.red : nil)
    }

    private func lifecycle(_ l: String) -> String {
        switch l {
        case "emerging": return "萌芽"
        case "rising", "growing": return "上升"
        case "peak", "peaking": return "高峰"
        case "declining", "fading": return "衰退"
        case "stable": return "平稳"
        default: return l.isEmpty ? "—" : l
        }
    }
}

// MARK: - 联想词 / 关注词

struct AssociationSection: View {
    let slug: String
    let reloadKey: Int
    @State private var addTerm = false
    @State private var addFocus = false
    @State private var assocStatus: JSON = .null
    @State private var polling = false
    @State private var depth = 2.0
    @State private var perLevel = 3.0
    @State private var reload = 0

    var body: some View {
        RemoteSection(key: "assoc-\(slug)-\(reloadKey)-\(reload)", fetch: {
            try await API.shared.many([
                "a": "/api/keywords/\(slug)/association",
                "f": "/api/keywords/\(slug)/focus-terms",
                "s": "/api/keywords/\(slug)/association-search-status"
            ])
        }) { d, _ in
            let a = d["a"]
            let terms = a["terms"].array
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "联想词池", icon: "point.3.filled.connected.trianglepath.dotted", trailing: "\(terms.count)/30")
                }
                Toggle("自动联想扩展搜索", isOn: Binding(get: { a["enabled"].bool }, set: { v in
                    saveAssoc(enabled: v, terms: terms.map { $0["term"].str() }, frequency: a["frequency"].int)
                }))
                .tint(Theme.cyan)
                Stepper("每 \(max(1, a["frequency"].int)) 轮带一个联想词", value: Binding(get: { max(1, a["frequency"].int) }, set: { v in
                    saveAssoc(enabled: a["enabled"].bool, terms: terms.map { $0["term"].str() }, frequency: v)
                }), in: 1...10)
                .font(.subheadline)
                Flow {
                    ForEach(Array(terms.enumerated()), id: \.offset) { _, t in
                        Menu {
                            Text("搜索 \(t["searchCount"].int) 次 · 上次 \(t["lastResultCount"].int) 条（有效 \(t["lastFilteredCount"].int)）")
                            Button(role: .destructive) {
                                saveAssoc(enabled: a["enabled"].bool, terms: terms.map { $0["term"].str() }.filter { $0 != t["term"].str() }, frequency: a["frequency"].int)
                            } label: { Label("移除", systemImage: "trash") }
                        } label: {
                            Pill(text: "\(t["term"].str()) · \(t["searchCount"].int)", color: t["searchCount"].int > 0 ? Theme.cyan : .gray)
                        }
                    }
                    Button { addTerm = true } label: { Pill(text: "添加", color: Theme.green, icon: "plus") }
                }
                .textPrompt("添加联想词", isPresented: $addTerm, placeholder: "例如：新剧、代言") { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    saveAssoc(enabled: a["enabled"].bool, terms: terms.map { $0["term"].str() } + [t], frequency: a["frequency"].int)
                }
            }
            .glass()

            let focus = d["f"]["terms"].strings
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "重点关注词", icon: "scope", trailing: "\(focus.count)/20")
                Text("包含关注词的内容会被优先排序与预警").font(.caption).foregroundStyle(.secondary)
                Flow {
                    ForEach(focus, id: \.self) { t in
                        Button {
                            saveFocus(focus.filter { $0 != t })
                        } label: { Pill(text: t, color: Theme.pink, icon: "xmark") }
                    }
                    Button { addFocus = true } label: { Pill(text: "添加", color: Theme.green, icon: "plus") }
                }
                .textPrompt("添加关注词", isPresented: $addFocus, placeholder: "例如：塌房、退出") { v in
                    let t = v.trimmingCharacters(in: .whitespaces)
                    if !t.isEmpty { saveFocus(focus + [t]) }
                }
            }
            .glass()

            deepSearchCard(initial: d["s"])
        }
    }

    @ViewBuilder
    private func deepSearchCard(initial: JSON) -> some View {
        let s = assocStatus.isNull ? initial : assocStatus
        let status = s["status"].str("idle")
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "联想深度搜索", icon: "magnifyingglass.circle.fill", trailing: statusText(status))
            if status == "running" || polling {
                ProgressView().tint(Theme.cyan)
                if s["currentRound"].exists {
                    Text("当前：\(s["currentRound"]["term"].str()) · 深度 \(s["currentRound"]["depth"].int)").font(.caption)
                }
            } else {
                Stepper("最大深度 \(Int(depth))", value: $depth, in: 1...3).font(.subheadline)
                Stepper("每层词数 \(Int(perLevel))", value: $perLevel, in: 1...5).font(.subheadline)
                Button { startDeep() } label: { Label("开始深度搜索", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle())
            }
            if s["totalResults"].exists {
                Text("累计结果 \(s["totalResults"].int) · 用时 \(Fmt.duration(ms: s["elapsedMs"].num))").font(.caption).foregroundStyle(.secondary)
            }
            if s["error"].exists { Text(s["error"].str()).font(.caption).foregroundStyle(Theme.red) }
            ForEach(Array(s["rounds"].array.enumerated()), id: \.offset) { _, r in
                HStack {
                    Text(String(repeating: "  ", count: max(0, r["depth"].int - 1)) + "↳ " + r["term"].str()).font(.caption)
                    Spacer()
                    Text("\(r["resultCount"].int) / 有效 \(r["filteredCount"].int)").font(.caption2).foregroundStyle(r["error"].exists ? Theme.red : .secondary)
                }
            }
            if !s["discoveredTerms"].array.isEmpty {
                Text("发现的新联想词").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Flow {
                    ForEach(Array(s["discoveredTerms"].array.enumerated()), id: \.offset) { _, t in
                        Pill(text: "\(t["term"].str()) \(String(format: "%.1f", t["score"].num))", color: Theme.violet)
                    }
                }
            }
        }
        .glass(tint: Theme.violet)
        .task {
            if initial["status"].str() == "running" && !polling { await poll() }
        }
    }

    private func statusText(_ s: String) -> String {
        switch s { case "running": return "进行中"; case "done": return "已完成"; case "error": return "出错"; default: return "空闲" }
    }

    private func startDeep() {
        Task {
            do {
                try await API.shared.post("/api/keywords/\(slug)/association-search", ["maxDepth": Int(depth), "maxTermsPerLevel": Int(perLevel)])
                Haptics.medium()
                await poll()
            } catch { Toast.error(error) }
        }
    }

    private func poll() async {
        polling = true
        defer { polling = false }
        for _ in 0..<300 {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let s = try? await API.shared.get("/api/keywords/\(slug)/association-search-status") else { continue }
            withAnimation { assocStatus = s }
            if s["status"].str() != "running" {
                if s["status"].str() == "done" { Haptics.success(); Toast.show("深度搜索完成") }
                return
            }
        }
    }

    private func saveAssoc(enabled: Bool, terms: [String], frequency: Int) {
        perform("联想词已更新", {
            try await API.shared.post("/api/keywords/\(slug)/association", ["enabled": enabled, "terms": terms, "frequency": max(1, frequency)])
        }) { reload += 1 }
    }

    private func saveFocus(_ terms: [String]) {
        perform("关注词已更新", {
            try await API.shared.post("/api/keywords/\(slug)/focus-terms", ["terms": terms])
        }) { reload += 1 }
    }
}

// MARK: - 实体

struct EntitySection: View {
    let slug: String
    let reloadKey: Int
    @State private var reload = 0
    @State private var addAlias = false
    @State private var discovering = false
    @State private var discovered: JSON = .null

    var body: some View {
        RemoteSection(key: "ent-\(slug)-\(reloadKey)-\(reload)", fetch: {
            try await API.shared.many([
                "e": "/api/keywords/\(slug)/entity",
                "s": "/api/keywords/\(slug)/entity/suggestions"
            ])
        }) { d, _ in
            let e = d["e"]
            let aliases = e["aliases"].strings
            let sources = e["sources"].array
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "实体画像 · \(e["name"].str())", icon: "person.text.rectangle.fill")
                Toggle("自动发现别名与信源", isOn: Binding(get: { e["autoDiscover"].bool }, set: { v in save(["autoDiscover": v]) }))
                    .tint(Theme.cyan)
                Text("别名（搜索时自动扩展）").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                Flow {
                    ForEach(aliases, id: \.self) { a in
                        Button { save(["aliases": aliases.filter { $0 != a }]) } label: { Pill(text: a, color: Theme.cyan, icon: "xmark") }
                    }
                    Button { addAlias = true } label: { Pill(text: "添加别名", color: Theme.green, icon: "plus") }
                }
                Text("追踪信源").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                if sources.isEmpty { Text("暂无").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(sources.enumerated()), id: \.offset) { idx, s in
                    HStack {
                        Image(systemName: Theme.platformIcon(s["platform"].str())).foregroundStyle(Theme.violet)
                        VStack(alignment: .leading) {
                            Text(s["name"].str(s["tag"].str(s["id"].str()))).font(.subheadline)
                            Text("\(s["type"].str()) · \(s["platform"].str())\(s["autoDiscovered"].bool ? " · 自动" : "")").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            var arr = sources.map { $0.any }
                            arr.remove(at: idx)
                            save(["sources": arr])
                        } label: { Image(systemName: "minus.circle.fill").foregroundStyle(Theme.red) }
                        .buttonStyle(.plain)
                    }
                }
                Text("上次发现：\(Fmt.time(e["lastDiscoveryAt"]))").font(.caption2).foregroundStyle(.secondary)
                Button { discover() } label: {
                    HStack { if discovering { ProgressView() }; Label("立即运行实体发现", systemImage: "sparkle.magnifyingglass") }
                }
                .buttonStyle(GhostButtonStyle(color: Theme.violet))
                .disabled(discovering)
            }
            .glass()
            .textPrompt("添加别名", isPresented: $addAlias, placeholder: "昵称 / 英文名 / 粉丝称呼") { v in
                let t = v.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { save(["aliases": aliases + [t]]) }
            }

            let disc = discovered.exists ? discovered : e["_lastDiscovery"]
            if disc.exists {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "发现结果", icon: "sparkles")
                    discoveryGroup("相关人物", disc["related_persons"].array, aliases: aliases, sources: sources)
                    discoveryGroup("话题标签", disc["hashtags"].array, aliases: aliases, sources: sources)
                    discoveryGroup("账号", disc["accounts"].array, aliases: aliases, sources: sources)
                    discoveryGroup("别名候选", disc["aliases"].array, aliases: aliases, sources: sources)
                }
                .glass()
            }

            let sug = d["s"]["suggestions"].array
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "系统建议信源", icon: "wand.and.stars", trailing: "\(sug.count)")
                if sug.isEmpty { Text("暂无建议").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(sug.prefix(20).enumerated()), id: \.offset) { _, s in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(s["name"].str(s["tag"].str())).font(.subheadline).lineLimit(1)
                            Text("\(s["type"].str()) · 出现 \(s["count"].int) 次 · 置信 \(Int(s["confidence"].num * 100))%").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            var arr = sources.map { $0.any }
                            arr.append(["type": s["type"].str(), "name": s["name"].str(), "tag": s["tag"].str(), "platform": s["platform"].str(), "id": s["id"].str(), "autoDiscovered": true] as [String: Any])
                            save(["sources": arr])
                        } label: { Image(systemName: "plus.circle.fill").foregroundStyle(Theme.green) }
                        .buttonStyle(.plain)
                    }
                }
            }
            .glass()
        }
    }

    @ViewBuilder
    private func discoveryGroup(_ title: String, _ items: [JSON], aliases: [String], sources: [JSON]) -> some View {
        if !items.isEmpty {
            Text(title).font(.caption.weight(.bold)).foregroundStyle(.secondary)
            Flow {
                ForEach(Array(items.prefix(20).enumerated()), id: \.offset) { _, it in
                    let label = it.string ?? it["name"].str(it["tag"].str(it["alias"].str()))
                    Menu {
                        Button { save(["aliases": aliases + [label.replacingOccurrences(of: "#", with: "")]]) } label: { Label("加为别名", systemImage: "person.badge.plus") }
                        Button {
                            var arr = sources.map { $0.any }
                            arr.append(["type": it["type"].str(title), "name": label, "tag": it["tag"].str(), "platform": it["platform"].str(), "autoDiscovered": true] as [String: Any])
                            save(["sources": arr])
                        } label: { Label("加为信源", systemImage: "antenna.radiowaves.left.and.right") }
                    } label: {
                        Pill(text: "\(label)\(it["count"].exists ? " ×\(it["count"].int)" : "")", color: Theme.violet)
                    }
                }
            }
        }
    }

    private func save(_ body: [String: Any]) {
        perform("实体已更新", { try await API.shared.post("/api/keywords/\(slug)/entity", body) }) { reload += 1 }
    }

    private func discover() {
        discovering = true
        Task {
            defer { discovering = false }
            do {
                let r = try await API.shared.post("/api/keywords/\(slug)/entity/discover", [:], long: true)
                discovered = r["discoveries"]
                Haptics.success()
                Toast.show("实体发现完成（分析 \(r["resultCount"].int) 条）")
            } catch { Toast.error(error) }
        }
    }
}

// MARK: - 历史 / 规律 / 里程碑

struct HistorySection: View {
    let slug: String
    let reloadKey: Int

    var body: some View {
        RemoteSection(key: "his-\(slug)-\(reloadKey)", fetch: {
            try await API.shared.many([
                "h": "/api/keywords/\(slug)/history",
                "p": "/api/keywords/\(slug)/patterns",
                "m": "/api/keywords/\(slug)/milestones",
                "f": "/api/learning/frequency/\(slug)"
            ])
        }) { d, _ in
            let days = d["h"]["days"].array
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "每日声量", icon: "calendar", trailing: "共 \(Fmt.number(d["h"]["total"]))")
                let pts = days.compactMap { x -> TimePoint? in
                    guard let dt = x["date"].date else { return nil }
                    return TimePoint(date: dt, value: x["count"].num, series: "量")
                }
                if pts.isEmpty { Text("暂无历史").font(.footnote).foregroundStyle(.secondary) } else {
                    Chart(pts) { p in
                        BarMark(x: .value("日期", p.date, unit: .day), y: .value("数量", p.value))
                            .foregroundStyle(Theme.accentGradient)
                    }
                    .frame(height: 160)
                }
            }
            .glass()

            let pat = d["p"]
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "活跃规律", icon: "clock.arrow.2.circlepath", trailing: pat["analyzedDays"].exists ? "\(pat["analyzedDays"].int) 天" : nil)
                if pat["insight"].exists { Text(pat["insight"].str()).font(.subheadline) }
                let wk = pat["weekday"].array.map { CatPoint(label: $0["day"].str(), value: $0["avg"].num, series: "w") }
                if !wk.isEmpty {
                    Chart(wk) { p in
                        BarMark(x: .value("星期", p.label), y: .value("日均", p.value))
                            .foregroundStyle(p.label == pat["peakDay"].str() ? Theme.amber : Theme.violet)
                    }
                    .frame(height: 130)
                }
                let hr = pat["hourly"].array.map { CatPoint(label: String(format: "%02d", $0["hour"].int), value: $0["count"].num, series: "h") }
                if hr.contains(where: { $0.value > 0 }) {
                    Chart(hr) { p in
                        BarMark(x: .value("小时", p.label), y: .value("数量", p.value)).foregroundStyle(Theme.cyan)
                    }
                    .chartXAxis { AxisMarks(values: ["00", "06", "12", "18", "23"]) }
                    .frame(height: 110)
                }
            }
            .glass()

            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "里程碑", icon: "flag.checkered")
                let ms = d["m"]["milestones"].array
                if ms.isEmpty { Text("暂无显著波动").font(.footnote).foregroundStyle(.secondary) }
                ForEach(Array(ms.enumerated()), id: \.offset) { _, m in
                    HStack(alignment: .top, spacing: 10) {
                        VStack {
                            Text(String(m["date"].str().suffix(5))).font(.caption.weight(.bold))
                            Text("\(m["changePercent"].int >= 0 ? "+" : "")\(m["changePercent"].int)%").font(.caption2)
                                .foregroundStyle(m["changePercent"].int >= 0 ? Theme.red : Theme.green)
                        }
                        .frame(width: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m["title"].str()).font(.footnote).lineLimit(3)
                            HStack {
                                Pill(text: m["sentiment"].str(), color: Theme.sentimentColor(m["sentiment"].str()))
                                Pill(text: m["level"].str(), color: Theme.statusColor(m["level"].str()))
                                Text("\(m["prevCount"].int) → \(m["count"].int)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .glass()

            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "历史明细", icon: "list.bullet")
                ForEach(Array(days.reversed().enumerated()), id: \.offset) { _, x in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(x["platforms"].sortedNumericPairs.map { "\($0.0) \(Int($0.1))" }.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                            ForEach(Array(x["topTitles"].array.prefix(5).enumerated()), id: \.offset) { _, t in
                                Text("· \(t["title"].str()) ×\(t["count"].int)").font(.caption).lineLimit(2)
                            }
                        }
                    } label: {
                        HStack {
                            Text(x["date"].str()).font(.subheadline.monospacedDigit())
                            Spacer()
                            Text("\(x["count"].int) 条").font(.caption.weight(.semibold))
                            Text("+\(x["sentiment"]["pos"].int) / -\(x["sentiment"]["neg"].int)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .glass()

            let f = d["f"]
            if f["interval"].exists {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: "智能频率建议", icon: "metronome.fill")
                    KVRow(k: "建议间隔", v: "\(f["interval"].int) 分钟")
                    KVRow(k: "原因", v: f["reason"].str())
                    if f["volatility"].exists {
                        KVRow(k: "日均 / 标准差", v: "\(f["volatility"]["avg"].int) / \(f["volatility"]["stddev"].int)")
                        KVRow(k: "变异系数 CV", v: "\(f["volatility"]["cv"].num)")
                        KVRow(k: "今日 vs 均值", v: "\(f["volatility"]["surge"].int)%")
                    }
                }
                .glass()
            }
        }
    }
}

// MARK: - 引擎

struct EngineSection: View {
    let slug: String
    let reloadKey: Int
    @State private var reload = 0

    var body: some View {
        RemoteSection(key: "eng-\(slug)-\(reloadKey)-\(reload)", fetch: {
            try await API.shared.get("/api/keywords/\(slug)/engine-status")
        }) { e, _ in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeader(title: "采集引擎", icon: "engine.combustion.fill")
                    Toggle("", isOn: Binding(get: { e["enabled"].bool }, set: { v in
                        perform(v ? "引擎已启动" : "引擎已暂停", {
                            try await API.shared.post("/api/keywords/\(slug)/schedule", ["enabled": v, "intervalMinutes": max(5, e["baseInterval"].int)])
                        }) { reload += 1 }
                    }))
                    .labelsHidden().tint(Theme.green)
                }
                HStack(spacing: 10) {
                    StatTile(title: "基础间隔", value: "\(e["baseInterval"].int)m", icon: "timer", color: Theme.cyan)
                    StatTile(title: "实际间隔", value: "\(e["effectiveInterval"].int)m", icon: "speedometer", color: Theme.violet)
                    StatTile(title: "连续失败", value: "\(e["consecutiveFailures"].int)", icon: "exclamationmark.arrow.circlepath", color: e["consecutiveFailures"].int > 0 ? Theme.red : Theme.green)
                }
                KVRow(k: "间隔原因", v: e["intervalReason"].str("—"))
                KVRow(k: "上次运行", v: Fmt.time(e["lastRunAt"]))
                KVRow(k: "上次成功", v: Fmt.time(e["lastSuccessAt"]))
                KVRow(k: "下次运行", v: Fmt.time(e["nextRunAt"]))
                KVRow(k: "累计搜索 / 结果", v: "\(e["totalSearches"].int) / \(Fmt.number(e["totalResults"]))")
                KVRow(k: "含 P0", v: e["hasP0"].bool ? "是" : "否", color: e["hasP0"].bool ? Theme.red : nil)
                KVRow(k: "优先级加速", v: e["hasPriorityBoost"].bool ? "已加速（10分钟）" : "否")
                if e["lastError"].exists {
                    Label(e["lastError"].str(), systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.amber)
                }
                Button {
                    perform("已提升采集优先级 10 分钟", { try await API.shared.post("/api/keywords/\(slug)/boost-priority") }) { reload += 1 }
                } label: { Label("提升优先级", systemImage: "hare.fill") }
                .buttonStyle(GhostButtonStyle())
            }
            .glass()

            let ad = e["adaptive"]
            if ad.exists {
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "自适应调度", icon: "dial.medium.fill")
                    KVRow(k: "当前间隔", v: "\(ad["currentInterval"].int) 分钟（×\(String(format: "%.2f", ad["factor"].num))）")
                    KVRow(k: "最近调整", v: ad["lastAdjustReason"].str("—"))
                    KVRow(k: "连续回落", v: "\(ad["consecutiveDeclines"].int)")
                    if !ad["reasons"].strings.isEmpty {
                        Flow { ForEach(ad["reasons"].strings, id: \.self) { Pill(text: $0, color: Theme.violet) } }
                    }
                    let pts = ad["history"].array.compactMap { h -> TimePoint? in
                        guard let d = h["timestamp"].date else { return nil }
                        return TimePoint(date: d, value: h["total"].num, series: "量")
                    }
                    if pts.count > 1 {
                        Chart(pts) { p in
                            LineMark(x: .value("时间", p.date), y: .value("量", p.value)).foregroundStyle(Theme.cyan)
                            PointMark(x: .value("时间", p.date), y: .value("量", p.value)).foregroundStyle(Theme.cyan)
                        }
                        .frame(height: 110)
                    }
                }
                .glass()
            }

            let pool = e["associationPool"].array
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "联想词池状态", icon: "circle.hexagongrid.fill", trailing: e["associationEnabled"].bool ? "已启用" : "未启用")
                if pool.isEmpty { Text("暂无联想词").font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(pool.enumerated()), id: \.offset) { _, t in
                    HStack {
                        Text(t["term"].str()).font(.subheadline)
                        Spacer()
                        Text("搜\(t["searchCount"].int)次 · \(t["lastResultCount"].int)/\(t["lastFilteredCount"].int)").font(.caption2).foregroundStyle(.secondary)
                        Text(Fmt.time(t["lastSearchedAt"])).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .glass()
        }
    }
}
