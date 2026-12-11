import SwiftUI
import WebKit
import UniformTypeIdentifiers

// MARK: - 平台定义

struct CookieSite: Identifiable {
    let id: String              // 后端 COOKIE_PLATFORMS 键
    let name: String
    let loginURL: String
    let homeURL: String
    let desktop: Bool
    let domains: [String]       // 收集这些域（含子域）的 Cookie
    let required: [String]      // 后端要求字段
    let detect: [String]        // 登录成功判定字段（全部存在）
    let autoUpload: Bool        // 判定可靠时自动上传；否则需用户点「完成」
    let hint: String
    let storeID: String
    let validatorKey: String

    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    static let all: [CookieSite] = [
        CookieSite(id: "weibo_mobile", name: "微博(移动端)",
                   loginURL: "https://passport.weibo.cn/signin/login?entry=mweibo&r=https%3A%2F%2Fm.weibo.cn%2F",
                   homeURL: "https://m.weibo.cn/", desktop: false, domains: ["weibo.cn"],
                   required: ["SUB", "SUBP"], detect: ["SUB", "SUBP"], autoUpload: true,
                   hint: "推荐短信验证码登录，登录后跳回 m.weibo.cn 即自动完成", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000001", validatorKey: "weibo"),
        CookieSite(id: "weibo_pc", name: "微博(PC端)",
                   loginURL: "https://passport.weibo.com/sso/signin?entry=miniblog&source=miniblog&url=https%3A%2F%2Fweibo.com%2F",
                   homeURL: "https://weibo.com/", desktop: true, domains: ["weibo.com"],
                   required: ["SUB", "SUBP"], detect: ["SUB", "SUBP", "ALF"], autoUpload: false,
                   hint: "用短信或账号密码登录，进入 weibo.com 首页后点「完成」", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000002", validatorKey: "weibo"),
        CookieSite(id: "zhihu", name: "知乎",
                   loginURL: "https://www.zhihu.com/signin?next=%2F", homeURL: "https://www.zhihu.com/",
                   desktop: true, domains: ["zhihu.com"], required: ["z_c0", "d_c0"], detect: ["z_c0"], autoUpload: true,
                   hint: "短信验证码登录最稳定", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000003", validatorKey: "zhihu"),
        CookieSite(id: "xhs", name: "小红书",
                   loginURL: "https://www.xiaohongshu.com/explore", homeURL: "https://www.xiaohongshu.com/explore",
                   desktop: true, domains: ["xiaohongshu.com"], required: ["a1", "web_session"], detect: ["a1", "web_session"], autoUpload: false,
                   hint: "点页面「登录」用手机号验证码登录，看到头像后点「完成」（游客也有 a1，需确认已登录）", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000004", validatorKey: "xhs"),
        CookieSite(id: "douyin", name: "抖音",
                   loginURL: "https://www.douyin.com/", homeURL: "https://www.douyin.com/",
                   desktop: true, domains: ["douyin.com"], required: ["sessionid", "ttwid"], detect: ["sessionid", "ttwid"], autoUpload: true,
                   hint: "点右上角「登录」，选择验证码登录（扫码需另一台设备）", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000005", validatorKey: "douyin"),
        CookieSite(id: "twitter", name: "Twitter/X",
                   loginURL: "https://x.com/i/flow/login", homeURL: "https://x.com/home",
                   desktop: false, domains: ["x.com", "twitter.com"], required: ["auth_token", "ct0"], detect: ["auth_token", "ct0"], autoUpload: true,
                   hint: "需能访问 x.com 的网络环境", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000006", validatorKey: "twitter"),
        CookieSite(id: "bilibili", name: "B站",
                   loginURL: "https://passport.bilibili.com/h5-app/passport/login?gourl=https%3A%2F%2Fm.bilibili.com%2F", homeURL: "https://m.bilibili.com/",
                   desktop: false, domains: ["bilibili.com"], required: ["SESSDATA"], detect: ["SESSDATA"], autoUpload: true,
                   hint: "短信验证码或密码登录", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000007", validatorKey: "bilibili"),
        CookieSite(id: "kuaishou", name: "快手",
                   loginURL: "https://www.kuaishou.com/?isHome=1", homeURL: "https://www.kuaishou.com/",
                   desktop: true, domains: ["kuaishou.com"], required: ["did"], detect: ["did", "userId"], autoUpload: false,
                   hint: "点右上角「登录」用验证码登录，成功后点「完成」（游客也有 did）", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000008", validatorKey: "kuaishou"),
        CookieSite(id: "tieba", name: "百度贴吧",
                   loginURL: "https://wappass.baidu.com/passport/?login&tpl=tb&u=https%3A%2F%2Ftieba.baidu.com%2F", homeURL: "https://tieba.baidu.com/",
                   desktop: false, domains: ["baidu.com"], required: ["BDUSS"], detect: ["BDUSS"], autoUpload: true,
                   hint: "百度账号短信登录，BDUSS 为必需字段", storeID: "5A3E0C1B-1D2E-4F10-9A01-000000000009", validatorKey: "tieba"),
        CookieSite(id: "toutiao", name: "今日头条", loginURL: "https://www.toutiao.com/", homeURL: "https://www.toutiao.com/",
                   desktop: true, domains: ["toutiao.com"], required: ["sessionid"], detect: ["sessionid"], autoUpload: true,
                   hint: "可选：点右上角「登录」用验证码登录（头条搜索也可匿名使用）", storeID: "5A3E0C1B-1D2E-4F10-9A01-00000000000A", validatorKey: "toutiao"),
        CookieSite(id: "douban", name: "豆瓣", loginURL: "https://accounts.douban.com/passport/login?redir=https%3A%2F%2Fwww.douban.com%2F", homeURL: "https://www.douban.com/",
                   desktop: false, domains: ["douban.com"], required: ["dbcl2"], detect: ["dbcl2"], autoUpload: true,
                   hint: "可选：短信验证码登录，可降低豆瓣风控拦截", storeID: "5A3E0C1B-1D2E-4F10-9A01-00000000000B", validatorKey: "douban")
    ]

    static func site(_ id: String) -> CookieSite? { all.first { $0.id == id } }

    func matches(_ c: HTTPCookie) -> Bool {
        var d = c.domain.lowercased()
        if d.hasPrefix(".") { d.removeFirst() }
        return domains.contains { d == $0 || d.hasSuffix("." + $0) }
    }

    func dataStore() -> WKWebsiteDataStore {
        if #available(iOS 17.0, *), let u = UUID(uuidString: storeID) {
            return WKWebsiteDataStore(forIdentifier: u)
        }
        return .nonPersistent()
    }

    func clearLocal() async {
        if #available(iOS 17.0, *), let u = UUID(uuidString: storeID) {
            try? await WKWebsiteDataStore.remove(forIdentifier: u)
        }
    }
}

enum CookieUpload {
    /// 上传到服务器并深度验证；返回 (paste 响应, validate 结果)
    static func upload(site: String, cookieString: String) async throws -> JSON {
        try await API.shared.post("/api/cookies/paste", ["platform": site, "cookieString": cookieString], long: true)
    }

    static func validateAll() async throws -> JSON {
        try await API.shared.get("/api/cookies/validate", long: true)
    }

    static func describe(_ v: JSON) -> (Bool?, String) {
        if v.isNull { return (nil, "未验证") }
        let ok: Bool? = v["valid"].isNull ? nil : v["valid"].bool
        var text = ok == true ? "有效" : ok == false ? "无效" : "未知"
        if v["name"].exists { text += " · \(v["name"].str())" }
        if v["uid"].exists { text += "（\(v["uid"].str())）" }
        if v["error"].exists { text += " · \(v["error"].str())" }
        if v["warning"].exists { text += " · ⚠️\(v["warning"].str())" }
        return (ok, text)
    }
}

// MARK: - 管理页

struct CookieManagerView: View {
    @State private var reload = 0
    @State private var loginSite: CookieSite?
    @State private var pasteSite: CookieSite?
    @State private var guideFor: String?
    @State private var fileFor: CookieSite?
    @State private var showFile = false
    @State private var clearSite: CookieSite?
    @State private var validation: JSON = .null
    @State private var validating = false

    var body: some View {
        RemotePage("平台账号", inline: true, reloadToken: reload, fetch: {
            try await API.shared.get("/api/cookies/status")
        }) { d, _ in
            overall(d)
            ForEach(CookieSite.all) { site in
                CookieRow(site: site, status: d["platforms"][site.id], validation: validation[site.validatorKey],
                          onLogin: { loginSite = site },
                          onPaste: { pasteSite = site },
                          onFile: { fileFor = site; showFile = true },
                          onGuide: { guideFor = site.id },
                          onClear: { clearSite = site })
            }
            let extra = d["platforms"].object.keys.filter { k in !CookieSite.all.contains { $0.id == k } }.sorted()
            ForEach(extra, id: \.self) { k in
                let st = d["platforms"][k]
                HStack {
                    Text(st["name"].str(k)).font(.subheadline.weight(.semibold))
                    Spacer()
                    Pill(text: st["statusText"].str(), color: Theme.statusColor(st["status"].str()))
                }
                .glass()
            }
            Text("登录在 App 内独立的浏览器环境中完成，Cookie 只保存在本机钥匙串，仅用于本机直接访问该平台。")
                .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { validate() } label: {
                    if validating { ProgressView() } else { Label("深度验证", systemImage: "checkmark.shield") }
                }
                .disabled(validating)
            }
        }
        .fullScreenCover(item: $loginSite) { site in
            CookieLoginView(site: site) { reload += 1 }
        }
        .sheet(item: $pasteSite) { site in
            CookiePasteSheet(site: site) { reload += 1 }
        }
        .sheet(item: Binding(get: { guideFor.map { IdentString(value: $0) } }, set: { guideFor = $0?.value })) { g in
            CookieGuideSheet(platform: g.value)
        }
        .fileImporter(isPresented: $showFile, allowedContentTypes: [.plainText, .text, .data, .json, .commaSeparatedText], allowsMultipleSelection: false) { result in
            guard let site = fileFor else { return }
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
                    Toast.show("无法读取文件", error: true); return
                }
                perform(nil, {
                    let r = try await API.shared.post("/api/cookies/upload", ["platform": site.id, "content": text], long: true)
                    let (ok, desc) = CookieUpload.describe(r["validation"])
                    Toast.show("\(site.name)：\(r["status"]["statusText"].str("已保存")) · \(desc)", error: ok == false)
                }) { reload += 1 }
            case .failure(let e):
                Toast.error(e)
            }
        }
        .confirmationDialog(clearSite.map { "清除「\($0.name)」" } ?? "", isPresented: Binding(get: { clearSite != nil }, set: { if !$0 { clearSite = nil } }), titleVisibility: .visible) {
            if let site = clearSite {
                Button("仅清除本机登录态") {
                    Task { await site.clearLocal(); Toast.show("已清除本机 \(site.name) 登录态") }
                }
                Button("同时删除已保存的 Cookie", role: .destructive) {
                    Task {
                        await site.clearLocal()
                        do {
                            _ = try await API.shared.post("/api/cookies/clear", ["platform": site.id])
                            Toast.show("已删除 \(site.name) 的 Cookie")
                        } catch { Toast.error(error) }
                        reload += 1
                    }
                }
            }
        } message: {
            Text("「仅清除本机登录态」只清 App 内浏览器的会话；「删除已保存的 Cookie」会从钥匙串移除，该平台采集将不再带登录态。")
        }
    }

    private func overall(_ d: JSON) -> some View {
        let st = d["overallStatus"].str()
        return HStack(spacing: 12) {
            Image(systemName: st == "ok" ? "checkmark.seal.fill" : st == "warning" ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .font(.title).foregroundStyle(Theme.statusColor(st))
            VStack(alignment: .leading, spacing: 2) {
                Text(d["overallText"].str("—")).font(.headline)
                Text("点「登录获取」在 App 内登录，自动识别并保存 Cookie").font(.caption).foregroundStyle(.secondary)
            }
        }
        .glass(tint: Theme.statusColor(st))
    }

    private func validate() {
        validating = true
        Task {
            defer { validating = false }
            do {
                let r = try await CookieUpload.validateAll()
                withAnimation { validation = r["results"] }
                Haptics.success()
                Toast.show("验证完成")
            } catch { Toast.error(error) }
        }
    }
}

struct IdentString: Identifiable {
    var id: String { value }
    let value: String
}

struct CookieRow: View {
    let site: CookieSite
    let status: JSON
    let validation: JSON
    let onLogin: () -> Void
    let onPaste: () -> Void
    let onFile: () -> Void
    let onGuide: () -> Void
    let onClear: () -> Void

    var body: some View {
        let st = status["status"].str("error")
        let color = Theme.statusColor(st)
        let v = CookieUpload.describe(validation)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: Theme.platformIcon(site.name))
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.gradient))
                VStack(alignment: .leading, spacing: 2) {
                    Text(status["name"].str(site.name)).font(.headline)
                    Text(status["statusText"].str("未知")).font(.caption.weight(.semibold)).foregroundStyle(color)
                }
                Spacer()
                StatusDot(color: color, pulse: st == "error")
            }
            HStack(spacing: 6) {
                if status["lastModified"].exists { Pill(text: "更新 \(Fmt.time(status["lastModified"]))", color: .gray, icon: "clock") }
                if status["consecutiveFailures"].int > 0 { Pill(text: "连续失败 \(status["consecutiveFailures"].int)", color: Theme.red) }
                if !status["missingFields"].strings.isEmpty {
                    Pill(text: "缺 " + status["missingFields"].strings.joined(separator: ","), color: Theme.amber)
                } else if status["exists"].bool {
                    Pill(text: site.required.joined(separator: "/") + " ✓", color: Theme.green)
                }
            }
            if !validation.isNull {
                Label(v.1, systemImage: v.0 == true ? "checkmark.shield.fill" : v.0 == false ? "xmark.shield.fill" : "questionmark.circle")
                    .font(.caption).foregroundStyle(v.0 == true ? Theme.green : v.0 == false ? Theme.red : .secondary)
            }
            HStack(spacing: 8) {
                Button(action: onLogin) { Label("登录获取", systemImage: "person.crop.circle.badge.checkmark") }
                    .buttonStyle(GhostButtonStyle(color: Theme.cyan))
                Menu {
                    Button(action: onPaste) { Label("手动粘贴 Cookie", systemImage: "doc.on.clipboard") }
                    Button(action: onFile) { Label("导入 Cookie 文件", systemImage: "doc.badge.arrow.up") }
                    Button(action: onGuide) { Label("获取教程", systemImage: "questionmark.circle") }
                    Divider()
                    Button(role: .destructive, action: onClear) { Label("清除", systemImage: "trash") }
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.vertical, 8).padding(.horizontal, 12)
                        .background(Capsule().fill(Theme.subtle))
                }
                Spacer()
                Text(site.autoUpload ? "自动识别" : "手动确认").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .glass(tint: st == "ok" ? nil : color)
    }
}

