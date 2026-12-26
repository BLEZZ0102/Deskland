import AppKit
import WebKit
import UniformTypeIdentifiers

// 页面加载与通信：
//  · deskland://app/…   → prototype 目录（相当于 Windows 版的 https://app.local/）
//  · deskland://share/… → 分享图片 / 动画所在目录（相当于 https://share.local/），支持 Range，<video> 可以拖动播放
//  · 在页面脚本运行前注入 window.chrome.webview 的同名接口，主题页面和设置页不用为 macOS 改通信代码

final class PageSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "deskland"
    private var stopped = Set<ObjectIdentifier>()

    private static let types: [String: String] = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8", "json": "application/json; charset=utf-8", "png": "image/png",
        "webp": "image/webp", "jpg": "image/jpeg", "jpeg": "image/jpeg", "svg": "image/svg+xml", "gif": "image/gif",
        "mp4": "video/mp4", "webm": "video/webm", "wasm": "application/wasm", "ico": "image/x-icon", "woff2": "font/woff2",
    ]

    private func root(for host: String) -> URL? {
        switch host {
        case "app": return Paths.pageDir
        case "share": return Paths.shareDir
        default: return nil
        }
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let host = url.host, let root = root(for: host) else {
            return fail(task, 404)
        }
        let rel = url.path.removingPercentEncoding ?? url.path
        let file = root.appendingPathComponent(String(rel.drop(while: { $0 == "/" }))).standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard file.path.hasPrefix(rootPath + "/") || file.path == rootPath,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            return fail(task, 404)
        }
        let ext = file.pathExtension.lowercased()
        let type = PageSchemeHandler.types[ext] ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        var headers = ["Content-Type": type, "Cache-Control": "no-store", "Accept-Ranges": "bytes", "Access-Control-Allow-Origin": "*"]
        var status = 200, body = data
        if let range = task.request.value(forHTTPHeaderField: "Range"), let r = PageSchemeHandler.parseRange(range, count: data.count) {
            status = 206
            body = data.subdata(in: r)
            headers["Content-Range"] = "bytes \(r.lowerBound)-\(r.upperBound - 1)/\(data.count)"
        }
        headers["Content-Length"] = String(body.count)
        let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        guard !stopped.contains(ObjectIdentifier(task)) else { return }
        task.didReceive(resp)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }

    private func fail(_ task: WKURLSchemeTask, _ code: Int) {
        let resp = HTTPURLResponse(url: task.request.url ?? URL(string: "deskland://app/")!, statusCode: code, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "text/plain", "Content-Length": "9"])!
        task.didReceive(resp)
        task.didReceive("not found".data(using: .utf8)!)
        task.didFinish()
    }

    static func parseRange(_ header: String, count: Int) -> Range<Int>? {
        guard count > 0, header.hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        var start: Int, end: Int
        if parts[0].isEmpty {                                   // bytes=-500：最后 500 字节
            guard let n = Int(parts[1]), n > 0 else { return nil }
            start = max(0, count - n); end = count - 1
        } else {
            guard let s = Int(parts[0]) else { return nil }
            start = s
            end = parts[1].isEmpty ? count - 1 : min(Int(parts[1]) ?? count - 1, count - 1)
        }
        guard start <= end, start < count else { return nil }
        return start..<(end + 1)
    }
}

/// 弱引用转发，避免 WKUserContentController 持有窗口造成循环引用
final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

enum WebBridge {
    static let handlerName = "deskland"

    // WebView2 的 window.chrome.webview：postMessage(字符串) 发给宿主；addEventListener('message') 收宿主的字符串（ev.data）
    static let shim = """
    (function () {
      if (window.chrome && window.chrome.webview && window.chrome.webview.__deskland) return;
      var listeners = [];
      window.__desklandOS = 'mac';
      window.chrome = window.chrome || {};
      window.chrome.webview = {
        __deskland: true,
        postMessage: function (m) { window.webkit.messageHandlers.deskland.postMessage(typeof m === 'string' ? m : JSON.stringify(m)); },
        addEventListener: function (type, fn) { if (type === 'message' && typeof fn === 'function') listeners.push(fn); },
        removeEventListener: function (type, fn) { var i = listeners.indexOf(fn); if (i >= 0) listeners.splice(i, 1); }
      };
      // 页面脚本出错时写进宿主日志（host.log），方便排查
      var report = function (msg) { try { window.webkit.messageHandlers.deskland.postMessage('__log|' + location.pathname + ' ' + msg); } catch (e) {} };
      window.addEventListener('error', function (e) { report((e.message || 'error') + ' @' + (e.filename || '') + ':' + (e.lineno || 0)); });
      window.addEventListener('unhandledrejection', function (e) { report('unhandled rejection: ' + (e.reason && (e.reason.stack || e.reason.message) || e.reason)); });
      window.__desklandDeliver = function (s) {
        var ev = { data: s };
        listeners.slice().forEach(function (fn) { try { fn(ev); } catch (e) { console.error(e); } });
      };
    })();
    """

    static func makeConfiguration(handler: WKScriptMessageHandler, scheme: PageSchemeHandler) -> WKWebViewConfiguration {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(scheme, forURLScheme: PageSchemeHandler.scheme)
        cfg.userContentController.addUserScript(WKUserScript(source: shim, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.add(WeakMessageProxy(handler), name: handlerName)
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.suppressesIncrementalRendering = false
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        cfg.websiteDataStore = .nonPersistent()                     // 不留缓存：主题改完"重新载入"就是新的
        return cfg
    }

    /// 把一条字符串消息发给页面（等同 WebView2 的 PostWebMessageAsString）
    static func post(_ web: WKWebView?, _ message: String) {
        guard let web else { return }
        let literal = JSON.stringify(message)
        web.evaluateJavaScript("window.__desklandDeliver && window.__desklandDeliver(\(literal))", completionHandler: nil)
    }

    static func url(_ page: String, query: [URLQueryItem] = []) -> URL {
        var c = URLComponents()
        c.scheme = PageSchemeHandler.scheme
        c.host = "app"
        c.path = "/" + page
        if !query.isEmpty { c.queryItems = query }
        return c.url!
    }
}
