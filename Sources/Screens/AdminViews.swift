import SwiftUI
import Charts

// MARK: - 平台健康

struct PlatformsView: View {
    @State private var reload = 0

    var body: some View {
        RemotePage("平台健康", inline: true, reloadToken: reload, fetch: {
            try await API.shared.many(["ov": "/api/platforms/overview", "cap": "/api/platforms/capabilities", "health": "/api/platforms/health"])
        }) { d, reloadNow in
            let plats = d["ov"]["platforms"].array
            let enabled = plats.filter { $0["enabled"].bool }
            let healthy = enabled.filter { $0["state"].str() == "healthy" }.count
            HStack(spacing: 10) {
                StatTile(title: "已启用", value: "\(enabled.count)/\(plats.count)", icon: "power", color: Theme.cyan)
                StatTile(title: "健康", value: "\(healthy)", icon: "heart.fill", color: Theme.green)
                StatTile(title: "关键词", value: "\(d["ov"]["keywordCount"].int)", icon: "scope", color: Theme.violet)
            }
            if !plats.isEmpty {
                Chart(plats.map { CatPoint(label: $0["name"].str(), value: $0["successRate"].num, series: $0["state"].str()) }) { p in
                    BarMark(x: .value("平台", p.label), y: .value("成功率", p.value))
                        .foregroundStyle(Theme.statusColor(p.series).gradient)
                }
                .chartYScale(domain: 0...100)
                .frame(height: 150)
                .glass()
            }
            ForEach(plats, id: \.self) { p in
                PlatformRow(p: p, cap: d["cap"][p["id"].str()]) { on in
                    perform(on ? "已启用 \(p["name"].str())" : "已停用 \(p["name"].str())", {
                        try await API.shared.post("/api/platforms/toggle", ["channel": p["id"].str(), "enable": on])
                    }, then: reloadNow)
                }
            }
        }
    }
}

struct PlatformRow: View {
    let p: JSON
    let cap: JSON
    let onToggle: (Bool) -> Void
    @State private var expanded = false

    var body: some View {
        let state = p["state"].str("healthy")
        let on = p["enabled"].bool
        let color = on ? Theme.statusColor(state) : Color.gray
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: Theme.platformIcon(p["id"].str()))
                    .foregroundStyle(.white).frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 9).fill(color.gradient))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p["name"].str()).font(.headline)
                        if cap["requiresAuth"].bool { Image(systemName: "key.fill").font(.caption2).foregroundStyle(Theme.amber) }
                    }
                    Text(on ? stateText(state) : "已停用").font(.caption.weight(.semibold)).foregroundStyle(color)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { on }, set: { onToggle($0) })).labelsHidden().tint(Theme.green)
            }
            HStack(spacing: 14) {
                Text("成功率 \(p["successRate"].int)%")
                Text("成功 \(Fmt.number(p["totalSuccesses"]))")
                Text("失败 \(Fmt.number(p["totalFailures"]))")
                Text("今日 \(p["resultCount"].int) 条")
            }
            .font(.caption2).foregroundStyle(.secondary)
            ProgressView(value: min(100, p["successRate"].num), total: 100).tint(color)
            if p["lastError"].exists {
                Label(p["lastError"].str(), systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(Theme.amber).lineLimit(3)
            }
            if p["cookieExpired"].bool { Pill(text: "Cookie 失效，请在「平台账号」重新登录", color: Theme.red, icon: "key.slash") }
            if expanded {
                KVRow(k: "上次成功", v: Fmt.time(p["lastSuccessAt"]))
                KVRow(k: "上次失败", v: Fmt.time(p["lastFailureAt"]))
                KVRow(k: "连续失败", v: "\(p["consecutiveFailures"].int)")
                if cap["capabilities"].exists {
                    Flow {
                        ForEach(cap["capabilities"].object.keys.sorted(), id: \.self) { k in
                            Pill(text: capName(k), color: cap["capabilities"][k].bool ? Theme.green : .gray, icon: cap["capabilities"][k].bool ? "checkmark" : "xmark")
                        }
                    }
                }
            }
            Button { withAnimation { expanded.toggle() } } label: {
                Text(expanded ? "收起" : "详情与能力").font(.caption.weight(.semibold))
            }
        }
        .glass(tint: on && state != "healthy" ? color : nil)
    }

    private func stateText(_ s: String) -> String {
        switch s { case "healthy": return "健康"; case "degraded": return "降级（风控/限流）"; case "down": return "不可用"; case "unconfigured": return "未配置"; default: return s }
    }

    private func capName(_ k: String) -> String {
        switch k {
        case "search": return "搜索"; case "detail": return "详情"; case "comments": return "评论"; case "creator": return "作者"
        case "multiPage": return "多页"; case "multiSort": return "多排序"; default: return k
        }
    }
}

