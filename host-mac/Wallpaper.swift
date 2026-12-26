import AppKit
import WebKit

// 一块显示器上的壁纸窗口：屏幕大小、无边框，平时在"桌面层"（系统壁纸之上、访达图标和小组件之下）。
// 实测两点：① 拖动桌面小组件时，系统会把桌面层上所有第三方窗口临时藏起来，只有和访达图标同一层的窗口不会被藏；
// ② 但图标层的窗口切换桌面时会多停留约 1 秒，桌面层的窗口才会跟着桌面一起滑走。
// ③ 运行中把窗口改到图标层也没用：系统按窗口最初放上去时的层级决定藏不藏（实测改层级后半秒仍被藏）。
// 所以：主窗口一直在桌面层；另有一个一开始就建在图标层、平时完全透明的"抬起窗口"（排在图标后面）。
// 按住小组件时把网页视图搬进抬起窗口并显示出来，放下后搬回主窗口（setLifted）。
// 所有空间都显示，不接收鼠标。对应 Windows 版的 WallpaperForm。
// 图标和小组件由 AppController 统一读取后按屏幕分发（publish）；暂停由它按"系统挂起原因"统一驱动（updatePause）。

final class DesktopWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // 不让系统把窗口"挪进可用区域"：壁纸要盖住整个屏幕，包括菜单栏和程序坞后面
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class WallpaperController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate, SnapshotSource {
    private(set) var window: DesktopWindow!
    private var liftWindow: DesktopWindow!              // 图标层、平时透明；小组件被抬起时网页搬到这里
    private(set) var web: WKWebView!
    private let scheme = PageSchemeHandler()
    private(set) var screen: DesktopScreen
    private var page: String
    private var lastIcons = "", lastPause = -1
    private var manualPause: Bool
    private var shuttingDown = false
    private var crashes: [Date] = []

    var view: WKWebView { web }
    var onActiveSpace: Bool { window.isOnActiveSpace }
    private(set) var ready = false                       // 页面发来 ready 之后才算可以截图 / 发消息

    var settingsJSON: (() -> String)?
    var onReady: (() -> Void)?                           // 页面就绪：请 AppController 马上发图标
    var onIconsChanged: ((String) -> Void)?
    var onRecordProgress: ((String) -> Void)?
    var onPauseChanged: (() -> Void)?
    var onGone: (() -> Void)?
    var lastIconsMessage: String { lastIcons }
    var isPaused: Bool { lastPause == 1 }

    private let allSpaces: Bool

    init(page: String, manualPause: Bool, screen: DesktopScreen, allSpaces: Bool) {
        self.allSpaces = allSpaces
        self.page = page
        self.manualPause = manualPause
        self.screen = screen
        super.init()
        build()
    }

    private func build() {
        let w = DesktopWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        // 所有桌面都显示，或者只属于创建时所在的那个桌面（其他桌面保持各自的系统壁纸）
        w.collectionBehavior = allSpaces ? [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone] : [.ignoresCycle, .fullScreenNone]   // 只在一个桌面时不用 stationary：切换桌面时跟着滑走，不会停留一下
        w.ignoresMouseEvents = true
        w.isOpaque = true
        w.hasShadow = false
        w.canHide = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.backgroundColor = NSColor(red: 26 / 255, green: 163 / 255, blue: 196 / 255, alpha: 1)
        w.title = "DesklandWindow"
        w.delegate = self
        w.setFrame(screen.frame, display: false)

        let cfg = WebBridge.makeConfiguration(handler: self, scheme: scheme)
        // 系统认为窗口"看不见"时，WebKit 会把页面进程降级挂起；壁纸要不要停由我们自己的暂停逻辑决定
        let supSel = NSSelectorFromString("_setPageVisibilityBasedProcessSuppressionEnabled:")
        if cfg.preferences.responds(to: supSel), let imp = cfg.preferences.method(for: supSel) {
            typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(imp, to: SetBool.self)(cfg.preferences, supSel, false)
        }
        let v = WKWebView(frame: NSRect(origin: .zero, size: screen.frame.size), configuration: cfg)
        v.autoresizingMask = [.width, .height]
        v.navigationDelegate = self
        v.setValue(false, forKey: "drawsBackground")
        // 拖动小组件时系统会把壁纸窗口报告成"被完全遮住"，WebKit 默认就会停掉动画；由我们自己的暂停逻辑决定何时停
        let occSel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if v.responds(to: occSel), let imp = v.method(for: occSel) {
            typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(imp, to: SetBool.self)(v, occSel, false)
        }
        if #available(macOS 13.3, *) { v.isInspectable = true }
        w.contentView = v
        window = w
        web = v

        let lw = DesktopWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        lw.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)))
        lw.collectionBehavior = w.collectionBehavior
        lw.ignoresMouseEvents = true
        lw.isOpaque = false
        lw.backgroundColor = .clear
        lw.hasShadow = false
        lw.canHide = false
        lw.isReleasedWhenClosed = false
        lw.animationBehavior = .none
        lw.alphaValue = 0
        lw.title = "DesklandLiftWindow"
        lw.setFrame(screen.frame, display: false)
        liftWindow = lw
    }

    func show() {
        guard FileManager.default.fileExists(atPath: Paths.pageDir.appendingPathComponent(page).path) else {
            Log.write(I18n.t("errNoPage", ["path": Paths.pageDir.appendingPathComponent(page).path]))
            return
        }
        window.orderFrontRegardless()
        liftWindow.orderFrontRegardless()
        liftWindow.order(.below, relativeTo: 0)
        load()
        Log.write("壁纸窗口已放到桌面层：显示器 \(screen.id)\(screen.isPrimary ? "（主屏）" : "")，\(Int(screen.frame.width))×\(Int(screen.frame.height)) 点，缩放 \(screen.scale)，可用区域边距 上右下左 \(screen.safe)")
    }

    private var pageURL: URL {
        WebBridge.url(page, query: [URLQueryItem(name: "wallpaper", value: "1"),
                                    URLQueryItem(name: "safe", value: screen.safe.map(String.init).joined(separator: ","))])
    }

    private func load() { ready = false; lastIcons = ""; web.load(URLRequest(url: pageURL)) }

    func loadPage(_ newPage: String) { page = newPage; load() }

    func reload() { load() }

    /// 屏幕变了（分辨率、排列、程序坞位置 / 自动隐藏、菜单栏自动隐藏）：窗口跟着改，可用区域变了就重新载入页面
    func updateScreen(_ s: DesktopScreen) {
        let safeChanged = s.safe != screen.safe || s.scale != screen.scale
        screen = s
        window.setFrame(s.frame, display: true)
        liftWindow.setFrame(s.frame, display: false)
        lastIcons = ""
        if safeChanged { Log.write("显示器 \(s.id) 可用区域变化 \(s.safe)，重新载入页面"); load() }
    }

    func post(_ json: String) { WebBridge.post(web, json) }

    /// 鼠标位置（全局左上角原点的点坐标；nil = 不在这块屏幕上）→ 页面物理像素，只在变了时发 {t:"cursor"}；
    /// 离开这块屏幕时发一次远在画面外的坐标，主题就知道光标走了
    private var lastCursor: (Int, Int)? = nil
    func postCursor(_ global: CGPoint?) {
        guard ready, !isPaused else { return }
        let px: (Int, Int)
        if let g = global, screen.topLeft.contains(g) {
            px = (Int(((g.x - screen.topLeft.minX) * screen.scale).rounded()), Int(((g.y - screen.topLeft.minY) * screen.scale).rounded()))
        } else {
            px = (-10000, -10000)
        }
        if let l = lastCursor, l == px { return }
        lastCursor = px
        post("{\"t\":\"cursor\",\"x\":\(px.0),\"y\":\(px.1)}")
    }

    /// 解锁时：在画面上盖一张当前的系统壁纸（锁屏刚才显示的就是它），淡出到实时画面。
    /// 只在系统壁纸是我们自己同步的快照时才做（别的图盖上去反而突兀）。
    func crossfadeFromSystemWallpaper() {
        guard let ns = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen.id }),
              let url = NSWorkspace.shared.desktopImageURL(for: ns), url.path.contains("/wallpaper-match/"),
              let image = NSImage(contentsOf: url), let host = (lifted ? liftWindow : window)?.contentView else { return }
        let cover = NSImageView(frame: host.bounds)
        cover.image = image
        cover.imageScaling = .scaleAxesIndependently
        cover.autoresizingMask = [.width, .height]
        cover.wantsLayer = true
        host.addSubview(cover)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 1.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                cover.animator().alphaValue = 0
            }, completionHandler: { cover.removeFromSuperview() })
        }
        Log.write("显示器 \(screen.id)：解锁，从锁屏图淡入实时画面")
    }

    /// 守住同一层里的前后顺序：排在访达图标窗口后面；系统用"窗口管理器"的遮罩把图标藏起来时（点按墙纸显示桌面），
    /// 排在遮罩前面（图标反正看不见，否则遮罩上的旧壁纸会盖住画面）。只看窗口的层级、位置和所属程序。
    private(set) var lifted = false
    /// 按住 / 拖动小组件期间升到图标层，避免被系统藏起来；放下后降回桌面层（切换桌面才顺滑）
    func setLifted(_ on: Bool) {
        guard on != lifted, !shuttingDown else { return }
        lifted = on
        Log.write("显示器 \(screen.id)：" + (on ? "按住小组件，画面搬到图标层窗口" : "画面搬回桌面层窗口"))
        if on {
            enforceOrder()
            liftWindow.contentView = web
            liftWindow.alphaValue = 1
        } else {
            window.contentView = web
            liftWindow.alphaValue = 0
        }
        onPauseChanged?()
    }

    func enforceOrder() {
        guard !shuttingDown, lifted, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow)), mine = liftWindow.windowNumber
        let area = screen.topLeft.width * screen.topLeft.height
        var seenMine = false
        for w in list {                                                  // 从前往后
            guard (w[kCGWindowLayer as String] as? Int) == iconLevel, let num = w[kCGWindowNumber as String] as? Int else { continue }
            if num == mine { seenMine = true; continue }
            guard let b = w[kCGWindowBounds as String] as? [String: Any], let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            let i = r.intersection(screen.topLeft)
            guard !i.isNull, i.width * i.height >= area * 0.9 else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "Finder" {
                if seenMine { liftWindow.order(.below, relativeTo: num) }
                return
            }
            if owner == "WindowManager" && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 {
                if !seenMine { liftWindow.order(.above, relativeTo: num) }
                return
            }
        }
        if !seenMine { liftWindow.order(.below, relativeTo: 0) }
    }

    // ---------------------------------------------------------------- 页面消息
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let msg = m.body as? String else { return }
        if msg.hasPrefix("__log|") { Log.write("壁纸页面：" + msg.dropFirst(6)); return }
        if msg.hasPrefix("snapshot|") { onSnapshot(msg); return }
        if msg.hasPrefix("recprogress|") { onRecordProgress?(String(msg.dropFirst(12))); return }
        if msg.hasPrefix("record|") { onRecord(msg); return }
        // "ready"：先发设置，再发图标和暂停状态（岸线按设置里的离岸距离来算）
        if let s = settingsJSON?() { post(s) }
        ready = true
        lastIcons = ""; lastPause = -1
        onReady?()
    }

    // 页面进程崩溃：1 分钟内最多自动重载 3 次，之后停下来（避免无限重启），菜单"重新载入"可手动恢复
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashes = crashes.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        guard crashes.count <= 3 else { Log.write("页面进程 1 分钟内反复退出，停止自动重载"); return }
        Log.write("页面进程退出，\(crashes.count) 秒后重新载入")
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(crashes.count)) { [weak self] in self?.load() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { Log.write("页面加载失败：\(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { Log.write("页面加载失败：\(error)") }

    // ---------------------------------------------------------------- 图标 + 小组件（全局坐标，已按屏幕分好）
    func publish(visible: Bool, icons: [CGRect], widgets: [CGRect]) {
        guard ready else { return }
        func arr(_ rs: [CGRect]) -> String { rs.map { "[" + screen.pixels($0).map(String.init).joined(separator: ",") + "]" }.joined(separator: ",") }
        let json = "{\"t\":\"icons\",\"vis\":\(visible),\"r\":[\(arr(icons))],\"w\":[\(arr(widgets))]}"
        if json == lastIcons { return }
        lastIcons = json
        if screen.isPrimary { onIconsChanged?(json) }
        post(json)
        Log.write("显示器 \(screen.id)：图标 \(icons.count) 个，小组件 \(widgets.count) 个，可见=\(visible)")
        if ProcessInfo.processInfo.environment["DESKLAND_DEBUG_RECTS"] != nil {
            Log.write("图标矩形（点）：" + icons.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " | "))
            Log.write("小组件矩形（点）：" + widgets.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: " | "))
        }
    }

    // ---------------------------------------------------------------- 暂停
    func setManualPause(_ v: Bool) { manualPause = v }
    func windowDidChangeOcclusionState(_ notification: Notification) { onPauseChanged?() }

    /// suspended：系统层面的挂起原因（睡眠、锁屏、屏保、会话切走），由 AppController 统一维护
    func updatePause(suspended: String?) {
        if shuttingDown || !ready { return }
        var reason = ""
        if manualPause { reason = "手动暂停" }
        else if let suspended { reason = suspended }
        else if lifted || !Settings.pauseWhenCovered { reason = "" }   // 默认被窗口盖住也继续动；按着小组件时也一样
        else if !window.occlusionState.contains(.visible) { reason = "桌面被完全遮住（全屏程序或其他空间）" }
        else if let app = CoverCheck.coveringApp(screen: screen) { reason = "窗口铺满屏幕：\(app)" }
        let p = reason.isEmpty ? 0 : 1
        if p == lastPause { return }
        lastPause = p
        post("{\"t\":\"pause\",\"v\":\(p == 1)}")
        Log.write("显示器 \(screen.id)：" + (p == 1 ? "暂停（\(reason)）" : "继续播放"))
    }

    // ---------------------------------------------------------------- 分享
    private var snapshotDone: ((String?, String?, String?) -> Void)?
    private var snapshotTimeout: Timer?
    func requestSnapshot(_ done: @escaping (String?, String?, String?) -> Void) {
        if snapshotDone != nil { return done(nil, nil, I18n.t("errBusyImage")) }
        snapshotDone = done
        snapshotTimeout = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            self?.finishSnapshot(nil, nil, I18n.t("errImageTimeout"))
        }
        post("{\"t\":\"snapshot\"}")
    }
    private func onSnapshot(_ msg: String) {
        let p = msg.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        if p.count < 3 { finishSnapshot(nil, nil, I18n.t("errBadData")) }
        else if p[1] == "error" { finishSnapshot(nil, nil, p[2]) }
        else { finishSnapshot(p[1], p[2], nil) }
    }
    private func finishSnapshot(_ thumb: String?, _ png: String?, _ err: String?) {
        snapshotTimeout?.invalidate(); snapshotTimeout = nil
        let d = snapshotDone; snapshotDone = nil
        d?(thumb, png, err)
    }

    private var recordDone: ((String?, String?, String?, String?) -> Void)?
    private var recordTimeout: Timer?
    func requestRecording(_ done: @escaping (String?, String?, String?, String?) -> Void) {
        if recordDone != nil { return done(nil, nil, nil, I18n.t("errBusyVideo")) }
        recordDone = done
        recordTimeout = Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { [weak self] _ in
            self?.finishRecord(nil, nil, nil, I18n.t("errVideoTimeout"))
        }
        post("{\"t\":\"record\"}")
    }
    private func onRecord(_ msg: String) {
        let p = msg.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        if p.count >= 3 && p[1] == "error" { finishRecord(nil, nil, nil, String(msg.dropFirst(13))) }
        else if p.count < 4 { finishRecord(nil, nil, nil, I18n.t("errBadData")) }
        else { finishRecord(p[1], p[2], p[3], nil) }
    }
    private func finishRecord(_ mime: String?, _ poster: String?, _ video: String?, _ err: String?) {
        recordTimeout?.invalidate(); recordTimeout = nil
        let d = recordDone; recordDone = nil
        d?(mime, poster, video, err)
    }

    // ---------------------------------------------------------------- 退出：关窗口
    func shutdown() {
        if shuttingDown { return }
        shuttingDown = true
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: WebBridge.handlerName)
        window.orderOut(nil)
        window.close()
        liftWindow.orderOut(nil)
        liftWindow.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !shuttingDown { Log.write("壁纸窗口被关闭"); onGone?() }
    }
}
