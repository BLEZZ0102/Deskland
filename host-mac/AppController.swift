import AppKit
import Carbon.HIToolbox
import ServiceManagement
import ApplicationServices

// 整个程序的生命周期（对应 Windows 版 HostContext）：菜单栏图标常驻；壁纸窗口没了就重建；设置窗口；分享；登录时打开；单实例命令。
// 打开菜单：点菜单栏图标、快捷键 ⌃⌥H（或 --menu）。打开设置：再次打开程序、菜单 → 设置…（或 --settings）。

enum Command: String { case settings, menu, exit, shareImage, shareVideo }

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let commandNote = Notification.Name("app.desktopia.mac.command")

    private let showSettingsOnStart: Bool
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var pauseItem: NSMenuItem!, reloadItem: NSMenuItem!, autoStartItem: NSMenuItem!, settingsItem: NSMenuItem!, exitItem: NSMenuItem!, permItem: NSMenuItem!
    private var surfaces: [CGDirectDisplayID: WallpaperController] = [:]   // 每块显示器一个壁纸窗口
    private var screens: [DesktopScreen] = []
    private var wallpaper: WallpaperController? { screens.first.flatMap { surfaces[$0.id] } }   // 主屏（分享、设置预览用它）
    private let reader = IconReader()
    private var permissionNeed = ""
    private var lastIconRects: [CGRect] = []
    private var lastWidgetRects: [CGRect] = []
    private var lowerWork: DispatchWorkItem?
    private var reading = false, readPending = false, lastReadError = ""
    private var lastRead = Date.distantPast, fastUntil = Date.distantPast
    private var pollTimer: Timer?
    private var suspension: [String: String] = [:]       // 系统挂起原因（睡眠、锁屏、屏保、会话切走）各自独立，互不清除
    private var mouseMonitor: Any?
    private var burstGeneration = 0
    private let match = DesktopPreview()                 // 让系统壁纸跟上当前画面（拖小组件时系统会把它露出来）
    private var matchItem: NSMenuItem!, allSpacesItem: NSMenuItem!, thisSpaceItem: NSMenuItem!, coverItem: NSMenuItem!
    private var waitingForSpace = false
    private var signalSources: [DispatchSourceSignal] = []
    private var launchedAsLoginItem = false
    private let updater = Updater()
    private var updateItem: NSMenuItem!
    private var napGuard: NSObjectProtocol?           // 不让 App Nap 在小组件被抬起等"看似被遮住"的时刻把壁纸节流
    private var settingsWin: SettingsWindowController?
    private var watch: Timer?
    private var saveDue: Date?
    private var restarts: [Date] = []
    private var nextStart: Date?
    private var manualPause = false
    private var exiting = false
    private var hotKeyRef: EventHotKeyRef?
    private var lastShare: URL?
    private var axWasTrusted = AXIsProcessTrusted()
    private var autostartWarn = false

    init(showSettings: Bool) { showSettingsOnStart = showSettings }

    // 系统作为登录项打开时，打开程序的 Apple 事件里带 keyAELaunchedAsLogInItem（比按时间猜准确）
    func applicationWillFinishLaunching(_ n: Notification) {
        let ev = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = ev?.eventID == AEEventID(kAEOpenApplication)
            && ev?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        Paths.ensureDataDir()
        let showSettings = showSettingsOnStart && !launchedAsLoginItem
        Log.write("启动 \(AppInfo.name) \(AppInfo.version)，页面目录：\(Paths.pageDir.path)" + (showSettings ? "" : "（登录时自动启动）"))
        Settings.load()
        I18n.load(Settings.lang)
        buildMenu()
        let hotkeyOK = registerHotKey()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(onCommand(_:)), name: AppController.commandNote, object: nil, suspensionBehavior: .deliverImmediately)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // 程序坞位置 / 自动隐藏改了不一定触发上面的通知：轮询里比较可用区域
        watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.pollIcons() }
        pollTimer?.tolerance = 0.05
        // 光标位置给会跟着鼠标互动的主题（约 30 次/秒，和页面帧率一致；只读坐标，不需要任何权限）
        let cursorTimer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, !self.exiting, self.systemSuspended == nil, let top = NSScreen.screens.first?.frame.maxY else { return }
            let m = NSEvent.mouseLocation
            let g = CGPoint(x: m.x, y: top - m.y)
            self.surfaces.values.forEach { $0.postCursor(g) }
        }
        cursorTimer.tolerance = 0.01
        RunLoop.main.add(cursorTimer, forMode: .common)
        // 每 30 秒把系统壁纸（锁屏、调度中心缩略图用的就是它）悄悄更新成当前画面：平时它在实时画面后面看不见，
        // 锁屏时显示的图和锁屏前一刻的桌面最多差 30 秒的云的移动
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, self.systemSuspended == nil, !self.allPaused else { return }
            self.scheduleMatch(delay: 0.2)
        }
        observeSystem()
        installMouseMonitor()
        installSignalHandlers()
        napGuard = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Live desktop wallpaper")
        match.start()                                        // 上次异常退出留下的壁纸恢复日志先处理
        startSurfaces()
        scheduleUpdateChecks()
        if firstRun() {
            showWelcome(hotkeyOK: hotkeyOK)
            if !AXIsProcessTrusted() {                       // 第一次运行：请求辅助功能权限（系统会弹提示）
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
            }
        }
        if showSettings { openSettings() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()                                       // 程序已在运行时再次打开（访达 / 启动台 / open 命令）
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !exiting { exit(); return .terminateCancel }
        return .terminateNow
    }

    @objc private func onCommand(_ n: Notification) {
        guard let c = (n.object as? String).flatMap(Command.init(rawValue:)) else { return }
        switch c {
        case .settings: openSettings()
        case .menu: showMenu()
        case .exit: exit()
        case .shareImage:                                    // --share-image：不开设置页直接生成一张分享图（测试用）
            wallpaper?.requestSnapshot { [weak self] thumb, png, err in self?.onShareImage(thumb, png, err) }
        case .shareVideo:                                    // --share-video：直接录一段分享动画（测试用）
            wallpaper?.requestRecording { [weak self] mime, poster, video, err in self?.onShareVideo(mime, poster, video, err) }
        }
    }

    // ---------------------------------------------------------------- 菜单栏
    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            let img = NSImage(systemSymbolName: "beach.umbrella", accessibilityDescription: AppInfo.name)
                ?? NSImage(systemSymbolName: "sun.horizon", accessibilityDescription: AppInfo.name)
            img?.isTemplate = true
            b.image = img
            b.toolTip = AppInfo.name
        }
        menu = NSMenu()
        menu.delegate = self
        settingsItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ",")
        pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
        reloadItem = NSMenuItem(title: "", action: #selector(reloadPage), keyEquivalent: "r")
        autoStartItem = NSMenuItem(title: "", action: #selector(toggleAutoStart), keyEquivalent: "")
        permItem = NSMenuItem(title: "", action: #selector(openPermission), keyEquivalent: "")
        matchItem = NSMenuItem(title: "", action: #selector(toggleMatch), keyEquivalent: "")
        allSpacesItem = NSMenuItem(title: "", action: #selector(toggleAllSpaces), keyEquivalent: "")
        thisSpaceItem = NSMenuItem(title: "", action: #selector(useThisSpace), keyEquivalent: "")
        coverItem = NSMenuItem(title: "", action: #selector(toggleCover), keyEquivalent: "")
        updateItem = NSMenuItem(title: "", action: #selector(checkForUpdates), keyEquivalent: "")
        exitItem = NSMenuItem(title: "", action: #selector(exit), keyEquivalent: "q")
        for i in [settingsItem, pauseItem, reloadItem, autoStartItem, matchItem, allSpacesItem, thisSpaceItem, coverItem, permItem, updateItem, exitItem] { i!.target = self }
        menu.items = [settingsItem, pauseItem, coverItem, reloadItem, .separator(), thisSpaceItem, allSpacesItem, matchItem, .separator(), autoStartItem, permItem, .separator(), updateItem, exitItem]
        statusItem.menu = menu
        applyMenuTexts()
    }

    private func applyMenuTexts() {
        settingsItem.title = I18n.t("traySettings")
        pauseItem.title = I18n.t("trayPause")
        reloadItem.title = I18n.t("trayReload")
        autoStartItem.title = I18n.t("trayAutostart")
        permItem.title = I18n.t("trayPermission")
        matchItem.title = I18n.t("trayMatchWallpaper")
        allSpacesItem.title = I18n.t("traySpacesAll")
        thisSpaceItem.title = I18n.t("traySpacesHere")
        coverItem.title = I18n.t("trayPauseCovered")
        updateItem.title = updater.behind > 0 ? I18n.t("trayUpdateAvailable", ["n": String(updater.behind)]) : I18n.t("trayUpdate")
        exitItem.title = I18n.t("trayExit")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        autoStartItem.state = isAutoStart ? .on : .off
        pauseItem.state = manualPause ? .on : .off
        permItem.isHidden = permissionNeed.isEmpty
        matchItem.state = Settings.matchWallpaper ? .on : .off
        allSpacesItem.state = Settings.allSpaces ? .on : .off
        coverItem.state = Settings.pauseWhenCovered ? .on : .off
        updateItem.isHidden = !updater.available
        updateItem.title = updater.behind > 0 ? I18n.t("trayUpdateAvailable", ["n": String(updater.behind)]) : I18n.t("trayUpdate")
        allSpacesItem.isHidden = !Spaces.supported
        thisSpaceItem.isHidden = !Spaces.supported
        thisSpaceItem.state = !Settings.allSpaces && Spaces.currentUUID() == Settings.spaceUUID ? .on : .off
    }

    private func showMenu() {
        if exiting { return }
        statusItem.button?.performClick(nil)
    }

    @objc private func togglePause() {
        manualPause.toggle()
        surfaces.values.forEach { $0.setManualPause(manualPause) }
        updatePauses()
    }

    @objc private func reloadPage() { surfaces.values.forEach { $0.reload() } }

    // ---------------------------------------------------------------- 自更新（私有版：从本机源码文件夹拉取、重建）
    @objc private func checkForUpdates() {
        updater.check { [weak self] st in
            guard let self else { return }
            if let err = st.error { self.alert(I18n.t("updateCheckFailed", ["msg": err])); return }
            if st.behind == 0 { self.alert(I18n.t("updateNone")); return }
            self.offerUpdate(st.behind)
        }
    }

    private func offerUpdate(_ n: Int) {
        let a = NSAlert()
        a.messageText = AppInfo.name
        a.informativeText = I18n.t("updateFound", ["n": String(n)])
        a.addButton(withTitle: I18n.t("updateNow"))
        a.addButton(withTitle: I18n.t("updateLater"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Log.write("更新：开始拉取并重建")
        updater.update(onError: { [weak self] msg in self?.alert(msg) }, relaunch: { [weak self] in self?.exit() })
    }

    private func scheduleUpdateChecks() {
        guard updater.available else { return }
        let run = { [weak self] in
            self?.updater.check { st in
                guard let self, st.error == nil, st.behind > 0 else { return }
                Log.write("有 \(st.behind) 个新提交可更新")
                self.applyMenuTexts()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { run() }
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in run() }
    }

    @objc private func toggleCover() {
        Settings.pauseWhenCovered.toggle()
        Settings.save()
        if !Settings.pauseWhenCovered { suspension.removeValue(forKey: "lock"); suspension.removeValue(forKey: "saver") }
        Log.write(Settings.pauseWhenCovered ? "被窗口盖住 / 锁屏时暂停" : "被窗口盖住 / 锁屏时继续播放")
        updatePauses()
    }

    @objc private func toggleAllSpaces() {
        Settings.allSpaces.toggle()
        if !Settings.allSpaces { Settings.spaceUUID = Spaces.currentUUID() }
        Log.write(Settings.allSpaces ? "壁纸显示在所有桌面" : "壁纸只显示在当前桌面")
        rebuildSurfaces()
    }

    @objc private func useThisSpace() {
        Settings.allSpaces = false
        Settings.spaceUUID = Spaces.currentUUID()
        Log.write("壁纸改到当前桌面")
        rebuildSurfaces()
    }

    /// 换了显示在哪个桌面：先把系统壁纸恢复（快照可能设在原来的桌面上），再按新的选择重建窗口
    private func rebuildSurfaces() {
        Settings.save()
        surfaces.values.forEach { $0.shutdown() }
        surfaces.removeAll()
        match.stop { [weak self] in
            guard let self, !self.exiting else { return }
            self.startSurfaces()
            if Settings.matchWallpaper { self.match.setEnabled(true) }
        }
    }

    @objc private func toggleMatch() {
        match.setEnabled(!Settings.matchWallpaper)
        Log.write(Settings.matchWallpaper ? "已开启：系统壁纸跟随画面" : "已关闭：系统壁纸跟随画面（恢复原壁纸）")
        scheduleMatch()
    }

    // ⌃⌥H：在菜单栏图标下弹出菜单（Carbon 全局快捷键，不需要辅助功能权限）
    private func registerHotKey() -> Bool {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            let c = Unmanaged<AppController>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { c.showMenu() }
            return noErr
        }, 1, &spec, me, nil)
        let id = EventHotKeyID(signature: OSType(0x44534B4C), id: 1)    // 'DSKL'
        let st = RegisterEventHotKey(UInt32(kVK_ANSI_H), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
        Log.write(st == noErr ? "快捷键 ⌃⌥H 已注册" : "快捷键 ⌃⌥H 注册失败（\(st)）")
        return st == noErr
    }

    private func firstRun() -> Bool {
        let flag = Paths.dataDir.appendingPathComponent("welcome.shown")
        if FileManager.default.fileExists(atPath: flag.path) { return false }
        try? Date().description.data(using: .utf8)?.write(to: flag)
        return true
    }

    // 第一次运行：从菜单栏图标下弹一个小气泡，告诉用户菜单在哪
    private func showWelcome(hotkeyOK: Bool) {
        guard let button = statusItem.button else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        let vc = NSViewController()
        let title = NSTextField(labelWithString: I18n.t("welcomeTitle"))
        title.font = .boldSystemFont(ofSize: 13)
        let body = NSTextField(wrappingLabelWithString: I18n.t("welcomeBody", ["hotkey": hotkeyOK ? I18n.t("welcomeHotkey") : ""]))
        body.preferredMaxLayoutWidth = 260
        let stack = NSStackView(views: [title, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        vc.view = stack
        pop.contentViewController = vc
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { pop.close() }
        }
    }

    // ---------------------------------------------------------------- 壁纸窗口（每块显示器一个）
    private func currentPage() -> String? {
        if !Themes.allowed(Settings.theme) { Settings.theme = Themes.allowed("beach") ? "beach" : "meadow" }
        return Themes.allowed(Settings.theme) ? Themes.page(for: Settings.theme) : nil
    }

    private func startSurfaces() {
        nextStart = nil
        let all = DesktopScreen.all()
        // 只在选中的桌面显示：不在那个桌面就先不建窗口，等用户切过去（窗口建在哪个桌面就属于哪个桌面）
        waitingForSpace = false
        if !Settings.allSpaces && Spaces.supported, let cur = Spaces.currentUUID() {
            if Settings.spaceUUID == nil { Settings.spaceUUID = cur; Settings.save() }
            if cur != Settings.spaceUUID {
                waitingForSpace = true
                Log.write("壁纸只显示在选中的桌面，等切换到那个桌面再显示")
                return
            }
        }
        guard let page = currentPage(), !all.isEmpty else {
            Log.write("没有可加载的主题或屏幕，5 秒后重试")
            nextStart = Date().addingTimeInterval(5)
            return
        }
        screens = all
        for s in all where surfaces[s.id] == nil { makeSurface(page: page, screen: s) }
    }

    private func makeSurface(page: String, screen s: DesktopScreen) {
        let w = WallpaperController(page: page, manualPause: manualPause, screen: s, allSpaces: Settings.allSpaces || !Spaces.supported)
        w.settingsJSON = { [weak self] in self?.settingsMessage() ?? "{}" }
        w.onReady = { [weak self] in
            self?.updatePauses()
            self?.pollIcons(force: true)
            self?.scheduleMatch()
        }
        w.onIconsChanged = { [weak self] json in self?.settingsWin?.post(json) }
        w.onRecordProgress = { [weak self] p in self?.settingsWin?.post("{\"t\":\"recProgress\",\"p\":\(p)}") }
        w.onPauseChanged = { [weak self] in self?.updatePauses() }
        w.onGone = { [weak self, weak w] in self?.surfaceGone(w) }
        surfaces[s.id] = w
        w.show()
    }

    private func surfaceGone(_ w: WallpaperController?) {
        guard let w, !exiting, let id = surfaces.first(where: { $0.value === w })?.key else { return }
        surfaces.removeValue(forKey: id)
        restarts = restarts.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        if restarts.count > 5 {
            Log.write("壁纸窗口 1 分钟内被关闭超过 5 次，停止重试")
            alert(I18n.t("errRebuilt") + "\n\n" + I18n.t("errSeeLog", ["path": Log.fileURL.path]))
            exit()
            return
        }
        nextStart = Date().addingTimeInterval(1)
    }

    @objc private func screenChanged() { checkScreens() }

    /// 显示器接上 / 拔掉 / 重新排列、分辨率、程序坞或菜单栏变化：增删窗口，已有的跟着改
    private func checkScreens() {
        let all = DesktopScreen.all()
        guard !all.isEmpty, all != screens else { return }
        Log.write("显示器变化：" + all.map { "\($0.id) \(Int($0.frame.width))×\(Int($0.frame.height)) 边距\($0.safe)" }.joined(separator: "；"))
        screens = all
        let ids = Set(all.map(\.id))
        for (id, w) in surfaces where !ids.contains(id) { w.shutdown(); surfaces.removeValue(forKey: id) }
        if let page = currentPage() {
            for s in all {
                if let w = surfaces[s.id] { w.updateScreen(s) } else { makeSurface(page: page, screen: s) }
            }
        }
        settingsWin?.post(JSON.stringify(["t": "screen", "screen": screenInfo()]))
        pollIcons(force: true)
        scheduleMatch()
    }

    private func tick() {
        if exiting { return }
        if let d = saveDue, Date() >= d { saveDue = nil; Settings.save() }
        if let n = nextStart, Date() >= n { startSurfaces() }
        checkScreens()
        let trusted = AXIsProcessTrusted()
        if trusted != axWasTrusted {
            axWasTrusted = trusted
            Log.write(trusted ? "已获得辅助功能权限" : "辅助功能权限被关闭")
            pollIcons(force: true)
        }
        surfaces.values.forEach { $0.enforceOrder() }
        updatePauses()
    }

    // ---------------------------------------------------------------- 图标 + 小组件：统一读一次，按屏幕分发
    private var systemSuspended: String? { suspension.isEmpty ? nil : suspension.values.sorted().joined(separator: "、") }
    private var allPaused: Bool { !surfaces.isEmpty && surfaces.values.allSatisfy { $0.isPaused } }

    /// 节奏：拖动和松手后 2 秒内 0.1 秒一次；平时辅助功能 0.4 秒、AppleScript 1 秒；全部暂停时 2 秒且不读访达；系统挂起时不读
    private func pollIcons(force: Bool = false) {
        if exiting { return }
        if reading { if force { readPending = true }; return }
        if !force {
            if systemSuspended != nil { return }
            let interval: TimeInterval = allPaused ? 2 : Date() < fastUntil ? 0.1 : reader.lastSource == "script" ? 1 : 0.4
            if Date().timeIntervalSince(lastRead) < interval - 0.02 { return }
        }
        lastRead = Date()
        let scr = screens
        let widgets = steadyWidgets(DesktopPrefs.widgetsShown ? WidgetReader.read(screens: scr) : [])
        if !widgets.isEmpty || !DesktopPrefs.widgetsShown { lastWidgetRects = widgets }
        var shown = DesktopPrefs.iconsShown
        if shown, let main = scr.first, let hidden = DesktopPrefs.iconsHiddenLive(screen: main) { shown = !hidden }
        if !shown { return distribute(visible: false, icons: [], widgets: widgets) }
        if allPaused && !force && !lastIconRects.isEmpty { return distribute(visible: true, icons: lastIconRects, widgets: widgets) }
        reading = true
        reader.read { [weak self] result in
            guard let self else { return }
            self.reading = false
            switch result {
            case .success(let s):
                self.lastReadError = ""
                self.setPermission(s.source == "ax" ? "" : "accessibility")
                // 叠放开着时 AppleScript 的位置不可信：只发小组件，图标等辅助功能权限
                self.lastIconRects = s.source == "script" && DesktopPrefs.stacksOn ? [] : s.rects
                self.distribute(visible: true, icons: self.lastIconRects, widgets: widgets)
            case .failure(.notAuthorized):
                self.setPermission("automation")
                self.distribute(visible: true, icons: [], widgets: widgets)
            case .failure(.unavailable(let why)):
                // 访达暂时没响应（授权提示还开着、访达重启中）：图标保持上一次的，小组件照常更新
                if why != self.lastReadError { Log.write("读取图标失败：\(why)"); self.lastReadError = why }
                self.distribute(visible: true, icons: self.lastIconRects, widgets: widgets)
            }
            if self.readPending { self.readPending = false; self.pollIcons(force: true) }
        }
    }

    /// 小组件少了：切换桌面时系统会把小组件窗口短暂移出屏幕，读到"一个都没有"，地形就会塌下去再长回来。
    /// 所以"变少"要持续 1.2 秒才算数（正在按着 / 拖着小组件时除外，那时要马上让出地方）；变多、挪动照常立即生效。
    private var steadyWidgetList: [CGRect] = []
    private var widgetDropSince: Date?
    private func steadyWidgets(_ raw: [CGRect]) -> [CGRect] {
        let lifting = surfaces.values.contains { $0.lifted }
        if raw.count >= steadyWidgetList.count || lifting || !DesktopPrefs.widgetsShown {
            widgetDropSince = nil
            steadyWidgetList = raw
            return raw
        }
        let since = widgetDropSince ?? Date()
        widgetDropSince = since
        if Date().timeIntervalSince(since) >= 1.2 {
            widgetDropSince = nil
            steadyWidgetList = raw
            return raw
        }
        return steadyWidgetList
    }

    private func distribute(visible: Bool, icons: [CGRect], widgets: [CGRect]) {
        let iconMap = DesktopScreen.assign(icons, to: screens), widgetMap = DesktopScreen.assign(widgets, to: screens)
        var changed = false
        for s in screens {
            guard let w = surfaces[s.id] else { continue }
            let before = w.lastIconsMessage
            w.publish(visible: visible, icons: iconMap[s.id] ?? [], widgets: widgetMap[s.id] ?? [])
            if w.lastIconsMessage != before { changed = true }
        }
        if changed { scheduleMatch() }
    }

    private func setPermission(_ need: String) {
        if need == permissionNeed { return }
        permissionNeed = need
        Log.write(need.isEmpty ? "图标位置：使用辅助功能" : need == "accessibility" ? "图标位置：没有辅助功能权限，改用访达 AppleScript" : "图标位置：没有权限（辅助功能 / 自动化）")
        settingsWin?.post(JSON.stringify(["t": "perm", "need": need]))
    }

    // 松手（放下图标、点按墙纸显示桌面、关窗口……）后马上读，再在 50 / 150 / 300 毫秒和 1.5 秒（访达放好图标较慢）补读；
    // 拖动中提高读取频率。全局鼠标监听只看事件类型，不记录任何内容。思路来自 Jeremy Day 和 willi 的 Mac 移植。
    private func installMouseMonitor() {
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]) { [weak self] e in
            guard let self, !self.exiting else { return }
            if e.type == .leftMouseDragged { self.fastUntil = Date().addingTimeInterval(0.5); return }
            if e.type == .leftMouseDown {
                // 按在小组件上：马上升到图标层（系统抬起小组件时会藏起桌面层的窗口）
                let m = NSEvent.mouseLocation, top = NSScreen.screens.first?.frame.maxY ?? 0
                let pt = CGPoint(x: m.x, y: top - m.y)
                if ProcessInfo.processInfo.environment["DESKLAND_DEBUG_RECTS"] != nil || self.lastWidgetRects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(pt) }) {
                    Log.write("鼠标按下 \(Int(pt.x)),\(Int(pt.y))；小组件 \(self.lastWidgetRects.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" })")
                }
                if self.lastWidgetRects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(pt) }) {
                    self.lowerWork?.cancel()
                    self.surfaces.values.forEach { $0.setLifted(true) }
                    if ProcessInfo.processInfo.environment["DESKLAND_DEBUG_RECTS"] != nil || FileManager.default.fileExists(atPath: Paths.dataDir.appendingPathComponent("debug-lift").path) {
                        // 调试：抬起小组件期间每 0.5 秒记一次页面的帧数和窗口状态，看动画是否真的在跑
                        for i in 1...12 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.5) { [weak self] in
                                guard let w = self?.wallpaper else { return }
                                w.view.evaluateJavaScript("typeof frameN === 'number' ? frameN : -1") { r, _ in
                                    Log.write("调试 抬起中：帧 \(r ?? "?")，窗口可见=\(w.window.isVisible) 遮挡=\(w.window.occlusionState.contains(.visible) ? "可见" : "被遮住") 层级=\(w.window.level.rawValue) 在屏幕上=\(w.window.isOnActiveSpace)")
                                }
                            }
                        }
                    }
                }
                return
            }
            if self.surfaces.values.contains(where: { $0.lifted }) {
                self.lowerWork?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.surfaces.values.forEach { $0.setLifted(false) } }
                self.lowerWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)   // 等小组件落下的动画做完
            }
            self.burstGeneration += 1
            let g = self.burstGeneration
            self.fastUntil = Date().addingTimeInterval(2)
            for d in [0.0, 0.05, 0.15, 0.3, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                    guard let self, g == self.burstGeneration, self.systemSuspended == nil else { return }
                    self.surfaces.values.forEach { $0.enforceOrder() }
                    self.updatePauses()
                    self.pollIcons(force: true)
                }
            }
        }
    }

    // ---------------------------------------------------------------- 暂停：系统挂起原因各自独立（亮屏不会清掉锁屏）
    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter, dn = DistributedNotificationCenter.default()
        let pairs: [(NotificationCenter, String, String, String?)] = [
            (ws, NSWorkspace.screensDidSleepNotification.rawValue, "sleep", "屏幕睡眠"),
            (ws, NSWorkspace.screensDidWakeNotification.rawValue, "sleep", nil),
            (ws, NSWorkspace.sessionDidResignActiveNotification.rawValue, "session", "切换到其他用户"),
            (ws, NSWorkspace.sessionDidBecomeActiveNotification.rawValue, "session", nil),
            (dn, "com.apple.screenIsLocked", "lock", "锁屏"),
            (dn, "com.apple.screenIsUnlocked", "lock", nil),
            (dn, "com.apple.screensaver.didstart", "saver", "屏幕保护程序"),
            (dn, "com.apple.screensaver.didstop", "saver", nil),
            // 锁屏、屏保默认不暂停（只有勾了"被盖住时暂停"才算）：解锁回来画面一直在动，不会突然跳一下
        ]
        for (center, name, key, label) in pairs {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                let optional = key == "saver"                 // 锁屏总是先停住：锁屏画面只能是静止图，停在同一帧，解锁后从这一帧接着动才不会跳
                if let label, !optional || Settings.pauseWhenCovered { self.suspension[key] = label } else { self.suspension.removeValue(forKey: key) }
                // 锁屏时壁纸同步不挂起：要马上把停住的这一帧设成系统壁纸（锁屏显示的就是它）
                self.match.setSuspended(self.suspension.keys.contains { $0 != "lock" })
                // 锁屏：画面停在这一帧，马上把这一帧设成锁屏图（平时每 30 秒已悄悄更新过，换的幅度很小）；
                // 解锁后从同一帧接着动，桌面和锁屏图完全一致，不需要任何过渡
                if key == "lock", label != nil { self.scheduleMatch(delay: 0.15) }
                self.updatePauses()
                if self.systemSuspended == nil { self.pollIcons(force: true) }
            }
        }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            if let self, self.waitingForSpace, Spaces.currentUUID() == Settings.spaceUUID { self.startSurfaces() }
            self?.updatePauses()
            self?.scheduleMatch(spaceChanged: true)
        }
    }

    private func updatePauses() {
        let wasAllPaused = allPaused
        surfaces.values.forEach { $0.updatePause(suspended: systemSuspended) }
        if wasAllPaused && !allPaused { pollIcons(force: true) }
    }

    /// 系统壁纸跟上主屏当前画面（画面稳定 2.8 秒后截一张静止图）
    private func scheduleMatch(spaceChanged: Bool = false, delay: TimeInterval = 2.8) {
        // 只给壁纸所在的桌面换系统壁纸：在别的桌面上不动它们的壁纸
        guard let w = wallpaper, w.window.isOnActiveSpace, let ns = NSScreen.screens.first else { return }
        match.schedule(page: w, screen: ns, spaceChanged: spaceChanged, delay: delay)
    }

    // kill / Ctrl-C 也走正常退出：恢复系统壁纸、保存设置
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in self?.exit() }
            src.resume()
            signalSources.append(src)
        }
    }

    // ---------------------------------------------------------------- 设置窗口
    @objc func openSettings() {
        if exiting { return }
        if settingsWin == nil {
            let s = SettingsWindowController()
            s.onMessage = { [weak self] m in self?.onSettingsMessage(m) }
            s.onClose = { [weak self] in self?.settingsWin = nil }
            settingsWin = s
        }
        settingsWin?.show()
    }

    private func settingsMessage() -> String {
        JSON.stringify(["t": "settings", "v": Settings.forTheme(Settings.theme)])
    }

    private func screenInfo() -> [String: Any] {
        guard let s = screens.first ?? DesktopScreen.primary() else { return ["w": 1920, "h": 1080] }
        let px = s.pixelSize
        return ["w": px.w, "h": px.h, "safe": s.safe]
    }

    private func saveSoon() { saveDue = Date().addingTimeInterval(0.6) }

    private func onSettingsMessage(_ s: String) {
        guard let m = JSON.parse(s) as? [String: Any], let t = m["t"] as? String, let win = settingsWin else { return }
        switch t {
        case "hello":
            Log.write("设置页已连接")
            win.post(JSON.stringify([
                "t": "init", "theme": Settings.theme, "params": Settings.params, "screen": screenInfo(),
                "autostart": isAutoStart, "autostartWarn": autostartWarn, "autostartSw": "",
                "lang": Settings.lang, "langEff": I18n.code, "langSys": I18n.sys, "os": "mac",
            ]))
            win.post(JSON.stringify(["t": "perm", "need": permissionNeed]))
            if let w = wallpaper, !w.lastIconsMessage.isEmpty { win.post(w.lastIconsMessage) }
        case "set":
            guard let theme = m["theme"] as? String, let key = m["key"] as? String else { return }
            var p = Settings.forTheme(theme)
            p[key] = m["value"] ?? NSNull()
            Settings.params[theme] = p
            if theme == Settings.theme {
                let msg = JSON.stringify(["t": "settings", "v": [key: m["value"] ?? NSNull()]])
                surfaces.values.forEach { $0.post(msg) }
                scheduleMatch()
            }
            saveSoon()
        case "reset":
            guard let theme = m["theme"] as? String else { return }
            Settings.params.removeValue(forKey: theme)
            if theme == Settings.theme { surfaces.values.forEach { $0.post("{\"t\":\"reset\"}") }; scheduleMatch() }
            saveSoon()
            Log.write("恢复默认设置：\(theme)")
        case "theme":
            guard let id = m["id"] as? String, Themes.allowed(id) else {
                win.post(JSON.stringify(["t": "themeChanged", "id": Settings.theme]))
                Log.write("拒绝未授权或未知主题切换：\(m["id"] ?? "null")")
                return
            }
            guard let page = Themes.page(for: id), id != Settings.theme else { return }
            Settings.theme = id
            saveSoon()
            surfaces.values.forEach { $0.loadPage(page) }
            Log.write("切换主题：\(id)")
        case "autostartWarnSeen":
            autostartWarn = false
        case "lang":
            guard let v = m["v"] as? String else { return }
            Settings.lang = v
            saveSoon()
            I18n.load(v)
            applyMenuTexts()
            win.post(JSON.stringify(["t": "lang", "v": v, "eff": I18n.code, "sys": I18n.sys]))
        case "share":
            guard let w = wallpaper else { return postShareResult(false, nil, I18n.t("errNotReady")) }
            w.requestSnapshot { [weak self] thumb, png, err in self?.onShareImage(thumb, png, err) }
        case "shareVideo":
            guard let w = wallpaper else { return postShareResult(false, nil, I18n.t("errNotReady")) }
            w.requestRecording { [weak self] mime, poster, video, err in self?.onShareVideo(mime, poster, video, err) }
        case "openShare":
            if let u = lastShare, FileManager.default.fileExists(atPath: u.path) { NSWorkspace.shared.open(u) }
        case "revealShare":
            if let u = lastShare, FileManager.default.fileExists(atPath: u.path) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        case "openWebsite":
            NSWorkspace.shared.open(URL(string: "https://deskland.app/")!)
        case "openPermission":
            openPermission()
        case "autostart":
            setAutoStart((m["v"] as? Bool) ?? false)
            win.post(JSON.stringify(["t": "autostart", "v": isAutoStart]))
        default:
            break
        }
    }

    // ---------------------------------------------------------------- 权限
    @objc private func openPermission() {
        let need = permissionNeed.isEmpty ? "accessibility" : permissionNeed
        if need != "automation" {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        let anchor = need == "automation" ? "Privacy_Automation" : "Privacy_Accessibility"
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(u) }
    }

    // ---------------------------------------------------------------- 分享：保存到"图片/Desktopia"，放进剪贴板，预览发回设置页
    private func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f.string(from: Date())
    }

    private func decodeDataURL(_ s: String) -> Data? {
        let b64 = s.firstIndex(of: ",").map { String(s[s.index(after: $0)...]) } ?? s
        return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
    }

    private func onShareImage(_ thumb: String?, _ png: String?, _ err: String?) {
        guard err == nil, let png, let bytes = decodeDataURL(png) else {
            Log.write("生成分享图失败：\(err ?? "")")
            return postShareResult(false, nil, err ?? I18n.t("errNoImage"))
        }
        do {
            try FileManager.default.createDirectory(at: Paths.shareDir, withIntermediateDirectories: true)
            let url = Paths.shareDir.appendingPathComponent("Desktopia \(timestamp()).png")
            try bytes.write(to: url)
            lastShare = url
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(bytes, forType: .png)
            if let img = NSImage(data: bytes), let tiff = img.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
            Log.write("已生成分享图：\(url.path)")
            settingsWin?.post(JSON.stringify(["t": "shareResult", "ok": true, "thumb": thumb ?? "", "path": url.path]))
        } catch {
            Log.write("保存分享图失败：\(error)")
            postShareResult(false, nil, error.localizedDescription)
        }
    }

    private func onShareVideo(_ mime: String?, _ poster: String?, _ video: String?, _ err: String?) {
        guard err == nil, let video, let bytes = decodeDataURL(video) else {
            Log.write("录分享动画失败：\(err ?? "")")
            return postShareResult(false, nil, err ?? I18n.t("errNoVideo"))
        }
        do {
            try FileManager.default.createDirectory(at: Paths.shareDir, withIntermediateDirectories: true)
            let name = "Desktopia \(timestamp())" + (mime == "video/webm" ? ".webm" : ".mp4")
            let url = Paths.shareDir.appendingPathComponent(name)
            try bytes.write(to: url)
            lastShare = url
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            Log.write("已录好分享动画：\(url.path)（\(bytes.count / 1024) KB）")
            let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            settingsWin?.post(JSON.stringify(["t": "shareResult", "ok": true, "kind": "video", "thumb": poster ?? "", "path": url.path,
                                              "url": "\(PageSchemeHandler.scheme)://share/\(enc)"]))
        } catch {
            Log.write("保存分享动画失败：\(error)")
            postShareResult(false, nil, error.localizedDescription)
        }
    }

    private func postShareResult(_ ok: Bool, _ path: String?, _ msg: String) {
        settingsWin?.post(JSON.stringify(["t": "shareResult", "ok": ok, "path": path.map { $0 as Any } ?? NSNull(), "msg": msg]))
    }

    // ---------------------------------------------------------------- 登录时打开（系统设置 → 通用 → 登录项）
    private var isAutoStart: Bool {
        if Paths.isolated { return false }
        return SMAppService.mainApp.status == .enabled
    }

    @objc private func toggleAutoStart() { setAutoStart(!isAutoStart) }

    private func setAutoStart(_ on: Bool) {
        if Paths.isolated { Log.write("隔离测试模式：不改登录项"); return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            Log.write(on ? "已打开登录时打开" : "已关闭登录时打开")
        } catch {
            Log.write("设置登录时打开失败：\(error)")
            if on && SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
        if on && SMAppService.mainApp.status == .requiresApproval { autostartWarn = true; SMAppService.openSystemSettingsLoginItems() }
        autoStartItem.state = isAutoStart ? .on : .off
    }

    // ---------------------------------------------------------------- 退出
    private func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = AppInfo.name
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    @objc func exit() {
        if exiting { return }
        exiting = true
        watch?.invalidate(); pollTimer?.invalidate()
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        if saveDue != nil { Settings.save() }
        settingsWin?.window.close()
        if let r = hotKeyRef { UnregisterEventHotKey(r) }
        if let s = statusItem { NSStatusBar.system.removeStatusItem(s) }
        surfaces.values.forEach { $0.shutdown() }
        surfaces.removeAll()
        // 先把系统壁纸恢复成用户原来的（异步，最多等 6 秒），再退出
        var finished = false
        let finish = {
            if finished { return }
            finished = true
            Log.write("退出")
            NSApp.terminate(nil)
        }
        match.stop { DispatchQueue.main.async(execute: finish) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: finish)
    }
}
