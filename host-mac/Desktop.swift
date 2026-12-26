import AppKit
import ApplicationServices

// 桌面信息：屏幕几何（菜单栏 / 程序坞占用的边）、桌面图标、桌面小组件、"有窗口盖住整个桌面"的判断。
// 坐标约定（与 Windows 宿主相同）：发给页面的矩形是"相对主屏左上角的物理像素"，页面再除以 devicePixelRatio。
// macOS 的辅助功能 / AppleScript / CGWindowList 都用"主屏左上角为原点、单位为点"的全局坐标。

struct DesktopScreen: Equatable {
    var id: CGDirectDisplayID
    var frame: NSRect        // Cocoa 坐标（左下角原点）
    var visible: NSRect      // 去掉菜单栏和程序坞
    var scale: CGFloat
    var safe: [Int]          // 上, 右, 下, 左（点 = CSS px）
    var topLeft: CGRect      // 全局"主屏左上角为原点"坐标里的整块屏幕（与辅助功能 / CGWindowList 一致）
    var isPrimary: Bool

    /// 所有显示器；第一个是有菜单栏的主屏（全局坐标原点）
    static func all() -> [DesktopScreen] {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.enumerated().compactMap { i, s in
            guard let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let f = s.frame, v = s.visibleFrame
            let safe = [f.maxY - v.maxY, f.maxX - v.maxX, v.minY - f.minY, v.minX - f.minX].map { max(0, Int($0.rounded())) }
            return DesktopScreen(id: num.uint32Value, frame: f, visible: v, scale: s.backingScaleFactor, safe: safe,
                                 topLeft: CGRect(x: f.minX, y: primaryMaxY - f.maxY, width: f.width, height: f.height), isPrimary: i == 0)
        }
    }
    static func primary() -> DesktopScreen? { all().first }

    var pixelSize: (w: Int, h: Int) { (Int((frame.width * scale).rounded()), Int((frame.height * scale).rounded())) }

    /// 全局左上角原点的点坐标矩形 → 本屏物理像素 [l, t, r, b]
    func pixels(_ r: CGRect) -> [Int] {
        let x0 = r.minX - topLeft.minX, y0 = r.minY - topLeft.minY
        return [x0, y0, x0 + r.width, y0 + r.height].map { Int(($0 * scale).rounded()) }
    }

    /// 可用区域（去掉菜单栏和程序坞），全局左上角原点
    var visibleTopLeft: CGRect {
        CGRect(x: visible.minX, y: topLeft.minY + (frame.maxY - visible.maxY), width: visible.width, height: visible.height)
    }
    var boundsTopLeft: CGRect { topLeft }

    /// 每个矩形只交给与它重叠面积最大的那块屏幕（并列时主屏优先），一个图标不会被两块屏幕同时画
    static func assign(_ rects: [CGRect], to screens: [DesktopScreen]) -> [CGDirectDisplayID: [CGRect]] {
        var out: [CGDirectDisplayID: [CGRect]] = [:]
        for r in rects where r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0 {
            var best: DesktopScreen?, bestArea: CGFloat = 0
            for s in screens {
                let i = s.topLeft.intersection(r)
                let a = i.isNull ? 0 : i.width * i.height
                if a > bestArea { bestArea = a; best = s }
            }
            if let best { out[best.id, default: []].append(r) }
        }
        return out
    }
}

