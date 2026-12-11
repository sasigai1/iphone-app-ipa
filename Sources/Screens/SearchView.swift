import SwiftUI
import Charts

struct SearchHubView: View {
    @State private var mode = "search"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Picker("", selection: $mode) {
                    Text("全网搜索").tag("search")
                    Text("多词对比").tag("compare")
                }
                .pickerStyle(.segmented)
                if mode == "search" { CustomSearchPanel() } else { ComparePanel() }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(RadarBackground())
        .navigationTitle(mode == "search" ? "全网搜索" : "多词对比")
    }
}

@MainActor
final class CustomSearchModel: ObservableObject {
    @Published var running = false
    @Published var status: JSON = .null
    @Published var results: [JSON] = []
    @Published var finalResult: JSON = .null
    @Published var error: String?
    private var task: Task<Void, Never>?

    func start(body: [String: Any]) {
        task?.cancel()
        error = nil
        results = []
        finalResult = .null
        status = .null
        running = true
        task = Task {
            do {
                let r = try await API.shared.post("/api/custom-search", body)
                let slug = r["slug"].str()
                guard !slug.isEmpty else { throw APIError(status: 0, message: "服务器未返回任务ID") }
                var since = 0
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    let s = try await API.shared.get("/api/custom-search-status", ["slug": slug, "since": "\(since)"])
                    let new = s["newResults"].array
                    if !new.isEmpty {
                        withAnimation { results.append(contentsOf: new) }
                        since += new.count
                    }
                    status = s
                    if !s["refreshing"].bool {
                        if s["error"].exists { error = s["error"].str(); Haptics.error() }
                        if s["done"].bool {
                            finalResult = s["finalResult"]
                            let all = s["finalResult"]["results"].array
                            if !all.isEmpty { results = all }
                            Haptics.success()
                        }
                        break
                    }
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
                Haptics.error()
            }
            running = false
        }
    }

    func cancel() { task?.cancel(); running = false }
}

struct CustomSearchPanel: View {
    @StateObject private var model = CustomSearchModel()
    @State private var keyword = ""
    @State private var mode = 0
    @State private var date = Date()
    @State private var start = Date().addingTimeInterval(-86400 * 3)
    @State private var end = Date()
    @State private var channels: Set<String> = []
    @State private var showChannels = false
    @State private var platform = "全部"
    @State private var sentiment = "全部"
    @State private var sort = "priority"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.cyan)
                TextField("输入任意词条，全网实时搜索", text: $keyword)
                    .submitLabel(.search)
                    .onSubmit { go() }
                if model.running {
                    Button { model.cancel() } label: { Image(systemName: "stop.circle.fill").foregroundStyle(Theme.red) }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.cardStroke))

            VStack(alignment: .leading, spacing: 10) {
                Picker("时间", selection: $mode) {
                    Text("最新").tag(0)
                    Text("指定日期").tag(1)
                    Text("日期区间").tag(2)
                }
                .pickerStyle(.segmented)
                if mode == 1 { DatePicker("日期", selection: $date, displayedComponents: .date) }
                if mode == 2 {
                    DatePicker("开始", selection: $start, displayedComponents: .date)
                    DatePicker("结束", selection: $end, displayedComponents: .date)
                }
                DisclosureGroup(isExpanded: $showChannels) {
                    Flow {
                        ForEach(Channels.all, id: \.self) { c in
                            Button {
                                Haptics.select()
                                if channels.contains(c) { channels.remove(c) } else { channels.insert(c) }
                            } label: {
                                Pill(text: Channels.name(c), color: channels.contains(c) ? Theme.cyan : .gray, icon: Theme.platformIcon(c), filled: channels.contains(c))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(channels.isEmpty ? "渠道：全部已启用" : "渠道：已选 \(channels.count) 个").font(.subheadline)
                }
                Button { go() } label: {
                    HStack {
                        if model.running { ProgressView().tint(.white) }
                        Text(model.running ? "搜索中…" : "开始搜索")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty || model.running)
            }
            .glass()

            if model.running || model.status.exists {
                progress
            }
            if let e = model.error {
                ErrorState(message: e)
            }
            if !model.results.isEmpty {
                resultsList
            } else if !model.running && model.finalResult.exists {
                EmptyState(icon: "doc.text.magnifyingglass", title: "没有找到相关内容", message: "换个说法，或调整日期 / 渠道")
            } else if !model.running && !model.status.exists {
                EmptyState(icon: "globe.asia.australia", title: "全网实时搜索", message: "覆盖微博、知乎、小红书、抖音、B站、贴吧、头条、公众号等平台，结果不会写入关键词库")
            }
        }
    }

    private var progress: some View {
        let s = model.status
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.running ? "正在采集" : "采集完成").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(model.results.count) 条 · \(Fmt.duration(ms: s["elapsedMs"].num))").font(.caption).foregroundStyle(.secondary)
            }
            if model.running {
                ProgressView(value: Double(s["completedChannels"].array.count), total: Double(max(1, s["totalChannels"].int))).tint(Theme.cyan)
            }
            let cs = (model.finalResult["channelStatus"].exists ? model.finalResult["channelStatus"] : s["channelStatus"]).object
            if !cs.isEmpty {
                Flow {
                    ForEach(cs.keys.sorted(), id: \.self) { k in
                        let v = cs[k] ?? .null
                        Pill(text: "\(Channels.name(k)) \(v["count"].int)", color: v["error"].exists ? Theme.red : Theme.green)
                    }
                }
            }
        }
        .glass()
    }

    private var resultsList: some View {
        let plats = Array(Set(model.results.map { $0["platform"].str("未知") })).sorted()
        let list = model.results.filter { r in keep(r) }.sorted { a, b in
            switch sort {
            case "engagement": return engagement(a) > engagement(b)
            case "time": return (resultTime(a) ?? .distantPast) > (resultTime(b) ?? .distantPast)
            default:
                let pa = a["priority"].str("P2"), pb = b["priority"].str("P2")
                return pa == pb ? engagement(a) > engagement(b) : pa < pb
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu { ForEach(["全部"] + plats, id: \.self) { p in Button(p) { platform = p } } } label: { Pill(text: platform, color: Theme.cyan, icon: "square.stack.3d.up") }
                Menu { ForEach(["全部", "正面", "中性", "负面"], id: \.self) { p in Button(p) { sentiment = p } } } label: { Pill(text: sentiment, color: Theme.violet, icon: "face.smiling") }
                Menu {
                    Button("优先级") { sort = "priority" }
                    Button("互动量") { sort = "engagement" }
                    Button("最新") { sort = "time" }
                } label: { Pill(text: "排序", color: Theme.amber, icon: "arrow.up.arrow.down") }
                Spacer()
                Text("\(list.count) 条").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(list.prefix(200).enumerated()), id: \.offset) { _, r in
                SearchResultRow(r: r)
            }
        }
    }

    private func keep(_ r: JSON) -> Bool {
        if platform != "全部" && r["platform"].str("未知") != platform { return false }
        let s = r["sentiment"].str()
        switch sentiment {
        case "负面": return s.contains("负")
        case "正面": return s.contains("正")
        case "中性": return !s.contains("正") && !s.contains("负")
        default: return true
        }
    }

    private func go() {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, !model.running else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        var b: [String: Any] = ["keyword": k]
        if mode == 1 { b["date"] = Fmt.day(date) }
        if mode == 2 { b["startDate"] = Fmt.day(min(start, end)); b["endDate"] = Fmt.day(max(start, end)) }
        if !channels.isEmpty { b["channels"] = Array(channels) }
        Haptics.medium()
        model.start(body: b)
    }
}

