import SwiftUI

@MainActor
final class RefreshMonitor: ObservableObject {
    @Published var running = false
    @Published var status: JSON?
    @Published var finished: JSON?
    @Published var error: String?
    @Published var custom = false
    private var pollTask: Task<Void, Never>?
    var onDone: (() -> Void)?

    func attach(slug: String) {
        guard !running else { return }
        Task {
            if let s = try? await API.shared.get("/api/refresh-status/\(slug)", ["since": "999999"]), s["refreshing"].bool {
                custom = false
                running = true
                status = s
                poll(slug: slug)
            }
        }
    }

    func start(slug: String, body: [String: Any], custom: Bool) async {
        error = nil
        finished = nil
        do {
            let path = custom ? "/api/custom-search/\(slug)" : "/api/refresh/\(slug)"
            try await API.shared.post(path, body)
            self.custom = custom
            running = true
            status = nil
            Haptics.medium()
            poll(slug: slug)
        } catch {
            self.error = error.localizedDescription
            Toast.error(error)
        }
    }

    func poll(slug: String) {
        pollTask?.cancel()
        pollTask = Task {
            var misses = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                let path = custom ? "/api/custom-search-status/\(slug)" : "/api/refresh-status/\(slug)"
                do {
                    let s = try await API.shared.get(path, ["since": "999999"])
                    misses = 0
                    withAnimation { status = s }
                    if !s["refreshing"].bool {
                        running = false
                        if s["error"].exists {
                            error = s["error"].str()
                            Haptics.error()
                        } else if s["done"].bool {
                            finished = s["finalResult"]
                            Haptics.success()
                            Toast.show("采集完成：\(s["finalResult"]["count"].int) 条")
                        }
                        onDone?()
                        break
                    }
                } catch {
                    misses += 1
                    if misses > 5 { running = false; self.error = error.localizedDescription; break }
                }
            }
        }
    }

    func stop() { pollTask?.cancel() }
}

struct KeywordDetailView: View {
    let slug: String
    let name: String
    @EnvironmentObject var app: AppState
    @State private var tab = "results"
    @State private var reloadKey = 0
    @State private var showRefresh = false
    @State private var liveOn = false
    @State private var lastLive: String?
    @StateObject private var monitor = RefreshMonitor()
    @State private var sse = SSEClient()

    private let tabs: [(String, String)] = [
        ("results", "结果"), ("trends", "趋势"), ("analysis", "研判"), ("events", "事件"),
        ("assoc", "联想"), ("entity", "实体"), ("history", "历史"), ("engine", "引擎")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SummaryHeader(slug: slug, reloadKey: reloadKey, liveOn: liveOn, lastLive: lastLive)
                    .padding(.horizontal, 16)
                if monitor.running || monitor.finished != nil || monitor.error != nil {
                    RefreshProgressCard(monitor: monitor).padding(.horizontal, 16)
                }
                ChipPicker(items: tabs, selection: $tab)
                Group {
                    switch tab {
                    case "results": ResultsSection(slug: slug, reloadKey: reloadKey)
                    case "trends": TrendsSection(slug: slug, reloadKey: reloadKey)
                    case "analysis": AnalysisSection(slug: slug, reloadKey: reloadKey)
                    case "events": EventsSection(slug: slug, reloadKey: reloadKey)
                    case "assoc": AssociationSection(slug: slug, reloadKey: reloadKey)
                    case "entity": EntitySection(slug: slug, reloadKey: reloadKey)
                    case "history": HistorySection(slug: slug, reloadKey: reloadKey)
                    default: EngineSection(slug: slug, reloadKey: reloadKey)
                    }
                }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
            .padding(.vertical, 10)
        }
        .refreshable { Haptics.tap(); reloadKey += 1 }
        .background(RadarBackground())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { Haptics.tap(); showRefresh = true } label: {
                    if monitor.running {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill").font(.title3).foregroundStyle(Theme.accentGradient)
                    }
                }
            }
        }
        .sheet(isPresented: $showRefresh) {
            RefreshSheet(name: name) { body, custom in
                Task { await monitor.start(slug: slug, body: body, custom: custom) }
            }
        }
        .onAppear {
            monitor.onDone = { reloadKey += 1 }
            monitor.attach(slug: slug)
            Task { _ = try? await API.shared.post("/api/keywords/\(slug)/boost-priority") }
            sse.onState = { ok in liveOn = ok }
            sse.start(path: "/api/sse/keywords/\(slug)") { type, data in
                switch type {
                case "search-complete":
                    lastLive = "新一轮采集完成：\(data["total"].int) 条" + (data["hasP0"].bool ? " · 含P0" : "")
                    Haptics.success()
                    reloadKey += 1
                case "engine-status":
                    lastLive = data["running"].bool ? "引擎运行 · 间隔 \(data["effectiveInterval"].int) 分钟（\(data["intervalReason"].str())）" : "引擎已暂停"
                case "alert":
                    lastLive = "⚠️ 出现 \(data["count"].int) 条 \(data["level"].str("P0")) ：\(data["topResult"].str())"
                    Haptics.warning()
                case "connected":
                    liveOn = true
                default: break
                }
            }
            Task { _ = try? await API.shared.post("/api/keywords/\(slug)/user-signal", ["type": "attention"]) }
        }
        .onDisappear {
            sse.stop()
            monitor.stop()
        }
    }
}

