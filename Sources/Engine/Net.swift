import Foundation
import CryptoKit

/// 原生 HTTP（不使用系统 Cookie 罐，Cookie 由 CookieVault 显式注入）
enum Net {
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let pcUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 40
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpAdditionalHeaders = ["Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8"]
        return URLSession(configuration: c)
    }()

    struct Resp {
        let data: Data
        let status: Int
        let headers: [AnyHashable: Any]
        var text: String { Net.decode(data, contentType: headers["Content-Type"] as? String ?? "") }
        var json: JSON { JSON.parse(data) }
        /// Set-Cookie 键值
        var setCookies: [String: String] {
            var m: [String: String] = [:]
            if let raw = headers["Set-Cookie"] as? String {
                for part in raw.components(separatedBy: ", ") {
                    let kv = part.split(separator: ";").first.map(String.init) ?? ""
                    if let eq = kv.firstIndex(of: "=") { m[String(kv[..<eq]).trimmed] = String(kv[kv.index(after: eq)...]) }
                }
            }
            return m
        }
    }

    static func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil, timeout: Double = 20) async throws -> Resp {
        guard let u = URL(string: url) ?? URL(string: url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") else {
            throw EngineError(message: "无效地址")
        }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        if headers["User-Agent"] == nil { req.setValue(pcUA, forHTTPHeaderField: "User-Agent") }
        for (k, v) in headers where !v.isEmpty { req.setValue(v, forHTTPHeaderField: k) }
        do {
            let (d, r) = try await session.data(for: req)
            let h = r as? HTTPURLResponse
            return Resp(data: d, status: h?.statusCode ?? 0, headers: h?.allHeaderFields ?? [:])
        } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw EngineError(message: e.code == .timedOut ? "请求超时" : API.netMessage(e))
        }
    }

    static func json(_ url: String, headers: [String: String] = [:], timeout: Double = 20) async throws -> JSON {
        let r = try await request(url, headers: headers, timeout: timeout)
        if r.status == 403 || r.status == 412 { throw EngineError(message: "HTTP \(r.status) 被风控拦截") }
        if r.status >= 400 { throw EngineError(message: "HTTP \(r.status)") }
        return r.json
    }

    static func text(_ url: String, headers: [String: String] = [:], timeout: Double = 20) async throws -> String {
        let r = try await request(url, headers: headers, timeout: timeout)
        if r.status >= 400 { throw EngineError(message: "HTTP \(r.status)") }
        return r.text
    }

    static func decode(_ d: Data, contentType: String) -> String {
        let ct = contentType.lowercased()
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if ct.contains("gbk") || ct.contains("gb2312") || ct.contains("gb18030") { return String(data: d, encoding: gbk) ?? String(decoding: d, as: UTF8.self) }
        if let s = String(data: d, encoding: .utf8) {
            if let m = Rx.first("charset=[\"']?([\\w-]+)", String(s.prefix(2000)), .caseInsensitive), m[1].lowercased().hasPrefix("gb") {
                return String(data: d, encoding: gbk) ?? s
            }
            return s
        }
        return String(data: d, encoding: gbk) ?? String(decoding: d, as: UTF8.self)
    }

    static func q(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func md5(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }

    static func htmlUnescape(_ s: String) -> String {
        var o = s
        for (a, b) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " "), ("<![CDATA[", ""), ("]]>", "")] {
            o = o.replacingOccurrences(of: a, with: b)
        }
        return o
    }
}

/// 各平台 Cookie（保存在 Keychain，按平台独立）
enum CookieVault {
    struct Def {
        let id: String, name: String, domain: String, required: [String], healthKey: String, validator: String
    }
    static let defs: [Def] = [
        Def(id: "weibo_mobile", name: "微博(移动端)", domain: ".weibo.cn", required: ["SUB", "SUBP"], healthKey: "微博", validator: "weibo"),
        Def(id: "weibo_pc", name: "微博(PC端)", domain: ".weibo.com", required: ["SUB", "SUBP"], healthKey: "微博", validator: "weibo"),
        Def(id: "zhihu", name: "知乎", domain: ".zhihu.com", required: ["z_c0", "d_c0"], healthKey: "知乎", validator: "zhihu"),
        Def(id: "xhs", name: "小红书", domain: ".xiaohongshu.com", required: ["a1", "web_session"], healthKey: "小红书", validator: "xhs"),
        Def(id: "douyin", name: "抖音", domain: ".douyin.com", required: ["sessionid", "ttwid"], healthKey: "抖音", validator: "douyin"),
        Def(id: "bilibili", name: "B站", domain: ".bilibili.com", required: ["SESSDATA"], healthKey: "B站", validator: "bilibili"),
        Def(id: "kuaishou", name: "快手", domain: ".kuaishou.com", required: ["did"], healthKey: "快手", validator: "kuaishou"),
        Def(id: "tieba", name: "百度贴吧", domain: ".baidu.com", required: ["BDUSS"], healthKey: "百度贴吧", validator: "tieba"),
        Def(id: "toutiao", name: "今日头条", domain: ".toutiao.com", required: ["sessionid"], healthKey: "今日头条", validator: "toutiao"),
        Def(id: "douban", name: "豆瓣", domain: ".douban.com", required: ["dbcl2"], healthKey: "豆瓣", validator: "douban"),
        Def(id: "twitter", name: "Twitter/X", domain: ".x.com", required: ["auth_token", "ct0"], healthKey: "Twitter", validator: "twitter"),
    ]
    static func def(_ id: String) -> Def? { defs.first { $0.id == id } }