// MARK: - App 内登录

@MainActor
final class CookieLoginModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let site: CookieSite
    let webView: WKWebView
    @Published var progress: Double = 0
    @Published var url = ""
    @Published var title = ""
    @Published var found: [String: String] = [:]
    @Published var phase = Phase.browsing
    @Published var message = ""
    @Published var validation: JSON = .null
    @Published var canGoBack = false
    private var timer: Timer?

    enum Phase { case browsing, detected, uploading, validating, success, failed }

    init(site: CookieSite) {
        self.site = site
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = site.dataStore()
        cfg.allowsInlineMediaPlayback = true
        let prefs = WKWebpagePreferences()
        prefs.preferredContentMode = site.desktop ? .desktop : .mobile
        prefs.allowsContentJavaScript = true
        cfg.defaultWebpagePreferences = prefs
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.customUserAgent = site.desktop ? CookieSite.desktopUA : CookieSite.mobileUA
        webView.allowsBackForwardNavigationGestures = true
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if let u = URL(string: site.loginURL) { webView.load(URLRequest(url: u)) }
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        webView.stopLoading()
    }

    var onLoginPage: Bool {
        let u = url.lowercased()
        return u.contains("passport.") || u.contains("/signin") || u.contains("/login") || u.contains("wappass.") || u.contains("/i/flow/")
    }

    var detectedAll: Bool { site.detect.allSatisfy { found[$0] != nil } }

    func tick() {
        progress = webView.estimatedProgress
        url = webView.url?.absoluteString ?? ""
        title = webView.title ?? ""
        canGoBack = webView.canGoBack
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor in self?.handle(cookies) }
        }
    }

    private func handle(_ cookies: [HTTPCookie]) {
        var map: [String: String] = [:]
        var domainLen: [String: Int] = [:]
        for c in cookies where site.matches(c) {
            if let exp = c.expiresDate, exp < Date() { continue }
            let len = c.domain.count
            if map[c.name] == nil || len < (domainLen[c.name] ?? Int.max) {
                map[c.name] = c.value
                domainLen[c.name] = len
            }
        }
        if map != found { found = map }
        guard phase == .browsing else { return }
        if detectedAll && !onLoginPage {
            phase = .detected
            Haptics.success()
            if site.autoUpload {
                message = "已检测到登录，正在保存…"
                Task {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    if phase == .detected { await upload() }
                }
            } else {
                message = "看起来已登录，确认后点「完成」保存"
            }
        }
    }

    var cookieString: String {
        found.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    func upload() async {
        guard !found.isEmpty else {
            message = "还没有获取到任何 Cookie，请先完成登录"
            phase = .failed
            return
        }
        let missing = site.required.filter { found[$0] == nil }
        phase = .uploading
        message = missing.isEmpty ? "正在保存 \(found.count) 个 Cookie…" : "缺少 \(missing.joined(separator: ","))，仍尝试保存…"
        do {
            let r = try await CookieUpload.upload(site: site.id, cookieString: cookieString)
            phase = .validating
            message = "已保存 \(r["cookieCount"].int) 条，在线验证中…"
            var v = r["validation"]
            if let all = try? await CookieUpload.validateAll(), all["results"][site.validatorKey].exists {
                v = all["results"][site.validatorKey]
            }
            validation = v
            let (ok, desc) = CookieUpload.describe(v)
            if ok == false {
                phase = .failed
                message = "在线验证未通过：\(desc)"
                Haptics.error()
            } else {
                phase = .success
                message = "\(r["status"]["statusText"].str("已保存")) · \(desc)"
                Haptics.success()
            }
        } catch {
            phase = .failed
            message = error.localizedDescription
            Haptics.error()
        }
    }

    func retry() {
        phase = .browsing
        message = ""
    }

    // 新窗口（target=_blank / window.open）在当前页打开
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let u = navigationAction.request.url { webView.load(URLRequest(url: u)) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = navigationAction.request.url, let scheme = u.scheme?.lowercased(), !["http", "https", "about", "data", "blob"].contains(scheme) {
            // 拦截唤起 App 的 scheme（如 sinaweibo://、snssdk1128://），避免跳出
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

struct WebViewBox: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct CookieLoginView: View {
    @Environment(\.dismiss) var dismiss
    let site: CookieSite
    let onDone: () -> Void
    @StateObject private var model: CookieLoginModel
    @State private var showCookies = false

    init(site: CookieSite, onDone: @escaping () -> Void) {
        self.site = site
        self.onDone = onDone
        _model = StateObject(wrappedValue: CookieLoginModel(site: site))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.progress < 1 && model.progress > 0 {
                    ProgressView(value: model.progress).tint(Theme.cyan).frame(height: 2)
                }
                HStack(spacing: 6) {
                    Image(systemName: model.url.hasPrefix("https") ? "lock.fill" : "globe").font(.caption2)
                    Text(URL(string: model.url)?.host ?? model.url).font(.caption2).lineLimit(1)
                    Spacer()
                    Pill(text: site.desktop ? "桌面版" : "手机版", color: .gray)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(.ultraThinMaterial)
                WebViewBox(webView: model.webView)
                bottomPanel
            }
            .navigationTitle("登录 \(site.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        model.stop()
                        if model.phase == .success { onDone() }
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { model.webView.goBack() } label: { Image(systemName: "chevron.backward") }.disabled(!model.canGoBack)
                    Menu {
                        Button { model.webView.reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                        Button { if let u = URL(string: site.loginURL) { model.webView.load(URLRequest(url: u)) } } label: { Label("打开登录页", systemImage: "person.badge.key") }
                        Button { if let u = URL(string: site.homeURL) { model.webView.load(URLRequest(url: u)) } } label: { Label("打开首页", systemImage: "house") }
                        Button { showCookies.toggle() } label: { Label(showCookies ? "隐藏 Cookie 名" : "显示已获取的 Cookie 名", systemImage: "list.bullet") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .onDisappear { model.stop() }
    }

    private var bottomPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(site.required, id: \.self) { k in
                    Pill(text: k, color: model.found[k] != nil ? Theme.green : .gray, icon: model.found[k] != nil ? "checkmark" : "circle.dashed", filled: model.found[k] != nil)
                }
                ForEach(site.detect.filter { !site.required.contains($0) }, id: \.self) { k in
                    Pill(text: k, color: model.found[k] != nil ? Theme.cyan : .gray, icon: model.found[k] != nil ? "checkmark" : "circle.dashed")
                }
                Spacer()
                Text("\(model.found.count) 个").font(.caption2).foregroundStyle(.secondary)
            }
            if showCookies && !model.found.isEmpty {
                Text(model.found.keys.sorted().joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 8) {
                phaseIcon
                Text(model.message.isEmpty ? site.hint : model.message).font(.footnote).lineLimit(3)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                switch model.phase {
                case .uploading, .validating:
                    Button {} label: { HStack { ProgressView().tint(.white); Text("处理中…") } }
                        .buttonStyle(PrimaryButtonStyle()).disabled(true)
                case .success:
                    Button {
                        model.stop()
                        onDone()
                        dismiss()
                    } label: { Label("完成", systemImage: "checkmark.circle.fill") }
                    .buttonStyle(PrimaryButtonStyle(color: Theme.green))
                case .failed:
                    Button { model.retry() } label: { Text("继续登录") }.buttonStyle(GhostButtonStyle())
                    Button { Task { await model.upload() } } label: { Text("重新保存") }.buttonStyle(PrimaryButtonStyle())
                default:
                    Button { Task { await model.upload() } } label: { Label("完成并保存", systemImage: "checkmark.icloud.fill") }
                        .buttonStyle(PrimaryButtonStyle(color: model.detectedAll ? Theme.green : nil))
                }
            }
        }
        .padding(14)
        .background(.regularMaterial)
        .animation(.easeInOut, value: model.phase)
    }

    @ViewBuilder
    private var phaseIcon: some View {
        switch model.phase {
        case .browsing: Image(systemName: "person.crop.circle.badge.questionmark").foregroundStyle(Theme.cyan)
        case .detected: Image(systemName: "checkmark.circle").foregroundStyle(Theme.green)
        case .uploading, .validating: ProgressView()
        case .success: Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.red)
        }
    }
}

// MARK: - 粘贴 / 教程

struct CookiePasteSheet: View {
    @Environment(\.dismiss) var dismiss
    let site: CookieSite
    let onDone: () -> Void
    @State private var text = ""
    @State private var busy = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 160)
                        .font(.system(.footnote, design: .monospaced))
                    Button {
                        if let s = UIPasteboard.general.string { text = s }
                    } label: { Label("从剪贴板粘贴", systemImage: "doc.on.clipboard") }
                } header: { Text("Cookie 字符串") } footer: {
                    Text("格式：name1=value1; name2=value2 或每行一个。必需字段：\(site.required.joined(separator: "、"))")
                }
                if let r = result {
                    Section { Text(r).font(.footnote) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(RadarBackground())
            .navigationTitle("粘贴 \(site.name) Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "保存中…" : "保存") { submit() }
                        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func submit() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let raw = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "Cookie:", with: "")
                let r = try await CookieUpload.upload(site: site.id, cookieString: raw)
                let (ok, desc) = CookieUpload.describe(r["validation"])
                result = "已保存 \(r["cookieCount"].int) 条 · \(r["status"]["statusText"].str()) · \(desc)"
                if ok == false { Haptics.error() } else { Haptics.success() }
                onDone()
            } catch { Toast.error(error) }
        }
    }
}

struct CookieGuideSheet: View {
    @Environment(\.dismiss) var dismiss
    let platform: String

    var body: some View {
        NavigationStack {
            RemotePage("获取教程", inline: true, fetch: {
                try await API.shared.get("/api/cookies/guide/\(platform)")
            }) { g, _ in
                VStack(alignment: .leading, spacing: 12) {
                    Text(g["name"].str()).font(.title3.bold())
                    if g["url"].exists {
                        Button { Presenter.open("https://" + g["url"].str()) } label: { Label(g["url"].str(), systemImage: "safari") }
                    }
                    ForEach(Array(g["steps"].strings.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(Circle().fill(Theme.accentGradient))
                            Text(Fmt.stripHTML(s)).font(.subheadline)
                        }
                    }
                    if g["tips"].exists {
                        Label(g["tips"].str(), systemImage: "lightbulb.fill").font(.footnote).foregroundStyle(Theme.amber)
                    }
                    Text("提示：在本 App 中直接用「登录获取」更方便，无需电脑。").font(.caption).foregroundStyle(.secondary)
                }
                .glass()
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