// 系统设置里"在桌面上显示项目 / 小组件"的开关（Finder、台前调度）
enum DesktopPrefs {
    private static func bool(_ domain: String, _ key: String) -> Bool? {
        CFPreferencesAppSynchronize(domain as CFString)
        guard let v = CFPreferencesCopyAppValue(key as CFString, domain as CFString) else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    static var stageManager: Bool { bool("com.apple.WindowManager", "GloballyEnabled") ?? false }

    /// 桌面图标是否显示：Finder 的 CreateDesktop，以及 系统设置 → 桌面与程序坞 → "显示项目：在桌面上 / 在台前调度中"
    static var iconsShown: Bool {
        if bool("com.apple.finder", "CreateDesktop") == false { return false }
        if stageManager { return !(bool("com.apple.WindowManager", "HideDesktop") ?? false) }
        return !(bool("com.apple.WindowManager", "StandardHideDesktopIcons") ?? false)
    }

    /// 桌面小组件是否显示："显示小组件：在桌面上 / 在台前调度中"
    static var widgetsShown: Bool {
        if stageManager { return !(bool("com.apple.WindowManager", "StageManagerHideWidgets") ?? false) }
        return !(bool("com.apple.WindowManager", "StandardHideWidgets") ?? false)
    }

    /// 现场判断桌面项目有没有被系统藏起来（"点按墙纸以显示桌面"、台前调度）：
    /// 在桌面图标层上，访达的图标窗口和"窗口管理器"的遮挡窗口谁在前面（只看位置、层级和透明度）。
    /// 返回 nil 表示没有可用信号，交给偏好设置判断。思路来自 Jeremy Day 的 Mac 宿主。
    static func iconsHiddenLive(screen: DesktopScreen) -> Bool? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        let full = screen.topLeft.width * screen.topLeft.height
        for w in list {                                            // 前面的窗口先出现
            guard (w[kCGWindowLayer as String] as? Int) == iconLevel,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            let i = r.intersection(screen.topLeft)
            guard !i.isNull, i.width * i.height >= full * 0.98 else { continue }
            switch w[kCGWindowOwnerName as String] as? String {
            case "Finder": return false
            case "WindowManager": return true
            default: continue
            }
        }
        return nil
    }

    /// 访达"使用叠放"：图标被收进叠放，AppleScript 读到的位置不可靠，只能靠辅助功能
    static var stacksOn: Bool {
        CFPreferencesAppSynchronize("com.apple.finder" as CFString)
        guard let d = CFPreferencesCopyAppValue("DesktopViewSettings" as CFString, "com.apple.finder" as CFString) as? [String: Any] else { return false }
        if let g = d["GroupBy"] as? String { return g != "None" }
        return false
    }
}

struct IconSample {
    var rects: [CGRect]          // 全局点坐标（左上角原点）
    var source: String           // "ax" / "script"
}

enum IconReadError: Error { case notAuthorized, unavailable(String) }

// ---------------------------------------------------------------- 读取桌面图标
// 首选辅助功能（访达的桌面是一个 AXScrollArea，每个图标是其中的一个元素，位置、大小准确，叠放也正确）；
// 没有辅助功能权限时退回 AppleScript（要"自动化 → 访达"权限，只有图标中心点，图标和文字的范围按访达的显示选项估算）。
// 所有调用都在后台串行队列里做，访达卡住时不会拖住主线程。
final class IconReader {
    private let queue = DispatchQueue(label: "deskland.icons", qos: .utility)
    private var desktopAreas: [AXUIElement] = []
    private var finderPid: pid_t = 0
    private var script: NSAppleScript?
    private var labelFont: (size: CGFloat, font: NSFont)?
    private(set) var lastSource = ""

    var axTrusted: Bool { AXIsProcessTrusted() }

    func read(completion: @escaping (Result<IconSample, IconReadError>) -> Void) {
        queue.async {
            let r = self.readSync()
            DispatchQueue.main.async { completion(r) }
        }
    }

