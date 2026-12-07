import Foundation

enum NetError: Error, LocalizedError {
    case badURL(String)
    case http(Int)
    case empty
    case message(String)
    var errorDescription: String? {
        switch self {
        case .badURL(let u): return "地址无效：\(u)"
        case .http(let c): return "服务器返回 \(c)"
        case .empty: return "没有获取到内容"
        case .message(let m): return m
        }
    }
}

struct HttpResponse {
    let body: String
    let url: String
}

struct RequestSpec {
    var url: String
    var method: String = "GET"
    var body: String? = nil
    var headers: [String: String] = [:]
    var charset: String? = nil
}

final class Net {
    static let shared = Net()
    let session: URLSession
    static let defaultUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    init() {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 40
        c.httpCookieStorage = .shared
        c.httpShouldSetCookies = true
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: c)
    }

    static let urlAllowed: CharacterSet = {
        var s = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        s.insert(charactersIn: "-._~:/?#[]@!$&'()*+,;=%")
        return s
    }()

    static func makeURL(_ s: String) -> URL? {
        let t = s.trimmed
        if let u = URL(string: t), u.scheme != nil { return u }
        if let enc = t.addingPercentEncoding(withAllowedCharacters: urlAllowed), let u = URL(string: enc) { return u }
        return nil
    }

    func buildRequest(_ spec: RequestSpec) throws -> URLRequest {
        guard let u = Net.makeURL(spec.url) else { throw NetError.badURL(spec.url) }
        var req = URLRequest(url: u)
        req.httpMethod = spec.method.uppercased()
        req.setValue(Net.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in spec.headers { req.setValue(v, forHTTPHeaderField: k) }
        if let b = spec.body {
            req.httpBody = b.data(using: .utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                let t = b.trimmed
                if t.hasPrefix("{") || t.hasPrefix("[") {
                    req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                } else {
                    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            }
        }
        return req
    }

    func fetch(_ spec: RequestSpec) async throws -> HttpResponse {
        let req = try buildRequest(spec)
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw NetError.http(h.statusCode) }
        let text = Net.decode(data, hint: spec.charset ?? resp.textEncodingName)
        return HttpResponse(body: text, url: resp.url?.absoluteString ?? spec.url)
    }

    func fetchData(_ url: String) async throws -> Data {
        let req = try buildRequest(RequestSpec(url: url))
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw NetError.http(h.statusCode) }
        return data
    }

    /// Blocking fetch, used only from JavaScript bridges (never on the main thread).
    func fetchSync(_ spec: RequestSpec) -> String {
        guard let req = try? buildRequest(spec) else { return "" }
        let sem = DispatchSemaphore(value: 0)
        var out = ""
        let task = session.dataTask(with: req) { data, resp, _ in
            if let data = data { out = Net.decode(data, hint: spec.charset ?? resp?.textEncodingName) }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 20)
        return out
    }

    // MARK: charset

    static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    static let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))

    static func encoding(for name: String?) -> String.Encoding? {
        guard let n = name?.lowercased().trimmed, !n.isEmpty else { return nil }
        if n.contains("gb") { return gb18030 }
        if n.contains("big5") { return big5 }
        if n.contains("utf-8") || n.contains("utf8") { return .utf8 }
        if n.contains("iso-8859") || n.contains("latin") { return .isoLatin1 }
        return nil
    }

    static func decode(_ data: Data, hint: String?) -> String {
        // meta sniff first when header is absent
        let head = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        var sniffed: String? = nil
        if let r = head.range(of: "charset=") {
            var rest = head[r.upperBound...].drop(while: { $0 == "\"" || $0 == "'" || $0 == " " })
            var name = ""
            while let ch = rest.first, ch.isLetter || ch.isNumber || ch == "-" || ch == "_" { name.append(ch); rest = rest.dropFirst() }
            sniffed = name
        }
        let candidates = [hint, sniffed]
        for c in candidates {
            if let e = encoding(for: c), let s = String(data: data, encoding: e) { return s }
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: gb18030) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~".utf8)

    static func percentEncode(_ s: String, charset: String?) -> String {
        let enc = encoding(for: charset) ?? .utf8
        guard let data = s.data(using: enc) ?? s.data(using: .utf8) else { return s }
        var out = ""
        for b in data {
            if unreserved.contains(b) { out.append(Character(UnicodeScalar(b))) }
            else { out += String(format: "%%%02X", b) }
        }
        return out
    }
}
