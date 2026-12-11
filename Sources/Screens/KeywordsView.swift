import SwiftUI

struct KwRoute: Hashable {
    let slug: String
    let name: String
}

struct KeywordsView: View {
    @EnvironmentObject var app: AppState
    @State private var path = NavigationPath()
    @State private var reload = 0
    @State private var showAdd = false
    @State private var editing: JSON?
    @State private var search = ""
    @State private var sort = "status"

    var body: some View {
        NavigationStack(path: $path) {
            RemotePage("关键词", reloadToken: reload, fetch: {
                try await API.shared.many(["kw": "/api/keywords", "sum": "/api/keywords/summaries"])
            }) { d, reloadNow in
                list(d, reloadNow)
            }
            .searchable(text: $search, prompt: "搜索关键词")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Picker("排序", selection: $sort) {
                            Text("按风险").tag("status")
                            Text("按数量").tag("count")
                            Text("按 P0").tag("p0")
                            Text("按名称").tag("name")
                        }
                    } label: { Image(systemName: "arrow.up.arrow.down.circle") }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { Haptics.tap(); showAdd = true } label: {
                        Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Theme.accentGradient)
                    }
                }
            }
            .navigationDestination(for: KwRoute.self) { r in
                KeywordDetailView(slug: r.slug, name: r.name)
            }
            .sheet(isPresented: $showAdd) {
                AddKeywordSheet { slug, name in
                    reload += 1
                    path.append(KwRoute(slug: slug, name: name))
                }
            }
            .sheet(item: Binding(get: { editing.map { IdentJSON(json: $0) } }, set: { editing = $0?.json })) { item in
                KeywordEditSheet(kw: item.json) { reload += 1 }
            }
        }
        .onChange(of: app.routeSlug) { s in openRoute(s) }
        .onAppear { openRoute(app.routeSlug) }
    }

    private func openRoute(_ s: String?) {
        guard let s = s, !s.isEmpty else { return }
        app.routeSlug = nil
        Task {
            var name = s
            if let list = try? await API.shared.get("/api/keywords") {
                name = list.array.first { $0["slug"].str() == s }?["name"].str(s) ?? s
            }
            path = NavigationPath()
            path.append(KwRoute(slug: s, name: name))
        }
    }

    @ViewBuilder
    private func list(_ d: JSON, _ reloadNow: @escaping () -> Void) -> some View {
        let sums = d["sum"]
        let all = d["kw"].array.filter { search.isEmpty || $0["name"].str().localizedCaseInsensitiveContains(search) }
        let items = all.sorted { a, b in
            switch sort {
            case "count": return a["stats"]["total"].num > b["stats"]["total"].num
            case "p0": return a["stats"]["p0"].num > b["stats"]["p0"].num
            case "name": return a["name"].str() < b["name"].str()
            default:
                let ra = rank(sums[a["slug"].str()]["status"].str()), rb = rank(sums[b["slug"].str()]["status"].str())
                if ra != rb { return ra > rb }
                return a["stats"]["total"].num > b["stats"]["total"].num
            }
        }
        if !d["kw"]["__error"].isNull {
            ErrorState(message: d["kw"]["__error"].str(), retry: reloadNow)
        } else if items.isEmpty {
            EmptyState(icon: "scope", title: search.isEmpty ? "还没有监测关键词" : "没有匹配的关键词", message: search.isEmpty ? "点击右上角 + 添加明星、品牌或话题，开启全网舆情雷达" : nil)
        } else {
            let running = items.filter { $0["schedule"]["enabled"].bool || $0["autoRefreshEnabled"].bool }.count
            HStack {
                Pill(text: "\(items.count) 个关键词", color: Theme.cyan, icon: "scope")
                Pill(text: "\(running) 引擎运行中", color: Theme.green, icon: "bolt.fill")
                Spacer()
            }
            ForEach(items, id: \.self) { kw in
                let slug = kw["slug"].str()
                KeywordCard(kw: kw, summary: sums[slug], onToggle: { enable in
                    toggle(kw, enable, reloadNow)
                })
                .onTapGesture {
                    Haptics.tap()
                    path.append(KwRoute(slug: slug, name: kw["name"].str()))
                }
                .contextMenu {
                    Button { editing = kw } label: { Label("编辑计划", systemImage: "slider.horizontal.3") }
                    Button { toggle(kw, !isOn(kw), reloadNow) } label: {
                        Label(isOn(kw) ? "暂停引擎" : "启动引擎", systemImage: isOn(kw) ? "pause.circle" : "play.circle")
                    }
                    Button {
                        perform("已开始刷新", { try await API.shared.post("/api/refresh/\(slug)", [:]) })
                    } label: { Label("立即刷新", systemImage: "arrow.clockwise") }
                    Divider()
                    Button(role: .destructive) {
                        perform("已删除", { try await API.shared.delete("/api/keywords/\(slug)") }, then: reloadNow)
                    } label: { Label("删除关键词", systemImage: "trash") }
                }
            }
        }
    }

    private func isOn(_ kw: JSON) -> Bool { kw["schedule"]["enabled"].bool || kw["autoRefreshEnabled"].bool }

    private func rank(_ s: String) -> Int {
        switch s { case "alert": return 3; case "warning", "watch": return 2; default: return 1 }
    }

    private func toggle(_ kw: JSON, _ enable: Bool, _ reloadNow: @escaping () -> Void) {
        Haptics.medium()
        let interval = kw["autoRefreshIntervalMin"].int > 0 ? kw["autoRefreshIntervalMin"].int : 60
        perform(enable ? "引擎已启动" : "引擎已暂停", {
            try await API.shared.post("/api/keywords/\(kw["slug"].str())/schedule", ["enabled": enable, "intervalMinutes": interval])
        }, then: reloadNow)
    }
}

