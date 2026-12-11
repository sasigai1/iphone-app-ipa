import Foundation
import SwiftUI
import UserNotifications

/// 实时事件订阅（v2.0：订阅进程内 LocalBus，接口与 v1.0 的 SSE 客户端保持一致）
final class SSEClient {
    private var sub: UUID?
    var onState: ((Bool) -> Void)?

    func start(path: String, onEvent: @escaping (String, JSON) -> Void) {
        stop()
        var scope = "global"
        if let r = path.range(of: "/api/sse/keywords/") { scope = "kw:" + String(path[r.upperBound...]) }
        sub = LocalBus.shared.subscribe(scope: scope, onEvent)
        let cb = onState
        DispatchQueue.main.async { cb?(true) }
    }

    func stop() {
        if let s = sub { LocalBus.shared.unsubscribe(s) }
        sub = nil
    }

    deinit { stop() }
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
    @Published var liveEvents: [LiveEvent] = []
    @Published var liveConnected = false
    @Published var banner: LiveEvent?
    @Published var pendingAlertCount = 0
    @Published var routeSlug: String?
    @Published var selectedTab = 0

    private let globalSSE = SSEClient()

    /// v2.0 无后端登录：始终处于本机模式
    var loggedIn: Bool { true }
    var isAdmin: Bool { false }
    let username = "本机"
    let server = "本机引擎（无服务器）"

    init() {}

    func startLive() {
        globalSSE.onState = { [weak self] ok in self?.liveConnected = ok }
        globalSSE.start(path: "/api/sse/global") { [weak self] type, data in
            guard let self = self else { return }
            if type == "connected" { self.liveConnected = true; return }
            if type == "alert-written" { Task { await self.refreshAlertCount() }; return }
            let ev = LiveEvent(type: type, data: data)
            self.liveEvents.insert(ev, at: 0)
            if self.liveEvents.count > 50 { self.liveEvents.removeLast(self.liveEvents.count - 50) }
            if type == "alert" {
                Haptics.warning()
                self.banner = ev
                // 系统通知统一由 AlertChecker 按新预警去重后发送，避免前后台重复提醒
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
