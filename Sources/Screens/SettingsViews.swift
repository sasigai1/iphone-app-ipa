import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("appearance") private var appearance = 0
    @State private var notif = NotifPrefs.enabled
    @State private var p0Only = NotifPrefs.p0Only
    @State private var bg = NotifPrefs.backgroundCheck
    @State private var authStatus = "检查中…"
    @State private var retention = 30.0
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Toggle("预警通知", isOn: $notif)
                    .onChange(of: notif) { v in
                        NotifPrefs.enabled = v
                        if v { Notifier.requestPermissionIfNeeded() }
                        refreshAuth()
                    }
                Toggle("仅 P0 / 高危预警", isOn: $p0Only)
                    .onChange(of: p0Only) { v in NotifPrefs.p0Only = v }
                    .disabled(!notif)
                KVRow(k: "系统通知权限", v: authStatus)
                KVRow(k: "上次检查", v: Fmt.relative(NotifPrefs.lastCheck))
                Button { Notifier.requestPermissionIfNeeded(); Notifier.test() } label: { Label("发送测试通知", systemImage: "bell.and.waves.left.and.right") }
                if authStatus == "已拒绝" {
                    Button { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } label: { Label("前往系统设置开启通知", systemImage: "gear") }
                }
            } header: { Text("通知") } footer: {
                Text("本机引擎每次采集后计算风险；出现 P0 或新预警时，前台弹横幅，后台发系统通知。")
            }

            Section {
                Toggle("后台自动采集", isOn: $bg)
                    .onChange(of: bg) { v in NotifPrefs.backgroundCheck = v; AlertChecker.schedule() }
                KVRow(k: "前台调度", v: "每 30 秒检查到期关键词")
                KVRow(k: "已启用引擎", v: "\(Engine.keywords().filter { $0["autoRefreshEnabled"].bool }.count) 个关键词")
                Button {
                    Task.detached {
                        let n = await Engine.tick(maxJobs: 6)
                        await MainActor.run { Toast.show(n > 0 ? "已执行 \(n) 个到期任务" : "当前没有到期的关键词") }
                    }
                } label: { Label("立即执行到期任务", systemImage: "bolt.circle") }
            } header: { Text("自动采集") } footer: {
                Text("App 在前台时按各关键词的自适应间隔采集；进入后台后由 iOS 后台刷新 / 后台处理任务定期唤醒执行原生 API 采集（时间由系统决定，通常 15 分钟以上）。小红书、抖音、X 依赖 WebView，只在前台采集。")
            }

            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag(0)
                    Text("深色").tag(1)
                    Text("浅色").tag(2)
                }
                .pickerStyle(.segmented)
            }

            Section {
                VStack(alignment: .leading) {
                    Text("结果保留：\(Int(retention)) 天")
                    Slider(value: $retention, in: 3...365, step: 1) { editing in
                        if !editing { Task { try? await API.shared.post("/api/settings", ["dataRetentionDays": Int(retention)]) } }
                    }
                }
                KVRow(k: "存储位置", v: "App 沙盒（本机）")
                NavigationLink { BackupsView() } label: { Label("备份 / 导出 / 导入", systemImage: "externaldrive") }
            } header: { Text("本地数据") } footer: {
                Text("超过保留期的日结果会先汇总进长期规律（patterns）再删除。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(RadarBackground())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshAuth()
            if !loaded, let s = try? await API.shared.get("/api/settings") {
                retention = Double(max(3, s["dataRetentionDays"].int))
                loaded = true
            }
        }
    }

    private func refreshAuth() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let text: String
            switch s.authorizationStatus {
            case .authorized: text = "已允许"
            case .denied: text = "已拒绝"
            case .provisional: text = "临时允许"
            case .ephemeral: text = "临时"
            default: text = "未请求"
            }
            DispatchQueue.main.async { authStatus = text }
        }
    }
}

// MARK: - 关于

struct AboutView: View {
    @EnvironmentObject var app: AppState

    private let features: [(String, String, String)] = [
        ("iphone.radiowaves.left.and.right", "无服务器 · 全部在本机", "采集、情感分析、分级、预警、趋势研判全部在 iPhone 上完成，无需后端、无需账号"),
        ("dot.radiowaves.left.and.right", "全局总览", "风险态势、7日热力矩阵、平台×情感、预警时间线、实时动态"),
        ("scope", "关键词监测", "引擎启停、自适应间隔、结果筛选排序、情感校准、评论分析"),
        ("chart.xyaxis.line", "趋势与研判", "声量/平台/情感/优先级趋势、热度、环比、洞察、预测、策略、传播路径、基线"),
        ("sparkles.rectangle.stack", "事件与联想", "事件聚类、联想词池、深度联想搜索、关注词、实体别名与信源"),
        ("bell.badge", "预警工作流", "处理/延后/置顶、五态工作流、自适应阈值、后台通知"),
        ("magnifyingglass", "全网搜索", "任意词条实时搜索、多关键词对比"),
        ("key.horizontal", "平台账号", "App 内登录自动识别 Cookie，保存在本机钥匙串"),
        ("cpu", "本地运维", "平台健康、追踪、学习、日志、本机快照、JSON 导出/导入")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 54, weight: .semibold)).foregroundStyle(Theme.accentGradient)
                    Text("舆情哨兵").font(.largeTitle.weight(.heavy))
                    Text("版本 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 20)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(features, id: \.1) { f in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: f.0).foregroundStyle(Theme.cyan).frame(width: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.1).font(.subheadline.weight(.bold))
                                Text(f.2).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .glass()
                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader(title: "各平台采集方式", icon: "antenna.radiowaves.left.and.right")
                    ForEach(Channels.all, id: \.self) { ch in
                        KVRow(k: Channels.name(ch), v: LocalServer.collectMode[ch] ?? "")
                    }
                }
                .glass()
                Text("数据只保存在本机；App 直接访问各平台的公开接口/网页，不经过任何第三方服务器。拿不到的数据会显示为空或错误，绝不生成演示数据。").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .background(RadarBackground())
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
