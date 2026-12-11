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

enum Prefs {
    static let defaultServer = "https://sou.somenu.xyz"
    static var server: String {
        get { UserDefaults.standard.string(forKey: "serverURL") ?? defaultServer }
        set { UserDefaults.standard.set(newValue, forKey: "serverURL") }
    }
    static var lastUsername: String {
        get { UserDefaults.standard.string(forKey: "lastUsername") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "lastUsername") }
    }
}

final class API {
    static let shared = API()

    let session: URLSession
    let longSession: URLSession

    init() {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 45
        c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
        let l = URLSessionConfiguration.default
        l.timeoutIntervalForRequest = 300
        l.timeoutIntervalForResource = 1800
        longSession = URLSession(configuration: l)
    }

    var token: String? { Keychain.get("token") }
    var vaultToken: String?

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { s = Prefs.defaultServer }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    var base: String { API.normalize(Prefs.server) }

    func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        let encPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        guard var comps = URLComponents(string: base + encPath) else { throw APIError(status: 0, message: "服务器地址无效") }
        if !query.isEmpty {
            comps.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let u = comps.url else { throw APIError(status: 0, message: "服务器地址无效") }
        return u
    }

    func makeRequest(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, vault: Bool = false) throws -> URLRequest {
        var req = URLRequest(url: try url(path, query))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let t = token { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if vault, let v = vaultToken { req.setValue(v, forHTTPHeaderField: "x-vault-token") }
        if let b = body {
            req.httpBody = try JSONSerialization.data(withJSONObject: b, options: [])
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    @discardableResult
    func send(_ req: URLRequest, long: Bool = false) async throws -> JSON {
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await (long ? longSession : session).data(for: req)
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw APIError(status: 0, message: API.netMessage(e))
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = JSON.parse(data)
        if code >= 200 && code < 300 { return json }
        var msg = json["error"].str(json["message"].str(""))
        if msg.isEmpty {
            switch code {
            case 401: msg = "未登录或会话已过期"
            case 403: msg = "无权限"
            case 404: msg = "接口不存在 (404)，请确认服务器版本"
            case 429: msg = "请求过于频繁，请稍后再试"
            case 502, 503, 504: msg = "服务器暂不可用 (\(code))"
            default: msg = "请求失败 (\(code))"
            }
        }
        let p = req.url?.path ?? ""
        if code == 401 && !p.contains("/api/auth/login") && !p.contains("/api/hidden-drive") && !p.contains("/api/auth/register") {
            NotificationCenter.default.post(name: .sessionExpired, object: nil)
        }
        throw APIError(status: code, message: msg)
    }

    static func netMessage(_ e: URLError) -> String {
        switch e.code {
        case .notConnectedToInternet: return "网络未连接"
        case .timedOut: return "请求超时"
        case .cannotFindHost, .dnsLookupFailed: return "找不到服务器，请检查地址"
        case .cannotConnectToHost: return "无法连接服务器"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "HTTPS 证书校验失败"
        case .appTransportSecurityRequiresSecureConnection: return "需要 HTTPS"
        default: return e.localizedDescription
        }
    }

    // MARK: 便捷方法
    func get(_ path: String, _ query: [String: String] = [:], long: Bool = false) async throws -> JSON {
        try await send(try makeRequest("GET", path, query: query), long: long)
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any] = [:], long: Bool = false) async throws -> JSON {
        try await send(try makeRequest("POST", path, body: body), long: long)
    }

    @discardableResult
    func delete(_ path: String) async throws -> JSON {
        try await send(try makeRequest("DELETE", path))
    }

    /// 并发请求多个接口；单个失败不影响其它（失败项为 {"__error": msg}）
    func many(_ paths: [String: String]) async throws -> JSON {
        var out: [String: JSON] = [:]
        var firstError: Error?
        await withTaskGroup(of: (String, JSON?, Error?).self) { g in
            for (k, p) in paths {
                g.addTask {
                    do {
                        let comps = p.split(separator: "?", maxSplits: 1).map(String.init)
                        var q: [String: String] = [:]
                        if comps.count == 2 {
                            for pair in comps[1].split(separator: "&") {
                                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                                if kv.count == 2 { q[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
                            }
                        }
                        let j = try await self.get(comps[0], q)
                        return (k, j, nil)
                    } catch {
                        return (k, nil, error)
                    }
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

    // MARK: 云盘
    func vaultGet(_ path: String, _ query: [String: String] = [:]) async throws -> JSON {
        try await send(try makeRequest("GET", path, query: query, vault: true))
    }

    func vaultPost(_ path: String, _ body: [String: Any]) async throws -> JSON {
        try await send(try makeRequest("POST", path, body: body, vault: true))
    }

    func vaultDownload(path: String) async throws -> URL {
        let req = try makeRequest("GET", "/api/hidden-drive/download", query: ["path": path], vault: true)
        let (tmp, resp) = try await longSession.download(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            let d = (try? Data(contentsOf: tmp)) ?? Data()
            throw APIError(status: code, message: JSON.parse(d)["error"].str("下载失败 (\(code))"))
        }
        let name = (path as NSString).lastPathComponent
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drive", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(name.isEmpty ? "file" : name)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    func vaultUpload(fileURL: URL, toPath: String) async throws -> JSON {
        var req = try makeRequest("POST", "/api/hidden-drive/upload", vault: true)
        let boundary = "YQBoundary\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let fileData = try Data(contentsOf: fileURL)
        var body = Data()
        func add(_ s: String) { body.append(s.data(using: .utf8)!) }
        add("--\(boundary)\r\n")
        add("Content-Disposition: form-data; name=\"path\"\r\n\r\n")
        add("\(toPath)\r\n")
        add("--\(boundary)\r\n")
        let fname = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        add("Content-Disposition: form-data; name=\"file\"; filename=\"\(fname)\"\r\n")
        add("Content-Type: application/octet-stream\r\n\r\n")
        body.append(fileData)
        add("\r\n--\(boundary)--\r\n")
        req.httpBody = body
        return try await send(req, long: true)
    }
}

/// 后端渠道定义
enum Channels {
    static let all: [String] = ["weibo", "zhihu", "xhs", "douyin", "twitter", "news", "tieba", "bilibili", "wechat", "kuaishou", "douban", "toutiao"]
    static let names: [String: String] = [
        "weibo": "微博", "zhihu": "知乎", "xhs": "小红书", "douyin": "抖音", "twitter": "Twitter", "news": "新闻",
        "tieba": "百度贴吧", "bilibili": "B站", "wechat": "微信公众号", "kuaishou": "快手", "douban": "豆瓣", "toutiao": "今日头条"
    ]
    static func name(_ id: String) -> String { names[id] ?? id }
}