struct SummaryHeader: View {
    let slug: String
    let reloadKey: Int
    let liveOn: Bool
    let lastLive: String?

    var body: some View {
        RemoteSection(key: "sum-\(slug)-\(reloadKey)", fetch: {
            try await API.shared.get("/api/keywords/\(slug)/summary")
        }) { s, _ in
            let status = s["status"].str("normal")
            let color = Theme.statusColor(status)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(s["statusEmoji"].str())
                    Text(s["statusText"].str("—")).font(.headline).foregroundStyle(color)
                    Spacer()
                    HStack(spacing: 4) {
                        StatusDot(color: liveOn ? Theme.green : .gray, pulse: liveOn)
                        Text(liveOn ? "实时" : "离线").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(s["summary"].str()).font(.subheadline)
                if let l = lastLive {
                    Label(l, systemImage: "bolt.fill").font(.caption).foregroundStyle(Theme.cyan)
                }
                HStack(spacing: 6) {
                    Pill(text: "综合可信 \(s["confidence"].str("—")) \(s["confidenceScore"].int)", color: Theme.violet)
                    Pill(text: "风险 \(s["riskConfidence"].str("—"))", color: Theme.red)
                    Pill(text: "数据 \(s["dataConfidence"].str("—"))", color: Theme.cyan)
                }
                SentimentBar(pos: s["sentiment"]["positive"].num, neu: s["sentiment"]["neutral"].num, neg: s["sentiment"]["negative"].num)
                HStack {
                    Text("正面 \(s["sentiment"]["positive"].int)").foregroundStyle(Theme.green)
                    Text("中性 \(s["sentiment"]["neutral"].int)").foregroundStyle(.secondary)
                    Text("负面 \(s["sentiment"]["negative"].int)").foregroundStyle(Theme.red)
                    Spacer()
                    Text("7日均 \(s["baseline"]["avg7d"].int) · \(s["baseline"]["changePercent"].int >= 0 ? "+" : "")\(s["baseline"]["changePercent"].int)%")
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
                if !s["reasons"].strings.isEmpty {
                    Flow { ForEach(s["reasons"].strings, id: \.self) { Pill(text: $0, color: color) } }
                }
            }
            .glass(tint: status == "normal" ? Theme.cyan : color)
        }
    }
}

struct RefreshProgressCard: View {
    @ObservedObject var monitor: RefreshMonitor