    static func raw(_ id: String) -> String { Keychain.get("cookie." + id) ?? "" }

    static func parse(_ raw: String) -> [(String, String)] {
        var s = raw.trimmed
        if s.lowercased().hasPrefix("cookie:") { s = String(s.dropFirst(7)) }
        var pairs: [String] = []
        if s.contains(";") { pairs = s.split(separator: ";").map { String($0).trimmed } }
        else if s.contains("\n") { pairs = s.split(separator: "\n").map { String($0).trimmed } }
        else if s.contains("=") { pairs = [s] }
        var out: [(String, String)] = []
        for p in pairs where !p.isEmpty {
            // Netscape 行：domain \t flag \t path \t secure \t expiry \t name \t value
            let tabs = p.split(separator: "\t", omittingEmptySubsequences: false)
            if tabs.count >= 7 { out.append((String(tabs[5]), String(tabs[6]))); continue }
            guard let eq = p.firstIndex(of: "=") else { continue }
            let k = String(p[..<eq]).trimmed
            if k.isEmpty || k.hasPrefix("#") { continue }
            out.append((k, String(p[p.index(after: eq)...]).trimmed))
        }
        return out
    }

    static func dict(_ id: String) -> [String: String] {
        var m: [String: String] = [:]
        for (k, v) in parse(raw(id)) { m[k] = v }
        return m
    }