/// 搜索结果（无关键词上下文，仅浏览）
struct SearchResultRow: View {
    let r: JSON
    var body: some View {
        let pri = r["priority"].str("P2")
        let sent = r["sentiment"].str("中性")
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: Theme.platformIcon(r["platform"].str())).font(.caption).foregroundStyle(Theme.cyan)
                Text(r["platform"].str("未知")).font(.caption.weight(.semibold))
                Pill(text: pri, color: Theme.priorityColor(pri), filled: pri == "P0")
                Pill(text: sent, color: Theme.sentimentColor(sent))
                Spacer()
                Text(Fmt.relative(resultTime(r))).font(.caption2).foregroundStyle(.secondary)
            }
            if r["title"].exists { Text(r["title"].str()).font(.subheadline.weight(.semibold)).lineLimit(2) }
            if r["content"].exists && r["content"].str() != r["title"].str() {
                Text(r["content"].str()).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 12) {
                if r["author"].exists { Text(r["author"].str()).lineLimit(1) }
                Label(Fmt.number(r["likes"]), systemImage: "heart")
                Label(Fmt.number(r["comments"]), systemImage: "bubble.right")
                Label(Fmt.number(r["shares"]), systemImage: "arrowshape.turn.up.right")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .glass(padding: 12, radius: 16, tint: pri == "P0" ? Theme.red : nil)
        .contentShape(Rectangle())
        .onTapGesture { if r["url"].exists { Presenter.open(r["url"].str()) } }
        .contextMenu {
            Button { Presenter.open(r["url"].str()) } label: { Label("打开原文", systemImage: "safari") }
            Button { UIPasteboard.general.string = r["url"].str(); Toast.show("已复制") } label: { Label("复制链接", systemImage: "doc.on.doc") }
            Button {
                perform("已加入内容追踪", {
                    try await API.shared.post("/api/tracking/content", ["url": r["url"].str(), "platform": r["platform"].str(), "postId": r["id"].str(), "title": r["title"].str(r["content"].str()), "author": r["author"].str()])
                })
            } label: { Label("加入内容追踪", systemImage: "scope") }
        }
    }
}

