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
    @State private var retention = 5.0
    @State private var port = ""
    @State private var cookiePath = ""
    @State private var loaded = false
    @State private var confirmServer = false
    @State private var newServer = ""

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
                Toggle("后台定时检查", isOn: $bg)
                    .onChange(of: bg) { v in NotifPrefs.backgroundCheck = v; AlertChecker.schedule() }
                    .disabled(!notif)
                KVRow(k: "系统通知权限", v: authStatus)
                KVRow(k: "上次检查", v: Fmt.relative(NotifPrefs.lastCheck))
                Button { Notifier.requestPermissionIfNeeded(); Notifier.test() } label: { Label("发送测试通知", systemImage: "bell.and.waves.left.and.right") }
                if authStatus == "已拒绝" {
                    Button { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } } label: { Label("前往系统设置开启通知", systemImage: "gear") }
                }
            } header: { Text("通知") } footer: {
                Text("App 在前台时通过实时通道即时提醒；进入后台后由 iOS 后台刷新定期检查新预警（间隔由系统决定，通常 15 分钟以上）。")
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
                KVRow(k: "当前服务器", v: app.server)
                KVRow(k: "登录用户", v: "\(app.username)（\(app.role)）")
                Button { newServer = app.server; confirmServer = true } label: { Label("切换服务器（需重新登录）", systemImage: "server.rack") }
            } header: { Text("连接") }

            Section {
                Group {
                    VStack(alignment: .leading) {
                        Text("数据保留：\(Int(retention)) 天")
                        Slider(value: $retention, in: 1...365, step: 1)
                    }
                    TextField("服务端口（必填，如 3333）", text: $port).keyboardType(.numberPad)
                    TextField("Cookie 目录（相对项目，如 ../cookie，可留空）", text: $cookiePath)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button {
                        guard let p = Int(port), p >= 1000, p <= 65535 else { Toast.show("请填写正确的端口（服务器当前监听的端口）", error: true); return }
                        var body: [String: Any] = ["dataRetentionDays": Int(retention), "port": p]
                        if !cookiePath.trimmingCharacters(in: .whitespaces).isEmpty { body["cookiePath"] = cookiePath.trimmingCharacters(in: .whitespaces) }
                        perform("服务器设置已保存（端口变更需重启服务生效）", { try await API.shared.post("/api/settings", body) })
                    } label: { Label("保存服务器设置", systemImage: "square.and.arrow.down") }
                }
            } header: { Text("服务器参数") } footer: {
                Text("注意：服务端保存设置时会同时写入端口，未填写会被重置为 3000，请务必填写当前端口。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(RadarBackground())
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshAuth()
            if !loaded, let s = try? await API.shared.get("/api/settings") {
                retention = Double(max(1, s["dataRetentionDays"].int))
                loaded = true
            }
        }
        .alert("切换服务器", isPresented: $confirmServer) {
            TextField("https://", text: $newServer).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("切换并退出登录", role: .destructive) {
                Prefs.server = API.normalize(newServer)
                app.server = Prefs.server
                Task { await app.logout() }
            }
        } message: { Text("切换后需要用新服务器的账号重新登录") }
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

// MARK: - 隐藏云盘

struct DriveView: View {
    @State private var authed = API.shared.vaultToken != nil
    @State private var password = ""
    @State private var busy = false
    @State private var path = ""
    @State private var items: [JSON] = []
    @State private var error: String?
    @State private var showMkdir = false
    @State private var showImporter = false
    @State private var downloading: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !authed { lockCard } else { browser }
            }
            .padding(16)
        }
        .refreshable { if authed { await list() } }
        .background(RadarBackground())
        .navigationTitle("隐藏云盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if authed {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showImporter = true } label: { Label("上传文件", systemImage: "square.and.arrow.up") }
                        Button { showMkdir = true } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                        Button(role: .destructive) { API.shared.vaultToken = nil; authed = false; items = [] } label: { Label("锁定", systemImage: "lock") }
                    } label: { Image(systemName: "plus.circle.fill") }
                }
            }
        }
        .textPrompt("新建文件夹", isPresented: $showMkdir, placeholder: "文件夹名称") { name in
            let n = name.trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return }
            Task {
                do {
                    _ = try await API.shared.vaultPost("/api/hidden-drive/mkdir", ["path": path, "name": n])
                    Haptics.success()
                    await list()
                } catch { handle(error) }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task {
                for u in urls {
                    let access = u.startAccessingSecurityScopedResource()
                    defer { if access { u.stopAccessingSecurityScopedResource() } }
                    do {
                        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
                        try? FileManager.default.removeItem(at: tmp)
                        try FileManager.default.copyItem(at: u, to: tmp)
                        let r = try await API.shared.vaultUpload(fileURL: tmp, toPath: path)
                        Toast.show("已上传 \(u.lastPathComponent)（\(Fmt.bytes(r["size"].num))）")
                    } catch { handle(error) }
                }
                await list()
            }
        }
    }

    private var lockCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.icloud.fill").font(.system(size: 44)).foregroundStyle(Theme.accentGradient)
            Text("输入二级口令解锁").font(.headline)
            SecureField("二级口令", text: $password)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.subtle))
                .onSubmit { unlock() }
            if let e = error { Text(e).font(.footnote).foregroundStyle(Theme.red) }
            Button { unlock() } label: { HStack { if busy { ProgressView().tint(.white) }; Text("解锁") } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(password.isEmpty || busy)
        }
        .glass(padding: 20)
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button { path = ""; Task { await list() } } label: { Label("根目录", systemImage: "house.fill").font(.caption.weight(.semibold)) }
                    let parts = path.split(separator: "/").map(String.init)
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                        Button(p) {
                            path = parts.prefix(i + 1).joined(separator: "/")
                            Task { await list() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }
            if let e = error { ErrorState(message: e) { Task { await list() } } }
            if items.isEmpty && error == nil {
                EmptyState(icon: "folder", title: "空文件夹", message: "点右上角 + 上传文件或新建文件夹")
            }
            ForEach(items, id: \.self) { it in
                let isDir = it["type"].str() == "dir"
                Button {
                    if isDir {
                        path = it["path"].str()
                        Task { await list() }
                    } else { download(it["path"].str()) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isDir ? "folder.fill" : fileIcon(it["name"].str()))
                            .font(.title3)
                            .foregroundStyle(isDir ? Theme.amber : Theme.cyan)
                            .frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(it["name"].str()).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
                            Text(isDir ? Fmt.time(it["mtime"]) : "\(Fmt.bytes(it["size"].num)) · \(Fmt.time(it["mtime"]))").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if downloading == it["path"].str() { ProgressView() }
                        else { Image(systemName: isDir ? "chevron.right" : "arrow.down.circle").foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(.plain)
                .glass(padding: 12)
            }
        }
        .task { await list() }
    }

    private func fileIcon(_ n: String) -> String {
        let e = (n as NSString).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif", "heic", "webp"].contains(e) { return "photo" }
        if ["mp4", "mov", "mkv", "avi"].contains(e) { return "film" }
        if ["mp3", "m4a", "wav", "flac"].contains(e) { return "music.note" }
        if ["zip", "rar", "7z", "gz", "tar"].contains(e) { return "doc.zipper" }
        if ["pdf"].contains(e) { return "doc.richtext" }
        if ["txt", "md", "json", "csv", "log"].contains(e) { return "doc.text" }
        return "doc"
    }

    private func unlock() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let r = try await API.shared.post("/api/hidden-drive/auth", ["password": password])
                API.shared.vaultToken = r["vaultToken"].str()
                password = ""
                Haptics.success()
                withAnimation { authed = true }
            } catch {
                Haptics.error()
                self.error = error.localizedDescription
            }
        }
    }

    private func list() async {
        do {
            let r = try await API.shared.vaultGet("/api/hidden-drive/list", ["path": path])
            withAnimation { items = r["items"].array; error = nil }
        } catch { handle(error) }
    }

    private func download(_ p: String) {
        downloading = p
        Task {
            defer { downloading = nil }
            do {
                let url = try await API.shared.vaultDownload(path: p)
                Presenter.share([url])
            } catch { handle(error) }
        }
    }

    private func handle(_ e: Error) {
        if let a = e as? APIError, a.status == 401 {
            API.shared.vaultToken = nil
            authed = false
            error = a.message
        } else {
            Toast.error(e)
        }
    }
}

