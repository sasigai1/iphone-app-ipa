import SwiftUI

let workflowStates: [(String, String, String)] = [
    ("new", "新预警", "sparkle"), ("verified", "已核实", "checkmark.shield"),
    ("responded", "已响应", "bubble.left.and.exclamationmark.bubble.right"),
    ("monitoring", "观察中", "eye"), ("closed", "已关闭", "xmark.seal")
]

func workflowLabel(_ s: String) -> String { workflowStates.first { $0.0 == s }?.1 ?? s }

struct AlertsView: View {
    @EnvironmentObject var app: AppState
    @State private var reload = 0
    @State private var filter = "all"
    @State private var confirmClear = false
    @State private var noteTarget: (JSON, String)?
    @State private var showNote = false

    var body: some View {
        RemotePage("预警", reloadToken: reload, fetch: {
            try await API.shared.many(["list": "/api/alerts/pending", "stats": "/api/alerts/workflow-stats", "th": "/api/learning/alert-thresholds"])
        }) { d, reloadNow in
            content(d, reloadNow)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { Task { let n = await AlertChecker.check(notify: false); Toast.show(n > 0 ? "发现 \(n) 条新预警" : "没有新预警"); reload += 1 } } label: {
                        Label("立即检查", systemImage: "arrow.clockwise")
                    }
                    Button(role: .destructive) { confirmClear = true } label: { Label("清空全部预警", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("清空所有待处理预警？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                perform("已清空", { try await API.shared.post("/api/alerts/clear") }) {
                    reload += 1
                    app.pendingAlertCount = 0
                }
            }
        }
        .textPrompt("备注（可选）", isPresented: $showNote, message: noteTarget.map { "将状态改为「\(workflowLabel($0.1))」" } ?? "", placeholder: "处理说明") { note in
            if let t = noteTarget { setWorkflow(t.0, t.1, note) }
        }
    }

    @ViewBuilder
    private func content(_ d: JSON, _ reloadNow: @escaping () -> Void) -> some View {
        let all = d["list"].array
        let list = filter == "all" ? all : all.filter { $0["workflowStatus"].str("new") == filter }
        let stats = d["stats"]["stats"]
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("all", "全部", all.count, Theme.cyan)
                ForEach(workflowStates, id: \.0) { s in
                    chip(s.0, s.1, stats[s.0]["count"].int, Theme.statusColor(s.0 == "new" ? "alert" : s.0 == "closed" ? "ok" : "warning"))
                }
            }
        }
        if d["th"]["hasEnoughData"].bool {
            let a = d["th"]["adaptive"]
            Label("自适应阈值：\(a["alertThresholdAdjust"].int >= 0 ? "+" : "")\(a["alertThresholdAdjust"].int)（基于 \(a["basedOn"].int) 次操作 · 忽略 \(a["ackRatio"].int)% · 置顶 \(a["pinRatio"].int)%）", systemImage: "brain")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !d["list"]["__error"].isNull {
            ErrorState(message: d["list"]["__error"].str(), retry: reloadNow)
        } else if list.isEmpty {
            EmptyState(icon: "checkmark.shield", title: "一切安好", message: "当前没有待处理预警。发现 P0 或高风险舆情时会第一时间通知你。")
        } else {
            ForEach(list, id: \.self) { a in
                AlertCard(a: a,
                          onAction: { action, minutes in act(a, action, minutes, reloadNow) },
                          onWorkflow: { st in noteTarget = (a, st); showNote = true })
            }
        }
    }

    private func chip(_ key: String, _ title: String, _ n: Int, _ c: Color) -> some View {
        let on = filter == key
        return Button {
            Haptics.select()
            withAnimation { filter = key }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Text("\(n)").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(c.opacity(0.25)))
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(on ? AnyShapeStyle(c.opacity(0.3)) : AnyShapeStyle(.ultraThinMaterial)))
            .overlay(Capsule().stroke(on ? c : Theme.cardStroke))
        }
        .buttonStyle(.plain)
    }

    private func act(_ a: JSON, _ action: String, _ minutes: Int, _ reloadNow: @escaping () -> Void) {
        Haptics.medium()
        var body: [String: Any] = ["action": action, "alertKey": a["alertKey"].str(), "slug": a["slug"].str(),
                                   "confidence": a["confidence"].str(), "status": a["status"].str(), "confidenceScore": a["confidenceScore"].num]
        if action == "snooze" { body["minutes"] = minutes }
        let msg = action == "ack" ? "已标记处理" : action == "pin" ? "已置顶并加速采集" : "已延后 \(minutes) 分钟"
        perform(msg, { try await API.shared.post("/api/alerts/action", body) }) {
            reloadNow()
            Task { await app.refreshAlertCount() }
        }
    }

    private func setWorkflow(_ a: JSON, _ status: String, _ note: String) {
        perform("状态已更新为「\(workflowLabel(status))」", {
            try await API.shared.post("/api/alerts/workflow", ["alertKey": a["alertKey"].str(), "slug": a["slug"].str(), "status": status, "note": note])
        }) { reload += 1 }
    }
}