// MARK: - 追踪

struct TrackingView: View {
    @State private var reload = 0
    @State private var showAddCreator = false
    @State private var showAddContent = false

    var body: some View {
        RemotePage("内容与人物追踪", inline: true, reloadToken: reload, fetch: {
            try await API.shared.many(["c": "/api/tracking/content", "p": "/api/tracking/creators", "s": "/api/tracking/stats"])
        }) { d, reloadNow in
            let s = d["s"]
            HStack(spacing: 10) {
                StatTile(title: "追踪内容", value: "\(s["contentCount"].int)/\(s["maxContent"].int)", icon: "doc.text.magnifyingglass", color: Theme.cyan)
                StatTile(title: "爆发中", value: "\(s["explodingCount"].int)", icon: "flame.fill", color: Theme.red)
                StatTile(title: "人物", value: "\(s["creatorCount"].int)/\(s["maxCreators"].int)", icon: "person.2.fill", color: Theme.violet)
            }
            SectionHeader(title: "追踪内容", icon: "doc.text.fill")
            let contents = d["c"].array.filter { $0["status"].str("active") == "active" }
            if contents.isEmpty {
                EmptyState(icon: "scope", title: "还没有追踪内容", message: "在结果列表长按内容选择「加入内容追踪」，或点右上角 + 添加链接")
            }
            ForEach(contents, id: \.self) { c in
                TrackedContentCard(c: c, reload: reloadNow)
            }
            SectionHeader(title: "追踪人物", icon: "person.crop.circle.badge.checkmark")
            let creators = d["p"].array.filter { $0["status"].str("active") == "active" }
            if creators.isEmpty { EmptyState(icon: "person.crop.circle.badge.plus", title: "还没有追踪人物") }
            ForEach(creators, id: \.self) { p in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(p["name"].str()).font(.headline)
                        Spacer()
                        Text(Fmt.time(p["createdAt"])).font(.caption2).foregroundStyle(.secondary)
                        Button {
                            perform("已移除", { try await API.shared.delete("/api/tracking/creators/\(p["id"].str())") }, then: reloadNow)
                        } label: { Image(systemName: "trash").foregroundStyle(Theme.red) }
                        .buttonStyle(.plain)
                    }
                    Flow {
                        ForEach(Array(p["platforms"].array.enumerated()), id: \.offset) { _, a in
                            Pill(text: "\(a["platform"].str()) · \(a["accountName"].str(a["accountId"].str()))", color: Theme.violet)
                        }
                    }
                    if p["stats"].exists || p["snapshots"].exists {
                        DisclosureGroup("数据") { JSONTree(json: p["stats"].exists ? p["stats"] : p["snapshots"]) }.font(.caption)
                    }
                }
                .glass()
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { showAddContent = true } label: { Label("追踪内容链接", systemImage: "link.badge.plus") }
                    Button { showAddCreator = true } label: { Label("追踪人物", systemImage: "person.badge.plus") }
                } label: { Image(systemName: "plus.circle.fill") }
            }
        }
        .sheet(isPresented: $showAddCreator) { AddCreatorSheet { reload += 1 } }
        .textPrompt("追踪内容", isPresented: $showAddContent, message: "粘贴帖子/文章链接", placeholder: "https://") { url in
            let u = url.trimmingCharacters(in: .whitespaces)
            guard !u.isEmpty else { return }
            perform("已加入追踪", { try await API.shared.post("/api/tracking/content", ["url": u]) }) { reload += 1 }
        }
    }
}

struct TrackedContentCard: View {
    let c: JSON
    let reload: () -> Void