// MARK: - 关于

struct AboutView: View {
    @EnvironmentObject var app: AppState

    private let features: [(String, String, String)] = [
        ("dot.radiowaves.left.and.right", "全局总览", "风险态势、7日热力矩阵、平台×情感、预警时间线、实时 SSE 动态"),
        ("scope", "关键词监测", "引擎启停、自适应间隔、结果筛选排序、情感校准、评论分析"),
        ("chart.xyaxis.line", "趋势与研判", "声量/平台/情感/优先级趋势、热度、环比、洞察、预测、策略、传播路径、基线"),
        ("sparkles.rectangle.stack", "事件与联想", "事件聚类、联想词池、深度联想搜索、关注词、实体别名与信源"),
        ("bell.badge", "预警工作流", "处理/延后/置顶、五态工作流、自适应阈值、后台通知"),
        ("magnifyingglass", "全网搜索", "任意词条实时搜索、多关键词对比"),
        ("key.horizontal", "平台账号", "App 内登录自动获取 Cookie 并上传验证"),
        ("cpu", "运维管理", "平台健康、追踪、学习、系统日志、备份恢复、用户管理、隐藏云盘")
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
                VStack(alignment: .leading, spacing: 6) {
                    KVRow(k: "服务器", v: app.server)
                    KVRow(k: "实时通道", v: app.liveConnected ? "已连接" : "未连接")
                }
                .glass()
                Button { Presenter.open(app.server) } label: { Label("在浏览器打开网页版", systemImage: "safari") }
                    .buttonStyle(GhostButtonStyle())
                Text("所有数据均来自你部署的服务器，App 不收集任何信息。").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .background(RadarBackground())
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
