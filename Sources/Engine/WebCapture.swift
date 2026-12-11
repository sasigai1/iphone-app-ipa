import Foundation
import WebKit
import UIKit

/// 在隐藏 WKWebView 中打开平台自己的搜索页：
/// 1) 注入脚本拦截页面自身发出的 fetch/XHR 响应（平台 JS 自带 x-s / a_bogus 等签名，无需在 Swift 复现）
/// 2) 若接口拦截失败，执行 DOM 解析脚本作为降级
@MainActor
final class WebCapture: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    struct Output { var captured: [(url: String, body: JSON)] = []; var dom: JSON = .null; var finalURL = ""; var title = "" }

    private var webView: WKWebView?
    private var captured: [(url: String, body: JSON)] = []
    private var loaded = false
    private let patterns: [String]

    static let hookJS = """
    (function(){
      if (window.__yqHooked) return; window.__yqHooked = true;
      var P = window.__yqPatterns || [];
      function hit(u){ try { u = String(u||''); for (var i=0;i<P.length;i++){ if (u.indexOf(P[i]) >= 0) return true; } } catch(e){} return false; }
      function send(u, t){ try { if (!t || t.length < 2) return; window.webkit.messageHandlers.yq.postMessage({url: String(u), body: String(t).slice(0, 3000000)}); } catch(e){} }
      var of = window.fetch;
      if (of) {
        window.fetch = function(input, init){
          var u = (typeof input === 'string') ? input : (input && input.url) || '';
          return of.apply(this, arguments).then(function(resp){
            try { if (hit(u) || hit(resp.url)) { resp.clone().text().then(function(t){ send(resp.url || u, t); }).catch(function(){}); } } catch(e){}
            return resp;
          });
        };
      }
      var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(m, u){ this.__yqu = u; return oo.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function(){
        var x = this;
        x.addEventListener('load', function(){
          try {
            var u = x.responseURL || x.__yqu || '';
            if (hit(u)) {
              var t = '';
              if (x.responseType === '' || x.responseType === 'text') t = x.responseText;
              else if (x.responseType === 'json') t = JSON.stringify(x.response);
              send(u, t);
            }
          } catch(e){}
        });
        return os.apply(this, arguments);
      };
    })();
    """

    init(patterns: [String]) { self.patterns = patterns }

    /// 运行一次抓取
    static func run(url: String, siteID: String?, cookieID: String?, patterns: [String], domScript: String?, desktop: Bool = true,
                    timeout: Double = 25, minCaptures: Int = 1, settle: Double = 2.5, scrolls: Int = 1) async -> Output {
        let cap = WebCapture(patterns: patterns)
        return await cap.start(url: url, siteID: siteID, cookieID: cookieID, domScript: domScript, desktop: desktop, timeout: timeout, minCaptures: minCaptures, settle: settle, scrolls: scrolls)
    }

    private func start(url: String, siteID: String?, cookieID: String?, domScript: String?, desktop: Bool, timeout: Double, minCaptures: Int, settle: Double, scrolls: Int) async -> Output {
        let cfg = WKWebViewConfiguration()
        let site = siteID.flatMap { CookieSite.site($0) }
        let store = site?.dataStore() ?? .nonPersistent()
        cfg.websiteDataStore = store
        let prefs = WKWebpagePreferences()
        prefs.preferredContentMode = desktop ? .desktop : .mobile
        cfg.defaultWebpagePreferences = prefs
        cfg.mediaTypesRequiringUserActionForPlayback = .all
        let ucc = WKUserContentController()
        let pjson = String(data: (try? JSONSerialization.data(withJSONObject: patterns)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        ucc.addUserScript(WKUserScript(source: "window.__yqPatterns = \(pjson);" + WebCapture.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.add(WeakHandler(self), name: "yq")
        cfg.userContentController = ucc

        if let cid = cookieID {
            for c in CookieVault.httpCookies(cid) { await store.httpCookieStore.setCookieAsync(c) }
        }

        let bounds = UIScreen.main.bounds
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: desktop ? 1280 : bounds.width, height: max(800, bounds.height)), configuration: cfg)
        wv.customUserAgent = desktop ? CookieSite.desktopUA : CookieSite.mobileUA
        wv.navigationDelegate = self
        wv.alpha = 0.01
        wv.isUserInteractionEnabled = false
        if let win = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first {
            win.insertSubview(wv, at: 0)
        }
        webView = wv
        guard let u = URL(string: url) else { return Output() }
        wv.load(URLRequest(url: u))

        let begin = Date()
        var firstCaptureAt: Date?
        var scrolled = 0
        while Date().timeIntervalSince(begin) < timeout {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { break }
            if captured.count >= minCaptures && firstCaptureAt == nil { firstCaptureAt = Date() }
            if let f = firstCaptureAt, Date().timeIntervalSince(f) > settle { break }
            if loaded && scrolled < scrolls && Date().timeIntervalSince(begin) > 4 + Double(scrolled) * 3 {
                scrolled += 1
                _ = await evalJS(wv, "window.scrollTo(0, document.body.scrollHeight); 1")
            }
            // 没有拦截目标时，页面加载完成 + 稳定后即可结束
            if patterns.isEmpty && loaded && Date().timeIntervalSince(begin) > settle + 2 { break }
        }
        var out = Output()
        out.captured = captured
        out.finalURL = wv.url?.absoluteString ?? ""
        out.title = wv.title ?? ""
        if let js = domScript, let s = await evalJS(wv, js) as? String {
            out.dom = JSON.parse(Data(s.utf8))
        }
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.configuration.userContentController.removeScriptMessageHandler(forName: "yq")
        wv.removeFromSuperview()
        webView = nil
        return out
    }

    private func evalJS(_ wv: WKWebView, _ js: String) async -> Any? {
        await withCheckedContinuation { (k: CheckedContinuation<Any?, Never>) in
            wv.evaluateJavaScript(js) { r, _ in k.resume(returning: r) }
        }
    }

    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let u = d["url"] as? String, let b = d["body"] as? String else { return }
        let j = JSON.parse(Data(b.utf8))
        Task { @MainActor in self.captured.append((url: u, body: j)) }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.loaded = true }
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let s = navigationAction.request.url?.scheme?.lowercased(), !["http", "https", "about", "data", "blob"].contains(s) {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
}

/// 防止 WKUserContentController 强引用循环
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(u, didReceive: m) }
}

extension WKHTTPCookieStore {
    func setCookieAsync(_ c: HTTPCookie) async {
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in setCookie(c) { k.resume() } }
    }
}