    private func readSync() -> Result<IconSample, IconReadError> {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            return .failure(.unavailable("访达没有运行"))
        }
        if finder.processIdentifier != finderPid { finderPid = finder.processIdentifier; desktopAreas = [] }
        if AXIsProcessTrusted() {
            if let rects = readAX() { lastSource = "ax"; return .success(IconSample(rects: rects, source: "ax")) }
        }
        let r = readScript()
        if case .success = r { lastSource = "script" }
        return r
    }

    // ---- 辅助功能 ----
    private func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    private func frame(_ e: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = attr(e, kAXPositionAttribute), let sv = attr(e, kAXSizeAttribute),
              CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
        AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        AXValueGetValue(sv as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
    private func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }

    /// 访达的桌面滚动区域：每块显示器一个（描述是 "desktop"；被本地化时退而求其次，找和某块屏幕一样大的）
    private func findDesktopAreas() -> [AXUIElement] {
        let app = AXUIElementCreateApplication(finderPid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let sizes = NSScreen.screens.map { $0.frame.size }
        var level = [app], named: [AXUIElement] = [], sized: [AXUIElement] = []
        for _ in 0..<3 {
            var next: [AXUIElement] = []
            for e in level {
                for c in children(e) {
                    if IconReader.menuRoles.contains(role(c)) { continue }        // 菜单栏不是桌面（访达有窗口时曾误把菜单项当成图标）
                    if role(c) == kAXScrollAreaRole {
                        let desc = (attr(c, kAXDescriptionAttribute) as? String ?? "").lowercased()
                        if desc == "desktop" { named.append(c) }
                        else if let f = frame(c), sizes.contains(where: { abs(f.width - $0.width) < 2 && abs(f.height - $0.height) < 2 }) { sized.append(c) }
                    }
                    next.append(c)
                }
            }
            if !named.isEmpty { return named }
            level = next
        }
        // 没找到名为 desktop 的区域：只接受和屏幕一样大的滚动区域，而且得真有子元素；否则交给 AppleScript
        return sized.filter { !children($0).isEmpty }
    }

    private static let containerRoles: Set<String> = [kAXGroupRole, kAXListRole, kAXScrollAreaRole, "AXLayoutArea", "AXOutline"]
    private static let menuRoles: Set<String> = [kAXMenuBarRole, kAXMenuBarItemRole, kAXMenuRole, kAXMenuItemRole, kAXWindowRole]

    private func readAX() -> [CGRect]? {
        if desktopAreas.isEmpty || desktopAreas.contains(where: { attr($0, kAXRoleAttribute) == nil }) { desktopAreas = findDesktopAreas() }   // 访达重启后元素失效
        guard !desktopAreas.isEmpty else { return nil }
        var out: [CGRect] = []
        var seen: [String: CGRect] = [:]
        var level = desktopAreas.flatMap { children($0) }
        for _ in 0..<3 {
            var next: [AXUIElement] = []
            for e in level {
                let r = role(e)
                if IconReader.menuRoles.contains(r) { continue }
                if IconReader.containerRoles.contains(r) { next.append(contentsOf: children(e)); continue }
                // 访达给的是"图标 + 文件名"的整体范围（实测与 AppleScript 中心点 + 显示选项推算的结果一致）
                guard let f = frame(e), f.width > 8, f.height > 8, f.width < 1000, f.height < 1000, out.count < 2000 else { continue }
                out.append(f)
                let name = (attr(e, kAXTitleAttribute) as? String) ?? (attr(e, kAXFilenameAttribute) as? String) ?? ""
                if !name.isEmpty { seen[name] = f }
            }
            level = next
            if level.isEmpty { break }
        }
        return keepCovered(out, seen: seen)
    }

    /// 访达窗口开着时，辅助功能给的桌面图标列表不可靠（实测：有时只剩 1 个、或混进别的东西）。
    /// 列表变少、或屏幕上有访达窗口时（最多每秒一次），用 AppleScript 问访达"桌面上到底有哪些项目、在哪"当准：
    /// 访达列出的项目：辅助功能给了就用它的精确范围；没给但位置没变就沿用上次的精确范围；位置变了就用 AppleScript 推算的范围。
    /// 访达没列出的东西一律不算。真正删掉的图标访达也不再列出，照常消失。
    private var axKnown: [String: CGRect] = [:]
    private var lastTruthCheck = Date.distantPast
    private func keepCovered(_ rects: [CGRect], seen: [String: CGRect]) -> [CGRect] {
        let finderWindowOpen = ((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []).contains { w in
            (w[kCGWindowOwnerPID as String] as? Int32) == finderPid && (w[kCGWindowLayer as String] as? Int) == 0
        }
        let ordered = { (d: [String: CGRect]) in d.sorted { $0.key < $1.key }.map { $0.value } }   // 固定顺序：顺序一变页面就以为布局变了
        let shrank = seen.count < axKnown.count || rects.count != seen.count
        guard shrank || finderWindowOpen else {
            axKnown = seen
            return rects
        }
        // 访达的 AppleScript 最多每秒问一次；中间沿用上次核对的结果
        if Date().timeIntervalSince(lastTruthCheck) < 1.0, !axKnown.isEmpty {
            var merged = axKnown
            for (name, r) in seen where merged[name] != nil { merged[name] = r }
            axKnown = merged
            return ordered(merged)
        }
        lastTruthCheck = Date()
        guard case .success(let truth) = readScriptNamed() else {
            // 问不到访达：保守一点，列表变少时沿用上次的
            if shrank && !axKnown.isEmpty { return ordered(axKnown) }
            axKnown = seen
            return rects
        }
        var known: [String: CGRect] = [:]
        for (name, est) in truth {
            if let ax = seen[name] { known[name] = ax }
            else if let last = axKnown[name], hypot(last.midX - est.midX, (last.minY + 34) - (est.minY + 34)) < 8 || abs(last.midX - est.midX) < 6 && abs(last.minY - est.minY) < 8 { known[name] = last }
            else { known[name] = est }
        }
        if FileManager.default.fileExists(atPath: Paths.dataDir.appendingPathComponent("debug-icons").path) {
            Log.write("调试 图标核对：辅助功能 \(seen.count) 个，访达 \(truth.count) 个 → \(known.count) 个；访达窗口=\(finderWindowOpen)")
        }
        axKnown = known
        return ordered(known)
    }

    // ---- AppleScript（访达） ----
    private static let source = """
    with timeout of 3 seconds
      tell application "Finder"
        set opts to icon view options of window of desktop
        set lp to "bottom"
        if label position of opts is right then set lp to "right"
        set n to count of items of desktop
        if n is 0 then return {{}, {}, icon size of opts, text size of opts, lp}
        return {desktop position of every item of desktop, name of every item of desktop, icon size of opts, text size of opts, lp}
      end tell
    end timeout
    """

    private func readScript() -> Result<IconSample, IconReadError> {
        switch readScriptNamed() {
        case .success(let named): return .success(IconSample(rects: named.map { $0.1 }, source: "script"))
        case .failure(let e): return .failure(e)
        }
    }

    private func readScriptNamed() -> Result<[(String, CGRect)], IconReadError> {
        if script == nil {
            script = NSAppleScript(source: IconReader.source)
            var err: NSDictionary?
            script?.compileAndReturnError(&err)
            if let err { return .failure(.unavailable("编译 AppleScript 失败：\(err)")) }
        }
        var err: NSDictionary?
        guard let res = script?.executeAndReturnError(&err) else {
            let num = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
            if num == -1743 || num == -1744 { return .failure(.notAuthorized) }        // errAEEventNotPermitted
            return .failure(.unavailable("AppleScript 出错 \(num)：\(err?[NSAppleScript.errorMessage] ?? "")"))
        }
        guard res.numberOfItems >= 5 else { return .failure(.unavailable("AppleScript 结果不完整")) }
        let posList = res.atIndex(1)!, nameList = res.atIndex(2)!
        let iconSize = CGFloat(res.atIndex(3)!.int32Value), textSize = CGFloat(res.atIndex(4)!.int32Value)
        let labelRight = res.atIndex(5)!.stringValue == "right"
        var points: [CGPoint] = []
        // 只有一个图标时 desktop position 可能直接是 {x, y}，不是 {{x, y}}
        if posList.numberOfItems == 2, posList.atIndex(1)?.numberOfItems == 0 {
            points.append(CGPoint(x: CGFloat(posList.atIndex(1)!.int32Value), y: CGFloat(posList.atIndex(2)!.int32Value)))
        } else if posList.numberOfItems > 0 {
            for i in 1...posList.numberOfItems {
                guard let p = posList.atIndex(i), p.numberOfItems >= 2 else { continue }
                points.append(CGPoint(x: CGFloat(p.atIndex(1)!.int32Value), y: CGFloat(p.atIndex(2)!.int32Value)))
            }
        }
        var named: [(String, CGRect)] = []
        for (i, c) in points.enumerated() {
            let name = nameList.numberOfItems > i ? (nameList.atIndex(i + 1)?.stringValue ?? "") : ""
            named.append((name, withLabel(center: c, icon: iconSize > 0 ? iconSize : 64, name: name, textSize: textSize > 0 ? textSize : 12, labelRight: labelRight)))
        }
        return .success(named)
    }

    /// 访达桌面的一格：图标图片（以 center 为中心）+ 文件名（下方最多两行，或右侧）
    private func withLabel(center c: CGPoint, icon: CGFloat, name: String, textSize: CGFloat, labelRight: Bool) -> CGRect {
        if labelFont?.size != textSize { labelFont = (textSize, NSFont.systemFont(ofSize: textSize)) }
        let font = labelFont!.font
        let textW = (name as NSString).size(withAttributes: [.font: font]).width + 8
        let lineH = ceil(textSize * 1.25)
        if labelRight {
            let maxW = max(120, icon * 2.2)
            let lines = min(2, max(1, Int(ceil(textW / maxW))))
            let w = icon + 6 + min(textW, maxW), h = max(icon, CGFloat(lines) * lineH + 4)
            return CGRect(x: c.x - icon / 2 - 2, y: c.y - h / 2, width: w + 4, height: h)
        }
        let maxW = max(icon + 40, 100)
        let lines = min(2, max(1, Int(ceil(textW / maxW))))
        let w = max(icon + 8, min(textW, maxW)), h = icon + 6 + CGFloat(lines) * lineH + 4
        return CGRect(x: c.x - w / 2, y: c.y - icon / 2 - 2, width: w, height: h)
    }
}

// ---------------------------------------------------------------- 桌面小组件
// macOS 14 起，桌面小组件是"通知中心"进程的窗口，层级在桌面图标之上一点（-2147483601 左右）。
// 只读窗口的位置和大小，不需要任何权限（不读窗口名字和内容）。
enum WidgetReader {
    private static var ncPids: Set<pid_t> = []
    private static var ncCheckedAt = Date.distantPast

    private static func notificationCenterPids() -> Set<pid_t> {
        if Date().timeIntervalSince(ncCheckedAt) > 5 || ncPids.isEmpty {
            ncPids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").map { $0.processIdentifier })
            ncCheckedAt = Date()
        }
        return ncPids
    }

    /// 所有屏幕上的小组件（全局坐标）。只要桌面图标层之上两层（真正放好的小组件）：
    /// 拖动时系统会临时加半透明的"落点"窗口（再低一层）和抬起的那个（普通窗口之上），都不算。
    static func read(screens: [DesktopScreen]) -> [CGRect] {
        let pids = notificationCenterPids()
        guard !pids.isEmpty, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow)), normal = Int(CGWindowLevelForKey(.normalWindow))
        var out: [CGRect] = []
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let layer = w[kCGWindowLayer as String] as? Int, layer >= iconLevel + 2, layer < normal,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            if (w[kCGWindowAlpha as String] as? Double ?? 1) < 0.5 { continue }
            if screens.contains(where: { r.width >= $0.topLeft.width - 2 && r.height >= $0.topLeft.height - 2 }) { continue }   // 整屏的通知中心面板
            if r.width < 40 || r.height < 40 || !screens.contains(where: { $0.topLeft.intersects(r) }) { continue }
            out.append(r)
        }
        return out.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
    }
}