    var body: some View {
        let snaps = c["snapshots"].array
        let pts = snaps.compactMap { s -> TimePoint? in
            guard let d = s["ts"].date else { return nil }
            return TimePoint(date: d, value: s["likes"].num + s["comments"].num + s["shares"].num, series: "互动")
        }
        let last = snaps.last ?? .null
        let lc = c["lifecycle"].str()
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(c["title"].str(c["url"].str())).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text("\(c["platform"].str()) · \(c["author"].str()) · 来自 \(c["fromKeyword"].str("手动"))").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Pill(text: lifecycleName(lc), color: Theme.statusColor(lc), filled: lc == "exploding")
            }
            HStack(spacing: 14) {
                Label(Fmt.number(last["likes"]), systemImage: "heart")
                Label(Fmt.number(last["comments"]), systemImage: "bubble.right")
                Label(Fmt.number(last["shares"]), systemImage: "arrowshape.turn.up.right")
                Spacer()
                Text("\(snaps.count) 次快照").font(.caption2)
            }
            .font(.caption).foregroundStyle(.secondary)
            if pts.count > 1 {
                Chart(pts) { p in
                    AreaMark(x: .value("时间", p.date), y: .value("互动", p.value))
                        .foregroundStyle(Theme.cyan.opacity(0.25))
                    LineMark(x: .value("时间", p.date), y: .value("互动", p.value)).foregroundStyle(Theme.cyan)
                }
                .chartXAxis(.hidden)
                .frame(height: 70)
            }
            HStack {
                Button { Presenter.open(c["url"].str()) } label: { Label("打开", systemImage: "safari") }.buttonStyle(GhostButtonStyle())
                Button {
                    Task {
                        do {
                            let r = try await API.shared.post("/api/tracking/content/\(c["id"].str())/snapshot")
                            if r["success"].bool { Haptics.success(); Toast.show("快照已更新 · \(lifecycleName(r["lifecycle"].str()))") }
                            else { Toast.show(r["message"].str("暂无新数据"), error: true) }
                            reload()
                        } catch { Toast.error(error) }
                    }
                } label: { Label("快照", systemImage: "camera.viewfinder") }.buttonStyle(GhostButtonStyle(color: Theme.violet))
                Spacer()
                Button {
                    perform("已停止追踪", { try await API.shared.delete("/api/tracking/content/\(c["id"].str())") }, then: reload)
                } label: { Image(systemName: "trash") }.buttonStyle(GhostButtonStyle(color: Theme.red))
            }
        }
        .glass(tint: lc == "exploding" ? Theme.red : nil)
    }

    private func lifecycleName(_ s: String) -> String {
        switch s { case "exploding": return "爆发"; case "rising": return "上升"; case "stable": return "平稳"; case "declining": return "回落"; case "dead": return "沉寂"; default: return s.isEmpty ? "—" : s }
    }
}

struct AddCreatorSheet: View {
    @Environment(\.dismiss) var dismiss
    let onDone: () -> Void
    @State private var name = ""
    @State private var accounts: [(String, String)] = [("微博", "")]