struct AlertCard: View {
    @EnvironmentObject var app: AppState
    let a: JSON
    let onAction: (String, Int) -> Void
    let onWorkflow: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let p0 = a["priority"]["P0"].int
        let color = p0 > 0 ? Theme.red : Theme.statusColor(a["status"].str())
        let wf = a["workflowStatus"].str("new")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                StatusDot(color: color, pulse: p0 > 0 && wf == "new")
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(a["name"].str(a["slug"].str())).font(.headline)
                        if a["pinned"].bool { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.amber) }
                        if a["mergedCount"].int > 1 { Pill(text: "合并 \(a["mergedCount"].int)", color: .gray) }
                    }
                    Text(a["statusText"].str()).font(.caption.weight(.semibold)).foregroundStyle(color)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Fmt.time(a["createdAt"])).font(.caption2).foregroundStyle(.secondary)
                    Menu {
                        ForEach(workflowStates, id: \.0) { s in
                            Button { onWorkflow(s.0) } label: { Label(s.1, systemImage: s.0 == wf ? "checkmark" : s.2) }
                        }
                    } label: { Pill(text: workflowLabel(wf), color: Theme.violet, icon: "arrow.triangle.branch") }
                }
            }
            Text(a["summary"].str()).font(.subheadline)
            HStack(spacing: 6) {
                Pill(text: "P0 \(p0)", color: Theme.red, filled: p0 > 0)
                Pill(text: "P1 \(a["priority"]["P1"].int)", color: Theme.amber)
                Pill(text: "可信 \(a["confidence"].str("—"))", color: Theme.violet)
                Pill(text: "风险 \(a["riskConfidence"].str("—"))", color: Theme.red)
                Spacer()
            }
            if !a["reasons"].strings.isEmpty {
                Flow { ForEach(a["reasons"].strings, id: \.self) { Pill(text: $0, color: color, icon: "exclamationmark") } }
            }
            if expanded {
                if !a["hotTopics"].array.isEmpty {
                    Text("热门话题").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                    Flow { ForEach(a["hotTopics"].strings, id: \.self) { Pill(text: $0, color: Theme.pink) } }
                }
                if !a["actionHints"].strings.isEmpty {
                    ForEach(a["actionHints"].strings, id: \.self) { Label($0, systemImage: "hand.point.right").font(.caption) }
                }
                if !a["confidenceReasons"].strings.isEmpty {
                    Text("可信度依据：" + a["confidenceReasons"].strings.joined(separator: "、")).font(.caption2).foregroundStyle(.secondary)
                }
                SentimentBar(pos: a["sentiment"]["positive"].num, neu: a["sentiment"]["neutral"].num, neg: a["sentiment"]["negative"].num)
                if a["baseline"].exists {
                    Text("7日均值 \(a["baseline"]["avg7d"].int) · 变化 \(a["baseline"]["changePercent"].int)% · \(a["baseline"]["trend"].str())").font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(Array(a["workflowHistory"].array.enumerated()), id: \.offset) { _, h in
                    Text("\(Fmt.time(h["at"])) \(workflowLabel(h["from"].str())) → \(workflowLabel(h["to"].str()))\(h["note"].exists ? "：" + h["note"].str() : "")")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button { onAction("ack", 0) } label: { Label("已处理", systemImage: "checkmark") }
                    .buttonStyle(GhostButtonStyle(color: Theme.green))
                Menu {
                    Button("30 分钟") { onAction("snooze", 30) }
                    Button("1 小时") { onAction("snooze", 60) }
                    Button("4 小时") { onAction("snooze", 240) }
                    Button("明天") { onAction("snooze", 1440) }
                } label: {
                    Label("稍后", systemImage: "clock").font(.system(size: 13, weight: .semibold))
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .foregroundStyle(Theme.amber)
                        .background(Capsule().fill(Theme.amber.opacity(0.12)))
                }
                Button { onAction("pin", 0) } label: { Label("置顶", systemImage: "pin") }
                    .buttonStyle(GhostButtonStyle(color: Theme.violet))
                Spacer()
                Button { withAnimation(.spring()) { expanded.toggle() } } label: {
                    Image(systemName: expanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .glass(tint: color)
        .contextMenu {
            Button { app.routeSlug = a["slug"].str(); app.selectedTab = 1 } label: { Label("打开关键词详情", systemImage: "scope") }
        }
        .onTapGesture(count: 2) { app.routeSlug = a["slug"].str(); app.selectedTab = 1 }
    }
}
