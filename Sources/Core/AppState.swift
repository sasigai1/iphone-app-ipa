import Foundation
import SwiftUI
import UserNotifications

/// Server-Sent Events 客户端（/api/sse/...），断线自动重连
final class SSEClient {
    private var task: Task<Void, Never>?
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 60 * 60 * 24
        return URLSession(configuration: c)
    }()
    var onState: ((Bool) -> Void)?

    func start(path: String, onEvent: @escaping (String, JSON) -> Void) {
        stop()
        let sess = session
        let stateCB = onState
        task = Task {
            var delay: UInt64 = 2
            while !Task.isCancelled {
                do {
                    var req = URLRequest(url: try API.shared.url(path))
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let t = API.shared.token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
                    let (bytes, resp) = try await sess.bytes(for: req)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code != 200 { throw APIError(status: code, message: "SSE \(code)") }
                    await MainActor.run { stateCB?(true) }
                    delay = 2
                    var event = "message"
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            let j = JSON.parse(Data(payload.utf8))
                            let ev = event
                            await MainActor.run { onEvent(ev, j) }
                            event = "message"
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                }
                await MainActor.run { stateCB?(false) }
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 60)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }
}

struct LiveEvent: Identifiable {
    let id = UUID()
    let type: String
    let data: JSON
    let at = Date()

    var title: String {
        switch type {
        case "alert": return "🚨 \(data["name"].str("关键词")) 出现 \(data["level"].str("P0")) 预警（\(data["count"].int)条）"
        case "keyword-updated":
            if data["engineEnabled"].exists && data["total"].isNull {
                return "⚙️ \(data["name"].str()) 引擎已\(data["engineEnabled"].bool ? "启动" : "暂停")"
            }
            return "🔄 \(data["name"].str()) 完成采集，共 \(data["total"].int) 条\(data["hasP0"].bool ? " · 含P0" : "")"
        case "cookie-status": return "🍪 \(data["name"].str(data["platform"].str())) Cookie 状态：\(data["status"].str())"
        case "connected": return "📡 实时通道已连接"
        default: return "\(type)"
        }
    }

    var color: Color {
        switch type {
        case "alert": return Theme.red
        case "cookie-status": return Theme.amber
        case "keyword-updated": return data["hasP0"].bool ? Theme.red : Theme.cyan
        default: return Theme.violet
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var token: String? = Keychain.get("token")
    @Published var username: String = UserDefaults.standard.string(forKey: "username") ?? ""
    @Published var role: String = UserDefaults.standard.string(forKey: "role") ?? ""
    @Published var server: String = Prefs.server
    @Published var liveEvents: [LiveEvent] = []
    @Published var liveConnected = false
    @Published var banner: LiveEvent?
    @Published var pendingAlertCount = 0
    @Published var routeSlug: String?
    @Published var selectedTab = 0

    private let globalSSE = SSEClient()

    var isAdmin: Bool { role == "admin" }
    var loggedIn: Bool { token != nil }

    init() {
        NotificationCenter.default.addObserver(forName: .sessionExpired, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.expire() }
        }
    }

    func expire() {
        guard token != nil else { return }
        Keychain.set(nil, for: "token")
        token = nil
        stopLive()
    }

    func login(server: String, username: String, password: String) async throws {
        let s = API.normalize(server)
        Prefs.server = s
        self.server = s
        var body: [String: Any] = ["password": password]
        if !username.trimmingCharacters(in: .whitespaces).isEmpty { body["username"] = username.trimmingCharacters(in: .whitespaces) }
        let r = try await API.shared.post("/api/auth/login", body)
        guard let tok = r["token"].string, !tok.isEmpty else { throw APIError(status: 0, message: "服务器未返回令牌") }
        Keychain.set(tok, for: "token")
        let u = r["user"]["username"].str(username)
        let ro = r["user"]["role"].str("user")
        UserDefaults.standard.set(u, forKey: "username")
        UserDefaults.standard.set(ro, forKey: "role")
        Prefs.lastUsername = username
        self.username = u
        self.role = ro
        self.token = tok
        Notifier.requestPermissionIfNeeded()
        startLive()
    }

    func register(server: String, username: String, password: String, displayName: String) async throws {
        let s = API.normalize(server)
        Prefs.server = s
        self.server = s
        try await API.shared.post("/api/auth/register", ["username": username, "password": password, "displayName": displayName])
    }

    func verify() async {
        guard token != nil else { return }
        do {
            let r = try await API.shared.get("/api/auth/verify")
            if r["valid"].bool {
                username = r["user"]["username"].str(username)
                role = r["user"]["role"].str(role)
                UserDefaults.standard.set(username, forKey: "username")
                UserDefaults.standard.set(role, forKey: "role")
            }
        } catch let e as APIError where e.status == 401 {
            expire()
        } catch {}
    }

    func logout() async {
        _ = try? await API.shared.post("/api/auth/logout")
        Keychain.set(nil, for: "token")
        API.shared.vaultToken = nil
        token = nil
        stopLive()
    }

    func startLive() {
        globalSSE.onState = { [weak self] ok in self?.liveConnected = ok }
        globalSSE.start(path: "/api/sse/global") { [weak self] type, data in
            guard let self = self else { return }
            if type == "connected" { self.liveConnected = true; return }
            let ev = LiveEvent(type: type, data: data)
            self.liveEvents.insert(ev, at: 0)
            if self.liveEvents.count > 50 { self.liveEvents.removeLast(self.liveEvents.count - 50) }
            if type == "alert" {
                Haptics.warning()
                self.banner = ev
                Notifier.notifyLiveAlert(data)
                Task { await self.refreshAlertCount() }
            } else if type == "cookie-status" {
                self.banner = ev
            }
        }
    }

    func stopLive() {
        globalSSE.stop()
        liveConnected = false
    }

    func refreshAlertCount() async {
        if let r = try? await API.shared.get("/api/alerts/pending") {
            pendingAlertCount = r.array.count
        }
    }
}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
}