    var body: some View {
        let s = monitor.status ?? .null
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if monitor.running {
                    ProgressView().tint(Theme.cyan)
                    Text(monitor.custom ? "自定义搜索中…" : "全网采集中…").font(.subheadline.weight(.semibold))
                } else if let e = monitor.error {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.red)
                    Text(e).font(.subheadline).lineLimit(2)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
                    Text("采集完成 · \(monitor.finished?["count"].int ?? 0) 条").font(.subheadline.weight(.semibold))
                }
                Spacer()
                if !monitor.running {
                    Button { withAnimation { monitor.finished = nil; monitor.error = nil } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            if monitor.running {
                let total = max(1, s["totalChannels"].int)
                let done = s["completedChannels"].array.count
                ProgressView(value: Double(done), total: Double(total)).tint(Theme.cyan)
                HStack {
                    Text("渠道 \(done)/\(s["totalChannels"].int)")
                    if s["currentChannel"].exists { Text("· 当前 \(s["currentChannel"].str())") }
                    Spacer()
                    Text("已获 \(s["totalCount"].int) 条 · \(Fmt.duration(ms: s["elapsedMs"].num))")
                }
                .font(.caption2).foregroundStyle(.secondary)
                if !s["completedChannels"].strings.isEmpty {
                    Flow { ForEach(s["completedChannels"].strings, id: \.self) { Pill(text: $0, color: Theme.green, icon: "checkmark") } }
                }
            }
            if let f = monitor.finished {
                let cs = f["channelStatus"].object
                if !cs.isEmpty {
                    Flow {
                        ForEach(cs.keys.sorted(), id: \.self) { k in
                            let v = cs[k] ?? .null
                            Pill(text: "\(Channels.name(k)) \(v["count"].int)", color: v["error"].exists ? Theme.red : Theme.green)
                        }
                    }
                }
            }
        }
        .glass(tint: monitor.error != nil ? Theme.red : Theme.cyan)
    }
}

struct RefreshSheet: View {
    @Environment(\.dismiss) var dismiss
    let name: String
    let onStart: ([String: Any], Bool) -> Void
    @State private var mode = 0
    @State private var date = Date()
    @State private var start = Date().addingTimeInterval(-86400 * 3)
    @State private var end = Date()
    @State private var channels: Set<String> = []
    @State private var override = ""
    @State private var duration = 0.0
    @State private var custom = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("时间范围", selection: $mode) {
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
                } header: { Text("采集范围") }
                Section {
                    ForEach(Channels.all, id: \.self) { c in
                        Button {
                            Haptics.select()
                            if channels.contains(c) { channels.remove(c) } else { channels.insert(c) }
                        } label: {
                            HStack {
                                Image(systemName: Theme.platformIcon(c)).foregroundStyle(Theme.cyan).frame(width: 24)
                                Text(Channels.name(c)).foregroundStyle(Color.primary)
                                Spacer()
                                if channels.contains(c) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green) }
                            }
                        }
                    }
                } header: { Text("渠道（不选 = 全部已启用渠道）") }
                Section {
                    TextField("替换搜索词（可选）", text: $override)
                    VStack(alignment: .leading) {
                        Text(duration == 0 ? "单渠道时长：默认" : "单渠道时长：\(Int(duration)) 秒")
                        Slider(value: $duration, in: 0...120, step: 5)
                    }
                    Toggle("自定义搜索模式（独立任务）", isOn: $custom)
                } header: { Text("高级") } footer: {
                    Text("普通刷新会写入关键词数据；自定义搜索模式使用 /api/custom-search 独立任务。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle("刷新「\(name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始采集") {
                        var b: [String: Any] = [:]
                        if mode == 1 { b["date"] = Fmt.day(date) }
                        if mode == 2 { b["startDate"] = Fmt.day(min(start, end)); b["endDate"] = Fmt.day(max(start, end)) }
                        if !channels.isEmpty { b["channels"] = Array(channels) }
                        let o = override.trimmingCharacters(in: .whitespaces)
                        if !o.isEmpty { b["searchTermOverride"] = o }
                        if duration > 0 { b["searchDurationSec"] = Int(duration) }
                        onStart(b, custom)
                        dismiss()
                    }
                }
            }
        }
    }
}
