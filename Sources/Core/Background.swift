import Foundation
import BackgroundTasks
import UserNotifications
import UIKit

enum NotifPrefs {
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "notifEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "notifEnabled") }
    }
    static var p0Only: Bool {
        get { UserDefaults.standard.bool(forKey: "notifP0Only") }
        set { UserDefaults.standard.set(newValue, forKey: "notifP0Only") }
    }
    static var backgroundCheck: Bool {
        get { UserDefaults.standard.object(forKey: "bgCheck") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "bgCheck") }
    }
    static var seenKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "seenAlertKeys") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.prefix(500)), forKey: "seenAlertKeys") }
    }
    static var lastCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastAlertCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastAlertCheck") }
    }
    static var initialized: Bool {
        get { UserDefaults.standard.bool(forKey: "seenInit") }
        set { UserDefaults.standard.set(newValue, forKey: "seenInit") }
    }
}

enum Notifier {
    static func requestPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func post(id: String, title: String, body: String, critical: Bool) {
        guard NotifPrefs.enabled else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if #available(iOS 15.0, *) { c.interruptionLevel = critical ? .timeSensitive : .active }
        let req = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    static func notifyLiveAlert(_ data: JSON) {
        guard NotifPrefs.enabled else { return }
        // App 在前台时由横幅展示；非活跃时推送系统通知
        if UIApplication.shared.applicationState == .active { return }
        post(id: "live-\(data["slug"].str())-\(Date().timeIntervalSince1970)",
             title: "🚨 \(data["name"].str("舆情")) · \(data["level"].str("P0")) 预警",
             body: "新增 \(data["count"].int) 条高优先级内容，置信度 \(data["confidence"].str("—"))",
             critical: true)
    }

    static func test() {
        post(id: "test-\(Date().timeIntervalSince1970)", title: "舆情哨兵", body: "通知已开启，本机引擎发现 P0 / 新预警时会提醒你。", critical: false)
    }
}

enum AlertChecker {
    static let taskID = "com.sasigai1.yuqing.refresh"

    /// 拉取待处理预警并对新增项发本地通知，返回新增条数
    @discardableResult
    static func check(notify: Bool = true) async -> Int {
        guard let list = try? await API.shared.get("/api/alerts/pending") else { return 0 }
        let alerts = list.array
        var seen = NotifPrefs.seenKeys
        let firstRun = !NotifPrefs.initialized
        var newOnes: [JSON] = []
        for a in alerts {
            let key = a["alertKey"].str(a["clusterKey"].str(a["slug"].str() + a["createdAt"].str()))
            if !seen.contains(key) {
                seen.insert(key)
                newOnes.append(a)
            }
        }
        NotifPrefs.seenKeys = seen
        NotifPrefs.initialized = true
        NotifPrefs.lastCheck = Date()
        await MainActor.run { UIApplication.shared.applicationIconBadgeNumber = NotifPrefs.enabled ? alerts.count : 0 }
        if firstRun || !notify { return newOnes.count }
        let toNotify = newOnes.filter { a in
            let p0 = a["priority"]["P0"].int > 0 || a["status"].str() == "alert"
            return NotifPrefs.p0Only ? p0 : true
        }
        for a in toNotify.prefix(5) {
            let p0 = a["priority"]["P0"].int
            let title = p0 > 0 ? "🚨 \(a["name"].str("关键词")) · P0 预警" : "⚠️ \(a["name"].str("关键词")) · \(a["statusText"].str("新预警"))"
            Notifier.post(id: a["alertKey"].str(UUID().uuidString), title: title, body: a["summary"].str(a["statusText"].str()), critical: p0 > 0)
        }
        if toNotify.count > 5 {
            Notifier.post(id: "more-\(Date().timeIntervalSince1970)", title: "舆情哨兵", body: "另有 \(toNotify.count - 5) 条新预警，打开 App 查看", critical: false)
        }
        return newOnes.count
    }

    static let processingID = "com.sasigai1.yuqing.collect"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let t = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            handle(t, budget: 25)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: processingID, using: nil) { task in
            handle(task, budget: 240)
        }
    }

    static func schedule() {
        guard NotifPrefs.backgroundCheck else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: processingID)
            return
        }
        let req = BGAppRefreshTaskRequest(identifier: taskID)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(req)
        let p = BGProcessingTaskRequest(identifier: processingID)
        p.requiresNetworkConnectivity = true
        p.requiresExternalPower = false
        p.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(p)
    }

    /// 后台：执行到期关键词的原生采集（WebView 类平台在后台跳过），再检查新预警并推送本地通知
    static func handle(_ task: BGTask, budget: Double) {
        schedule()
        let work = Task.detached {
            let n = budget < 60 ? 1 : 4
            _ = await Engine.tick(maxJobs: n)
            await check()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
            Task { await check() }
            task.setTaskCompleted(success: false)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AlertChecker.register()
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        NotificationCenter.default.post(name: .openAlerts, object: nil)
        completionHandler()
    }
}

extension Notification.Name {
    static let openAlerts = Notification.Name("yuqing.openAlerts")
}
