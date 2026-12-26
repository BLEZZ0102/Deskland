import AppKit
import WebKit

// 设置窗口：加载 prototype/settings.html，消息交给 AppController（对应 Windows 版 SettingsForm）
final class SettingsWindowController: NSObject, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let window: NSWindow
    private let web: WKWebView
    private let scheme = PageSchemeHandler()
    private let holder = Holder()                       // 消息转发对象：WeakMessageProxy 只弱引用它，这里必须强持有
    var onMessage: ((String) -> Void)?
    var onClose: (() -> Void)?

    override init() {
        let size = NSSize(width: 1120, height: 800)
        let visible = NSScreen.screens.first?.visibleFrame.size ?? size
        let fit = NSSize(width: min(size.width, visible.width - 40), height: min(size.height, visible.height - 40))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: fit),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = AppInfo.name
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: min(940, fit.width), height: min(680, fit.height))
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // 和 settings.html 的底色一致：浅色 #ffffff / 深色 #171717
        window.backgroundColor = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0x17 / 255.0, alpha: 1) : .white
        }
        let cfg = WebBridge.makeConfiguration(handler: holder, scheme: scheme)
        web = WKWebView(frame: window.contentLayoutRect, configuration: cfg)
        super.init()
        holder.target = self
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        if #available(macOS 13.3, *) { web.isInspectable = true }
        // 内容放在标题栏下面，避免页面顶栏被红绿灯按钮压住
        let container = NSView(frame: NSRect(origin: .zero, size: fit))
        container.autoresizingMask = [.width, .height]
        window.contentView = container
        let titleH = window.frame.height - window.contentLayoutRect.height
        web.frame = NSRect(x: 0, y: 0, width: fit.width, height: fit.height - titleH)
        container.addSubview(web)
        window.delegate = self
        window.center()
        let v = AppInfo.version.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "0"
        web.load(URLRequest(url: WebBridge.url("settings.html", query: [URLQueryItem(name: "v", value: v)])))
        Log.write("打开设置窗口")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func post(_ json: String) { WebBridge.post(web, json) }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let s = m.body as? String else { return }
        if s.hasPrefix("__log|") { Log.write("设置页面：" + s.dropFirst(6)); return }
        onMessage?(s)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { Log.write("设置页面加载失败：\(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { Log.write("设置页面加载失败：\(error)") }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { Log.write("设置页面已载入") }

    // 页面里的普通链接（帮助、官网）用系统浏览器打开
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    // 页面里的 alert()（分享失败时）：WKWebView 不实现就什么都不显示
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = AppInfo.name
        a.informativeText = message
        a.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func windowWillClose(_ notification: Notification) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: WebBridge.handlerName)
        onClose?()
    }

    private final class Holder: NSObject, WKScriptMessageHandler {
        weak var target: SettingsWindowController?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
    }
}
