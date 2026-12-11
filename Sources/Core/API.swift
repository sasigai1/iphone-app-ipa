import Foundation
import Security

enum Keychain {
    private static let service = "com.sasigai1.yuqing"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        guard let v = value, let data = v.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        guard st == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

struct APIError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

extension Notification.Name {
    static let sessionExpired = Notification.Name("yuqing.sessionExpired")
}

/// v2.0：所有“接口”都在本机计算（LocalServer），不再有后端服务器
final class API {
    static let shared = API()

    static func netMessage(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet: return "网络未连接"
        case .timedOut: return "请求超时"
        case .cannotFindHost, .dnsLookupFailed: return "找不到主机"
        case .cannotConnectToHost: return "无法连接"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate: return "HTTPS 证书校验失败"
        case .networkConnectionLost: return "网络连接中断"
        default: return e.localizedDescription
        }
    }

    private func call(_ method: String, _ path: String, _ query: [String: String], _ body: [String: Any]) async throws -> JSON {
        var q = query
        if let i = path.firstIndex(of: "?") {
            for pair in path[path.index(after: i)...].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { q[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
            }
        }
        do {
            return try await LocalServer.handle(method, path, query: q, body: JSON.from(body))
        } catch let e as APIError {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError(status: 500, message: error.localizedDescription)
        }
    }

    // MARK: 便捷方法（签名与 v1.0 保持一致，界面无需改动）
    func get(_ path: String, _ query: [String: String] = [:], long: Bool = false) async throws -> JSON {
        try await call("GET", path, query, [:])
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any] = [:], long: Bool = false) async throws -> JSON {
        try await call("POST", path, [:], body)
    }

    @discardableResult
    func delete(_ path: String) async throws -> JSON {
        try await call("DELETE", path, [:], [:])
    }

    /// 并发请求多个“接口”；单个失败不影响其它（失败项为 {"__error": msg}）
    func many(_ paths: [String: String]) async throws -> JSON {
        var out: [String: JSON] = [:]
        var firstError: Error?
        await withTaskGroup(of: (String, JSON?, Error?).self) { g in
            for (k, p) in paths {
                g.addTask {
                    do { return (k, try await self.get(p), nil) } catch { return (k, nil, error) }
                }
            }
            for await (k, j, e) in g {
                if let j = j { out[k] = j } else {
                    out[k] = .object(["__error": .string(e?.localizedDescription ?? "失败")])
                    if firstError == nil { firstError = e }
                }
            }
        }
        let okCount = out.values.filter { $0["__error"].isNull }.count
        if okCount == 0, let e = firstError { throw e }
        return .object(out)
    }
}

/// 采集渠道定义
enum Channels {
    static let all: [String] = ["weibo", "zhihu", "xhs", "douyin", "twitter", "news", "tieba", "bilibili", "wechat", "kuaishou", "douban", "toutiao"]
    static let names: [String: String] = [
        "weibo": "微博", "zhihu": "知乎", "xhs": "小红书", "douyin": "抖音", "twitter": "Twitter", "news": "新闻",
        "tieba": "百度贴吧", "bilibili": "B站", "wechat": "微信公众号", "kuaishou": "快手", "douban": "豆瓣", "toutiao": "今日头条"
    ]
    static func name(_ id: String) -> String { names[id] ?? id }
}