struct ComparePanel: View {
    @State private var keywords: [JSON] = []
    @State private var selected: [String] = []
    @State private var range = 7.0
    @State private var data: JSON?
    @State private var loading = false
    @State private var metric = "total"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "选择对比对象（最多5个）", icon: "checklist")
                if keywords.isEmpty { ProgressView() }
                Flow {
                    ForEach(keywords, id: \.self) { k in
                        let s = k["slug"].str()
                        let on = selected.contains(s)
                        Button {
                            Haptics.select()
                            if on { selected.removeAll { $0 == s } } else if selected.count < 5 { selected.append(s) }
                        } label: { Pill(text: k["name"].str(), color: on ? Theme.violet : .gray, icon: on ? "checkmark" : nil, filled: on) }
                        .buttonStyle(.plain)
                    }
                }
                VStack(alignment: .leading) {
                    Text("时间范围：近 \(Int(range)) 天").font(.subheadline)
                    Slider(value: $range, in: 1...30, step: 1)
                }
                Button { Task { await load() } } label: {
                    HStack { if loading { ProgressView().tint(.white) }; Text("开始对比") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(selected.isEmpty || loading)
            }
            .glass()
            if let d = data { result(d) }
        }
        .task {
            if keywords.isEmpty, let k = try? await API.shared.get("/api/keywords") {
                keywords = k.array
                if selected.isEmpty { selected = Array(k.array.prefix(2).map { $0["slug"].str() }) }
            }
        }
    }

    private func color(_ d: JSON, _ slug: String, _ idx: Int) -> Color {
        let c = d["keywords"].array.first { $0["slug"].str() == slug }?["color"].str() ?? ""
        return Theme.hex(c) ?? Theme.color(for: idx)
    }

    @ViewBuilder
    private func result(_ d: JSON) -> some View {
        let kws = d["keywords"].array
        let names = Dictionary(kws.map { ($0["slug"].str(), $0["name"].str()) }, uniquingKeysWith: { a, _ in a })
        let dates = d["daily"].object.keys.sorted()
        let pts: [TimePoint] = dates.flatMap { day -> [TimePoint] in
            guard let dt = DateParse.parse(day) else { return [] }
            return kws.map { k in
                let v = d["daily"][day][k["slug"].str()]
                let value: Double = metric == "engagement" ? v["engagement"].num : metric == "negative" ? v["negative"].num : v["total"].num
                return TimePoint(date: dt, value: value, series: k["name"].str())
            }
        }
        let domain = kws.map { $0["name"].str() }
        let rangeColors = kws.enumerated().map { color(d, $0.element["slug"].str(), $0.offset) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "每日趋势", icon: "chart.line.uptrend.xyaxis")
                Picker("", selection: $metric) {
                    Text("声量").tag("total")
                    Text("互动").tag("engagement")
                    Text("负面").tag("negative")
                }
                .pickerStyle(.segmented).frame(width: 170)
            }
            Chart(pts) { p in
                LineMark(x: .value("日期", p.date, unit: .day), y: .value("值", p.value))
                    .foregroundStyle(by: .value("关键词", p.series))
                    .interpolationMethod(.catmullRom)
                PointMark(x: .value("日期", p.date, unit: .day), y: .value("值", p.value))
                    .foregroundStyle(by: .value("关键词", p.series))
                    .symbolSize(18)
            }
            .chartForegroundStyleScale(domain: domain, range: rangeColors)
            .frame(height: 200)
        }
        .glass()

        let sov = d["shareOfVoice"].object
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "声量份额", icon: "chart.pie.fill")
            ForEach(Array(kws.enumerated()), id: \.offset) { idx, k in
                let s = k["slug"].str()
                let v = sov[s]?.num ?? 0
                HStack {
                    Circle().fill(color(d, s, idx)).frame(width: 10, height: 10)
                    Text(names[s] ?? s).font(.subheadline).frame(width: 80, alignment: .leading)
                    ProgressView(value: min(100, v), total: 100).tint(color(d, s, idx))
                    Text("\(Int(v))%").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
        }
        .glass()

        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "综合指标", icon: "tablecells")
            ForEach(Array(kws.enumerated()), id: \.offset) { idx, k in
                let s = k["slug"].str()
                let m = d["summary"][s]
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle().fill(color(d, s, idx)).frame(width: 10, height: 10)
                        Text(names[s] ?? s).font(.subheadline.weight(.bold))
                        Spacer()
                        Pill(text: "竞争力 \(m["competitiveIndex"].int)", color: color(d, s, idx))
                    }
                    HStack {
                        KVMini("总声量", Fmt.number(m["totalVolume"]))
                        KVMini("日均", Fmt.number(m["avgDaily"]))
                        KVMini("总互动", Fmt.number(m["totalEngagement"]))
                        KVMini("正面率", "\(m["avgPositiveRate"].int)%")
                        KVMini("负面率", "\(m["avgNegativeRate"].int)%")
                    }
                    HStack {
                        KVMini("趋势", "\(m["volumeTrend"].int)%")
                        KVMini("平台覆盖", "\(m["platformCoverage"].int)")
                        KVMini("稳定性", "\(m["stability"].int)")
                    }
                }
                if idx < kws.count - 1 { Divider().opacity(0.3) }
            }
        }
        .glass()
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let r = try await API.shared.get("/api/compare", ["slugs": selected.joined(separator: ","), "range": "\(Int(range))"])
            withAnimation { data = r }
            Haptics.success()
        } catch { Toast.error(error) }
    }
}