// ---------------------------------------------------------------- 有窗口最大化 / 铺满可用区域时暂停
enum CoverCheck {
    /// 普通窗口把可用区域盖住了：一个窗口铺满，或几个窗口拼起来盖住 94% 以上（32×20 的采样格）。
    /// 返回遮挡的程序名（几个就列几个）；没盖住返回 nil。思路来自 willi 的 Mac 移植。
    static func coveringApp(screen: DesktopScreen) -> String? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        let area = screen.visibleTopLeft.insetBy(dx: 2, dy: 2)
        var rects: [(CGRect, String)] = []
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) >= 0.95,
                  !["WindowManager", "Dock", "Window Server"].contains(w[kCGWindowOwnerName as String] as? String ?? ""),   // 系统的手势遮罩、台前调度缩略图不算"程序窗口"
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.intersects(area) else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? "?"
            if r.contains(area) { return owner }
            rects.append((r, owner))
        }
        guard !rects.isEmpty else { return nil }
        let cols = 32, rows = 20
        var covered = 0
        var owners = Set<String>()
        for y in 0..<rows {
            for x in 0..<cols {
                let pt = CGPoint(x: area.minX + (CGFloat(x) + 0.5) * area.width / CGFloat(cols),
                                 y: area.minY + (CGFloat(y) + 0.5) * area.height / CGFloat(rows))
                if let hit = rects.first(where: { $0.0.contains(pt) }) { covered += 1; owners.insert(hit.1) }
            }
        }
        return covered >= Int(Double(cols * rows) * 0.94) ? owners.sorted().joined(separator: "、") : nil
    }
}