struct IdentJSON: Identifiable {
    let id = UUID()
    let json: JSON
}

struct KeywordCard: View {
    let kw: JSON
    let summary: JSON
    let onToggle: (Bool) -> Void

    var body: some View {
        let st = kw["stats"]
        let sch = kw["schedule"]
        let on = sch["enabled"].bool || kw["autoRefreshEnabled"].bool
        let status = summary["status"].str("normal")
        let color = Theme.statusColor(status)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(kw["name"].str()).font(.system(size: 18, weight: .bold))
                        Text(summary["statusEmoji"].str())
                    }
                    Text(summary["statusText"].str("等待采集")).font(.caption.weight(.semibold)).foregroundStyle(color)
                }
                Spacer()
                Button { onToggle(!on) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: on ? "bolt.fill" : "pause.fill")
                        Text(on ? "运行中" : "已暂停")
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .foregroundStyle(on ? Theme.green : Color.secondary)
                    .background(Capsule().fill((on ? Theme.green : Color.gray).opacity(0.15)))
                }
                .buttonStyle(.plain)
            }
            if summary["summary"].exists {
                Text(summary["summary"].str()).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 14) {
                metric("今日结果", "\(st["total"].int)")
                metric("可信度", summary["confidence"].str("—") + (summary["confidenceScore"].exists ? " · \(summary["confidenceScore"].int)" : ""))
                metric("7日基线", summary["baseline"]["changePercent"].exists ? "\(summary["baseline"]["changePercent"].int >= 0 ? "+" : "")\(summary["baseline"]["changePercent"].int)%" : "—")
            }
            PriorityBar(p0: st["p0"].int, p1: st["p1"].int, p2: st["p2"].int, p3: st["p3"].int)
            HStack(spacing: 6) {
                Pill(text: "P0 \(st["p0"].int)", color: Theme.red, filled: st["p0"].int > 0)
                Pill(text: "P1 \(st["p1"].int)", color: Theme.amber)
                Pill(text: "P2 \(st["p2"].int)", color: Theme.cyan)
                Pill(text: "P3 \(st["p3"].int)", color: .gray)
                Spacer()
            }
            HStack(spacing: 6) {
                Image(systemName: "timer").font(.caption2)
                if on {
                    Text("每 \(sch["effectiveIntervalMinutes"].int) 分钟 · \(sch["intervalReason"].str())").lineLimit(1)
                    Spacer()
                    Text("下次 \(Fmt.time(sch["nextRunAt"]))")
                } else {
                    Text("上次运行 \(Fmt.time(sch["lastRunAt"].exists ? sch["lastRunAt"] : kw["autoRefreshLastRunAt"]))")
                    Spacer()
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if sch["lastError"].exists {
                Label(sch["lastError"].str(), systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Theme.amber).lineLimit(2)
            }
        }
        .glass(tint: status == "normal" ? nil : color)
    }

    private func metric(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(v).font(.system(size: 15, weight: .bold, design: .rounded))
            Text(t).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct AddKeywordSheet: View {
    @Environment(\.dismiss) var dismiss
    let onDone: (String, String) -> Void
    @State private var name = ""
    @State private var startEngine = true
    @State private var interval = 60.0
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("明星 / 品牌 / 话题（最多50字）", text: $name)
                } header: { Text("关键词名称") }
                Section {
                    Toggle("添加后启动自动采集引擎", isOn: $startEngine)
                    if startEngine {
                        VStack(alignment: .leading) {
                            Text("采集间隔：\(Int(interval)) 分钟")
                            Slider(value: $interval, in: 5...1440, step: 5)
                        }
                    }
                } footer: { Text("本机引擎会根据声量波动、P0 预警自动加速或退避。") }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle("添加关键词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "添加中…" : "添加") { add() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let r = try await API.shared.post("/api/keywords", ["name": name.trimmingCharacters(in: .whitespaces)])
                let slug = r["slug"].str()
                if startEngine, !slug.isEmpty {
                    try? await API.shared.post("/api/keywords/\(slug)/schedule", ["enabled": true, "intervalMinutes": Int(interval)])
                    try? await API.shared.post("/api/refresh/\(slug)", [:])
                }
                Haptics.success()
                Toast.show("已添加「\(r["name"].str(name))」")
                dismiss()
                onDone(slug, r["name"].str(name))
            } catch {
                Toast.error(error)
            }
        }
    }
}