    static func header(_ id: String) -> String {
        var d = dict(id)
        if id == "weibo_mobile" && d.isEmpty { d = dict("weibo_pc") }
        if id == "weibo_pc" && d.isEmpty { d = dict("weibo_mobile") }
        return d.filter { $0.key != "_cleared" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    static func has(_ id: String) -> Bool { !header(id).isEmpty }

    /// 保存（返回有效条数）
    @discardableResult
    static func save(_ id: String, _ cookieString: String) throws -> Int {
        guard def(id) != nil else { throw APIError(status: 400, message: "无效的平台标识") }
        let pairs = parse(cookieString)
        if pairs.isEmpty { throw APIError(status: 400, message: "未解析到有效的Cookie键值对，请使用 name=value; name2=value2 或每行一个") }
        Keychain.set(pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; "), for: "cookie." + id)
        UserDefaults.standard.set(Date(), forKey: "cookieSaved." + id)
        if let d = def(id) {
            Store.shared.update("platform-health.json") { h in
                if h[d.healthKey].isObject { h[d.healthKey]["consecutiveFailures"] = 0; h[d.healthKey]["cookieExpired"] = false; h[d.healthKey]["lastError"] = nil }
            }
        }
        return pairs.count
    }

    static func clear(_ id: String) {
        Keychain.set(nil, for: "cookie." + id)
        UserDefaults.standard.removeObject(forKey: "cookieSaved." + id)
    }

    static func status(_ id: String) -> JSON {
        guard let d = def(id) else { return .null }
        let names = Set(dict(id).keys)
        var r: JSON = ["name": JSON(d.name), "file": "Keychain", "exists": false, "empty": true, "lastModified": nil, "ageHours": nil, "hasRequiredFields": false,
                       "missingFields": JSON(d.required), "expired": false, "expiresSoon": false, "healthy": true, "consecutiveFailures": 0, "status": "error", "statusText": "未登录"]
        if names.isEmpty { return r }
        r["exists"] = true; r["empty"] = false
        if let saved = UserDefaults.standard.object(forKey: "cookieSaved." + id) as? Date {
            r["lastModified"] = JSON(Tm.iso(saved))
            r["ageHours"] = JSON(Num.round1(Date().timeIntervalSince(saved) / 3600))
        }
        let missing = d.required.filter { !names.contains($0) }
        r["missingFields"] = JSON(missing)
        r["hasRequiredFields"] = JSON(missing.isEmpty)
        let h = Store.shared.read("platform-health.json")[d.healthKey]
        r["consecutiveFailures"] = JSON(h["consecutiveFailures"].int)
        r["healthy"] = JSON(!h["cookieExpired"].bool)
        if !missing.isEmpty { r["statusText"] = JSON("缺少" + missing.joined(separator: ",") + "字段") }
        else if r["ageHours"].num > 168 { r["status"] = "warning"; r["statusText"] = "超过7天未更新" }
        else { r["status"] = "ok"; r["statusText"] = "正常" }
        return r
    }

    static func allStatus() -> JSON {
        var p: [String: JSON] = [:]
        var err = 0, warn = 0
        for d in defs {
            let s = status(d.id)
            p[d.id] = s
            if s["status"].s == "error" { err += 1 } else if s["status"].s == "warning" { warn += 1 }
        }
        let overall = err > 0 ? "error" : warn > 0 ? "warning" : "ok"
        let text = err > 0 ? "\(err)个平台未登录或缺少字段" : warn > 0 ? "\(warn)个平台Cookie超过7天未更新" : "所有平台Cookie正常"
        return ["platforms": JSON(p), "overallStatus": JSON(overall), "overallText": JSON(text)]
    }

    /// 在线验证（cookie_validator.py）
    static func validate(_ validator: String) async -> JSON {
        func cookie(_ id: String) -> String { header(id) }
        do {
            switch validator {
            case "weibo":
                let ck = cookie("weibo_mobile")
                if ck.isEmpty { return ["valid": false, "error": "未登录"] }
                let j = try await Net.json("https://m.weibo.cn/api/config", headers: ["Cookie": ck, "User-Agent": Net.mobileUA, "Referer": "https://m.weibo.cn/"])
                if j["data"]["login"].bool { return ["valid": true, "uid": j["data"]["uid"], "name": j["data"]["user"]["screen_name"]] }
                return ["valid": false, "error": "登录已过期"]
            case "bilibili":
                let ck = cookie("bilibili")
                if ck.isEmpty { return ["valid": false, "error": "未登录"] }
                let j = try await Net.json("https://api.bilibili.com/x/web-interface/nav", headers: ["Cookie": ck, "Referer": "https://www.bilibili.com/"])
                if j["data"]["isLogin"].bool { return ["valid": true, "name": j["data"]["uname"], "uid": j["data"]["mid"]] }
                return ["valid": false, "error": "登录已过期"]
            case "zhihu":
                let ck = cookie("zhihu")
                if ck.isEmpty { return ["valid": false, "error": "未登录"] }
                let r = try await Net.request("https://www.zhihu.com/api/v4/me", headers: ["Cookie": ck, "Referer": "https://www.zhihu.com/"])
                let j = r.json
                if r.status == 200 && j["name"].truthy { return ["valid": true, "name": j["name"]] }
                return ["valid": false, "error": JSON(j["error"]["message"].str("登录已过期(\(r.status))"))]
            case "tieba":
                let ck = cookie("tieba")
                if ck.isEmpty { return ["valid": false, "error": "未登录"] }
                let j = try await Net.json("https://tieba.baidu.com/dc/common/tbs", headers: ["Cookie": ck, "Referer": "https://tieba.baidu.com/"])
                return j["is_login"].int == 1 ? ["valid": true, "name": "已登录"] : ["valid": false, "error": "BDUSS 无效或已过期"]
            case "douban":
                let ck = cookie("douban")
                if ck.isEmpty { return ["valid": nil, "warning": "未登录（豆瓣搜索可匿名使用）"] }
                return dict("douban")["dbcl2"] != nil ? ["valid": true, "name": "已登录"] : ["valid": false, "error": "缺少 dbcl2"]
            default:
                guard let d = defs.first(where: { $0.validator == validator }) else { return ["valid": nil, "warning": "未知平台"] }
                let names = Set(dict(d.id).keys)
                if names.isEmpty { return ["valid": false, "error": "未登录"] }
                let missing = d.required.filter { !names.contains($0) }
                if !missing.isEmpty { return ["valid": false, "error": JSON("缺少 " + missing.joined(separator: ","))] }
                return ["valid": true, "name": "字段齐全", "warning": "该平台需签名，无法离线深度验证，以实际采集为准"]
            }
        } catch {
            return ["valid": nil, "error": JSON(error.localizedDescription)]
        }
    }

    static func validateAll() async -> JSON {
        var out: [String: JSON] = [:]
        await withTaskGroup(of: (String, JSON).self) { g in
            for v in Set(defs.map { $0.validator }) { g.addTask { (v, await validate(v)) } }
            for await (k, v) in g { out[k] = v }
        }
        return ["results": JSON(out), "validatedAt": JSON(Tm.iso())]
    }

    /// 把保存的 Cookie 转成 HTTPCookie（注入 WebView）
    static func httpCookies(_ id: String) -> [HTTPCookie] {
        guard let d = def(id) else { return [] }
        return dict(id).compactMap { k, v in
            HTTPCookie(properties: [.domain: d.domain, .path: "/", .name: k, .value: v, .secure: "TRUE", .expires: Date().addingTimeInterval(86400 * 30)])
        }
    }
}