    var body: some View {
        NavigationStack {
            Form {
                Section("人物") { TextField("姓名 / 品牌名", text: $name) }
                Section {
                    ForEach(accounts.indices, id: \.self) { i in
                        HStack {
                            Picker("", selection: Binding(get: { accounts[i].0 }, set: { accounts[i].0 = $0 })) {
                                ForEach(Channels.all.map { Channels.name($0) }, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden().frame(width: 110)
                            TextField("账号名", text: Binding(get: { accounts[i].1 }, set: { accounts[i].1 = $0 }))
                        }
                    }
                    Button { accounts.append(("微博", "")) } label: { Label("添加平台账号", systemImage: "plus") }
                } header: { Text("平台账号（可选）") }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle("追踪人物")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        let plats: [[String: Any]] = accounts.filter { !$0.1.isEmpty }.map { ["platform": $0.0, "accountName": $0.1] }
                        perform("已添加", { try await API.shared.post("/api/tracking/creators", ["name": name, "platforms": plats]) }) {
                            dismiss(); onDone()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - 学习

struct LearningView: View {
    var body: some View {
        RemotePage("学习与自适应", inline: true, fetch: {
            try await API.shared.many(["s": "/api/learning/sentiment-stats", "t": "/api/learning/alert-thresholds", "f": "/api/learning/frequency-all"])
        }) { d, _ in
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "情感校准", icon: "face.smiling", trailing: "共 \(d["s"]["total"].int) 次")
                Text("在结果卡片上点情感标签即可校准，系统会据此修正判定。").font(.caption).foregroundStyle(.secondary)
                let pairs = d["s"]["byType"].sortedNumericPairs
                if pairs.isEmpty { Text("暂无校准记录").font(.footnote).foregroundStyle(.secondary) }
                ForEach(pairs, id: \.0) { p in
                    HStack {
                        Text(p.0).font(.subheadline)
                        Spacer()
                        Text("\(Int(p.1)) 次").font(.subheadline.weight(.semibold))
                    }
                }
            }
            .glass()
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "预警阈值自适应", icon: "slider.horizontal.below.square.and.square.filled")
                if d["t"]["hasEnoughData"].bool {
                    let a = d["t"]["adaptive"]
                    KVRow(k: "阈值调整", v: "\(a["alertThresholdAdjust"].int >= 0 ? "+" : "")\(a["alertThresholdAdjust"].int)", color: a["alertThresholdAdjust"].int > 0 ? Theme.amber : Theme.cyan)
                    KVRow(k: "样本数", v: "\(a["basedOn"].int)")
                    KVRow(k: "已处理占比", v: "\(a["ackRatio"].int)%")
                    KVRow(k: "置顶占比", v: "\(a["pinRatio"].int)%")
                    KVRow(k: "延后占比", v: "\(a["snoozeRatio"].int)%")
                } else {
                    Text("预警操作样本不足，处理更多预警后会自动调整灵敏度").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .glass()
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "智能采集频率", icon: "metronome.fill")
                ForEach(d["f"].array, id: \.self) { f in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(f["name"].str()).font(.subheadline.weight(.semibold))
                            Text(f["reason"].str()).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(f["interval"].int) 分钟").font(.subheadline.weight(.bold)).foregroundStyle(Theme.cyan)
                            if f["volatility"].exists {
                                Text("CV \(String(format: "%.2f", f["volatility"]["cv"].num)) · 今日 \(f["volatility"]["todayCount"].int)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Divider().opacity(0.3)
                }
            }
            .glass()
        }
    }
}

// MARK: - 系统

struct SystemView: View {
    @State private var reload = 0
    @State private var auditLimit = 50

    var body: some View {
        RemotePage("系统状态", inline: true, reloadToken: reload, fetch: {
            try await API.shared.many(["s": "/api/system/stats", "e": "/api/system/errors", "a": "/api/system/audit?limit=\(auditLimit)", "set": "/api/settings"])
        }) { d, reloadNow in
            let s = d["s"]
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                StatTile(title: "数据大小", value: s["dataSize"].str("—"), icon: "internaldrive", color: Theme.cyan, sub: "\(s["fileCount"].int) 个文件")
                StatTile(title: "关键词", value: "\(s["keywordCount"].int)", icon: "scope", color: Theme.violet, sub: "运行引擎 \(s["activeEngines"].int)")
                StatTile(title: "累计搜索", value: Fmt.number(s["totalSearches"]), icon: "magnifyingglass", color: Theme.blue)
                StatTile(title: "运行时长", value: s["uptime"].str("—"), icon: "clock", color: Theme.green)
                StatTile(title: "内存 RSS", value: s["memoryUsage"]["rss"].str("—"), icon: "memorychip", color: Theme.amber, sub: "Heap \(s["memoryUsage"]["heap"].str("—"))")
                StatTile(title: "错误数", value: "\(s["errorCount"].int)", icon: "ladybug", color: s["errorCount"].int > 0 ? Theme.red : Theme.green)
            }
            VStack(alignment: .leading, spacing: 6) {
                KVRow(k: "Cookie 目录", v: s["cookieConfigured"].bool ? "已配置" : "未配置")
                KVRow(k: "数据保留", v: "\(d["set"]["dataRetentionDays"].int) 天")
                KVRow(k: "采集脚本", v: d["set"]["monitorConfigured"].bool ? "已配置" : "未配置")
            }
            .glass()

            let errs = d["e"].array
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionHeader(title: "错误日志", icon: "exclamationmark.bubble.fill", trailing: "\(errs.count)")
                    if !errs.isEmpty {
                        Button("清空") { perform("已清空", { try await API.shared.post("/api/system/errors/clear") }, then: reloadNow) }
                            .font(.caption.weight(.semibold)).foregroundStyle(Theme.red)
                    }
                }
                if errs.isEmpty { Text("没有错误 🎉").font(.footnote).foregroundStyle(.secondary) }
                ForEach(Array(errs.reversed().prefix(50).enumerated()), id: \.offset) { _, e in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(e["type"].str(e["source"].str(e["context"].str("错误")))).font(.caption.weight(.semibold)).foregroundStyle(Theme.red)
                            Spacer()
                            Text(Fmt.time(e["at"].exists ? e["at"] : e["timestamp"].exists ? e["timestamp"] : e["time"])).font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(e["message"].str(e["error"].str(e.string ?? e.pretty))).font(.caption2).lineLimit(4).textSelection(.enabled)
                    }
                    Divider().opacity(0.3)
                }
            }
            .glass()

            let audit = d["a"].array
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionHeader(title: "审计日志", icon: "list.clipboard.fill", trailing: "\(audit.count)")
                    Menu {
                        Button("显示 50 条") { auditLimit = 50; reload += 1 }
                        Button("显示 200 条") { auditLimit = 200; reload += 1 }
                        Button("清空审计日志", role: .destructive) { perform("已清空", { try await API.shared.post("/api/system/audit/clear") }, then: reloadNow) }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
                ForEach(Array(audit.enumerated()), id: \.offset) { _, a in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: auditIcon(a["action"].str())).foregroundStyle(a["action"].str().contains("fail") || a["action"].str().contains("block") ? Theme.red : Theme.cyan).frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a["detail"].str(a["action"].str())).font(.caption).lineLimit(2)
                            Text("\(a["action"].str()) · \(a["ip"].str()) · \(Fmt.time(a["at"]))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .glass()
        }
    }

    private func auditIcon(_ a: String) -> String {
        if a.contains("login") { return "person.badge.key" }
        if a.contains("keyword") { return "scope" }
        if a.contains("cookie") { return "key.horizontal" }
        if a.contains("backup") { return "externaldrive" }
        if a.contains("user") { return "person.2" }
        if a.contains("alert") { return "bell" }
        if a.contains("platform") { return "antenna.radiowaves.left.and.right" }
        return "circle.fill"
    }
}

struct BackupsView: View {
    @State private var reload = 0
    @State private var restoreTarget: String?
    @State private var busy = false

    var body: some View {
        RemotePage("备份与恢复", inline: true, reloadToken: reload, fetch: {
            try await API.shared.get("/api/system/backups")
        }) { d, _ in
            Button {
                busy = true
                perform(nil, {
                    let r = try await API.shared.post("/api/system/backup", [:], long: true)
                    Toast.show("备份完成：\(r["filename"].str()) · \(r["sizeKB"].int) KB")
                }) { busy = false; reload += 1 }
            } label: {
                HStack { if busy { ProgressView().tint(.white) }; Label("立即备份", systemImage: "externaldrive.badge.plus") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy)
            Text("服务器每天凌晨 3 点自动备份；恢复前会先自动备份当前数据。").font(.caption).foregroundStyle(.secondary)
            if d.array.isEmpty { EmptyState(icon: "externaldrive", title: "暂无备份") }
            ForEach(d.array, id: \.self) { b in
                HStack {
                    Image(systemName: "archivebox.fill").foregroundStyle(Theme.violet)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(b["filename"].str()).font(.caption.monospaced()).lineLimit(1)
                        Text("\(Fmt.bytes(b["sizeKB"].num * 1024)) · \(Fmt.time(b["createdAt"]))").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复") { restoreTarget = b["filename"].str() }
                        .buttonStyle(GhostButtonStyle(color: Theme.amber))
                }
                .glass(padding: 12)
            }
        }
        .confirmationDialog("恢复备份将覆盖当前数据", isPresented: Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }), titleVisibility: .visible) {
            Button("恢复 \(restoreTarget ?? "")", role: .destructive) {
                guard let f = restoreTarget else { return }
                perform("已恢复 \(f)", { try await API.shared.post("/api/system/backup/restore/\(f)", [:], long: true) }) { reload += 1 }
            }
        }
    }
}

// MARK: - 用户管理

struct UsersView: View {
    @State private var reload = 0
    @State private var showAdd = false
    @State private var pwdTarget: String?
    @State private var showPwd = false