struct KeywordEditSheet: View {
    @Environment(\.dismiss) var dismiss
    let kw: JSON
    let onDone: () -> Void
    @State private var enabled = false
    @State private var interval = 60.0
    @State private var assoc = false
    @State private var confirmDelete = false
    @State private var busy = false

    var slug: String { kw["slug"].str() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("自动采集引擎", isOn: $enabled)
                    VStack(alignment: .leading) {
                        Text("基础间隔：\(Int(interval)) 分钟")
                        Slider(value: $interval, in: 5...1440, step: 5)
                    }
                    Toggle("联想词扩展搜索", isOn: $assoc)
                } header: { Text("采集计划") } footer: {
                    Text("当前实际间隔 \(kw["schedule"]["effectiveIntervalMinutes"].int) 分钟（\(kw["schedule"]["intervalReason"].str("—"))）")
                }
                Section {
                    KVRow(k: "添加时间", v: Fmt.time(kw["addedAt"]))
                    KVRow(k: "上次成功", v: Fmt.time(kw["autoRefreshLastSuccessAt"]))
                    KVRow(k: "连续失败", v: "\(kw["autoRefreshConsecutiveFailures"].int)")
                    KVRow(k: "上次结果数", v: "\(kw["autoRefreshLastResultCount"].int)")
                }
                Section {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("删除关键词及其全部数据", systemImage: "trash") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle(kw["name"].str())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(busy) }
            }
            .confirmationDialog("确定删除「\(kw["name"].str())」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    perform("已删除", { try await API.shared.delete("/api/keywords/\(slug)") }) {
                        dismiss(); onDone()
                    }
                }
            }
            .onAppear {
                enabled = kw["autoRefreshEnabled"].bool
                interval = Double(max(5, kw["autoRefreshIntervalMin"].int > 0 ? kw["autoRefreshIntervalMin"].int : 60))
                assoc = kw["associationEnabled"].bool
            }
        }
    }

    private func save() {
        busy = true
        perform("已保存", {
            try await API.shared.post("/api/keywords/\(slug)/schedule", ["enabled": enabled, "intervalMinutes": Int(interval), "associationEnabled": assoc])
        }) {
            busy = false
            dismiss()
            onDone()
        }
    }
}