    var body: some View {
        RemotePage("用户管理", inline: true, reloadToken: reload, fetch: {
            try await API.shared.get("/api/auth/users")
        }) { d, reloadNow in
            ForEach(d["users"].array, id: \.self) { u in
                let name = u["username"].str()
                let role = u["role"].str("user")
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill((u["enabled"].bool ? Theme.cyan : Color.gray).gradient).frame(width: 40, height: 40)
                        Text(String(name.prefix(1)).uppercased()).font(.headline).foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(u["displayName"].str(name)).font(.headline)
                            Text("@\(name)").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Pill(text: roleName(role), color: role == "admin" ? Theme.red : role == "viewer" ? .gray : Theme.cyan)
                            Pill(text: u["enabled"].bool ? "启用" : "已禁用", color: u["enabled"].bool ? Theme.green : Theme.red)
                            Text(Fmt.time(u["createdAt"])).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        if name != "admin" {
                            Menu("修改角色") {
                                ForEach(["admin", "user", "viewer"], id: \.self) { r in
                                    Button { perform("角色已更新", { try await API.shared.post("/api/auth/users/\(name)/role", ["role": r]) }, then: reloadNow) } label: {
                                        Label(roleName(r), systemImage: r == role ? "checkmark" : "person")
                                    }
                                }
                            }
                            Button { perform(u["enabled"].bool ? "已禁用" : "已启用", { try await API.shared.post("/api/auth/users/\(name)/toggle") }, then: reloadNow) } label: {
                                Label(u["enabled"].bool ? "禁用账号" : "启用账号", systemImage: u["enabled"].bool ? "nosign" : "checkmark.circle")
                            }
                        }
                        Button { pwdTarget = name; showPwd = true } label: { Label("重置密码", systemImage: "key") }
                        Button {
                            Task {
                                do {
                                    let r = try await API.shared.post("/api/auth/users/\(name)/revoke-sessions")
                                    Toast.show("已下线 \(r["revoked"].int) 个会话")
                                } catch { Toast.error(error) }
                            }
                        } label: { Label("强制下线", systemImage: "rectangle.portrait.and.arrow.right") }
                        if name != "admin" {
                            Divider()
                            Button(role: .destructive) { perform("已删除", { try await API.shared.delete("/api/auth/users/\(name)") }, then: reloadNow) } label: {
                                Label("删除用户", systemImage: "trash")
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                }
                .glass()
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "person.badge.plus") }
            }
        }
        .sheet(isPresented: $showAdd) { AddUserSheet { reload += 1 } }
        .textPrompt("重置「\(pwdTarget ?? "")」的密码", isPresented: $showPwd, message: "6-128 位", placeholder: "新密码", secure: true) { p in
            guard let n = pwdTarget else { return }
            perform("密码已重置", { try await API.shared.post("/api/auth/users/\(n)/password", ["password": p]) })
        }
    }

    private func roleName(_ r: String) -> String {
        switch r { case "admin": return "管理员"; case "viewer": return "只读"; default: return "用户" }
    }
}

struct AddUserSheet: View {
    @Environment(\.dismiss) var dismiss
    let onDone: () -> Void
    @State private var username = ""
    @State private var display = ""
    @State private var password = ""
    @State private var role = "user"

    var body: some View {
        NavigationStack {
            Form {
                TextField("用户名（3-32位字母/数字/下划线）", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("显示名称", text: $display)
                SecureField("初始密码（至少6位）", text: $password)
                Picker("角色", selection: $role) {
                    Text("管理员").tag("admin")
                    Text("用户").tag("user")
                    Text("只读").tag("viewer")
                }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle("新建用户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        perform("用户已创建", {
                            try await API.shared.post("/api/auth/users", ["username": username, "displayName": display, "password": password, "role": role])
                        }) { dismiss(); onDone() }
                    }
                    .disabled(username.count < 3 || password.count < 6)
                }
            }
        }
    }
}
