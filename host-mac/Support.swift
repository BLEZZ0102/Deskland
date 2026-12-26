import AppKit

// 数据目录、日志、设置、界面语言、主题清单：与 Windows 宿主（host/DesktopHost.cs、host/Themes.cs）一一对应。
// macOS 数据保存在 ~/Library/Application Support/Desktopia；可用 DESKLAND_PROFILE_DIR 指向别处（测试隔离）。

enum Paths {
    static let isolated: Bool = {
        if let p = ProcessInfo.processInfo.environment["DESKLAND_PROFILE_DIR"], p.hasPrefix("/") { return true }
        return false
    }()

    static let dataDir: URL = {
        if let p = ProcessInfo.processInfo.environment["DESKLAND_PROFILE_DIR"], p.hasPrefix("/") {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Desktopia", isDirectory: true)
    }()

    /// 主题页面目录：DESKLAND_PAGES（开发用）→ 包内 Resources/prototype → 可执行文件旁边的 ../prototype
    static let pageDir: URL = {
        let fm = FileManager.default
        if let p = ProcessInfo.processInfo.environment["DESKLAND_PAGES"], fm.fileExists(atPath: p + "/themes.json") {
            return URL(fileURLWithPath: p, isDirectory: true).resolvingSymlinksInPath()
        }
        if let r = Bundle.main.resourceURL?.appendingPathComponent("prototype", isDirectory: true),
           fm.fileExists(atPath: r.appendingPathComponent("themes.json").path) {
            return r.resolvingSymlinksInPath()
        }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        return exe.appendingPathComponent("../prototype", isDirectory: true).standardizedFileURL
    }()

    static var shareDir: URL {
        let pics = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first!
        return pics.appendingPathComponent("Desktopia", isDirectory: true)
    }

    /// 改名前的数据目录（Deskland Preview 时代）：第一次以 Desktopia 运行时把设置搬过来
    static func migrateFromDeskland() {
        guard !isolated else { return }
        let fm = FileManager.default
        let old = dataDir.deletingLastPathComponent().appendingPathComponent("DesklandPreview", isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: dataDir.appendingPathComponent("settings.json").path) else { return }
        ensureDataDir()
        for name in ["settings.json", "welcome.shown"] {
            try? fm.copyItem(at: old.appendingPathComponent(name), to: dataDir.appendingPathComponent(name))
        }
    }

    static func ensureDataDir() {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    }
}

enum Log {
    static let fileURL = Paths.dataDir.appendingPathComponent("host.log")
    private static let queue = DispatchQueue(label: "deskland.log")
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func write(_ msg: String) {
        let line = formatter.string(from: Date()) + "  " + msg + "\n"
        queue.async {
            Paths.ensureDataDir()
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path), let size = attrs[.size] as? Int, size > 1_000_000 {
                let old = fileURL.deletingLastPathComponent().appendingPathComponent("host.old.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if let h = try? FileHandle(forWritingTo: fileURL) {
                h.seekToEndOfFile()
                h.write(line.data(using: .utf8)!)
                try? h.close()
            } else {
                try? line.data(using: .utf8)!.write(to: fileURL)
            }
        }
        #if DEBUG
        FileHandle.standardError.write(line.data(using: .utf8)!)
        #endif
    }
}

enum JSON {
    static func parse(_ s: String) -> Any? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }

    static func stringify(_ o: Any) -> String {
        guard JSONSerialization.isValidJSONObject(o) || o is String || o is NSNumber,
              let d = try? JSONSerialization.data(withJSONObject: o, options: [.fragmentsAllowed]) else { return "null" }
        return String(data: d, encoding: .utf8) ?? "null"
    }

    static func read(_ url: URL) -> Any? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
}

// 用户设置：当前主题 + 每个主题改过的参数（没改过的用主题默认值）
enum Settings {
    static let fileURL = Paths.dataDir.appendingPathComponent("settings.json")
    static var theme = "beach"
    static var lang = "auto"
    static var params: [String: [String: Any]] = [:]
    static var matchWallpaper = true                     // 系统壁纸跟随画面：调度中心的桌面缩略图显示的是系统壁纸，同步后能看到当前画面（静止的一帧）
    static var pauseWhenCovered = false                  // true：被窗口盖住 / 锁屏时暂停省电；默认不停（恢复时不会一顿一跳）
    static var allSpaces = false                         // false：只在选中的那个桌面显示，其他桌面保持各自的壁纸
    static var spaceUUID: String?                        // 选中的桌面（主桌面的 uuid 可能是空字符串）

    static func load() {
        guard let root = JSON.read(fileURL) as? [String: Any] else { return }
        if let t = root["theme"] as? String { theme = t }
        if let l = root["lang"] as? String { lang = l }
        if let m = root["matchSystemWallpaper"] as? Bool { matchWallpaper = m }
        if let a = root["allSpaces"] as? Bool { allSpaces = a }
        if let c = root["pauseWhenCovered"] as? Bool { pauseWhenCovered = c }
        if let u = root["space"] as? String { spaceUUID = u }
        if let p = root["params"] as? [String: Any] {
            for (k, v) in p { if let d = v as? [String: Any] { params[k] = d } }
        }
        Log.write("已读取设置：主题 \(theme)")
    }

    static func save() {
        Paths.ensureDataDir()
        var root: [String: Any] = ["version": 1, "theme": theme, "lang": lang, "params": params, "matchSystemWallpaper": matchWallpaper, "allSpaces": allSpaces, "pauseWhenCovered": pauseWhenCovered]
        if let spaceUUID { root["space"] = spaceUUID }
        do {
            let d = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try d.write(to: fileURL, options: .atomic)
        } catch { Log.write("保存设置失败：\(error)") }
    }

    static func forTheme(_ t: String) -> [String: Any] { params[t] ?? [:] }
}

// 界面语言：prototype/i18n/<语言>.json 的 host 部分给菜单和提示；有 xxxMac 版本时优先用（Windows 专用说法换成 macOS 说法）
enum I18n {
    static let supported = ["zh-CN", "en"]
    static var code = "en", sys = "en"
    private static var cur: [String: Any]?, en: [String: Any]?, zh: [String: Any]?

    static func systemLanguage() -> String {
        let pref = (Locale.preferredLanguages.first ?? "en").lowercased()
        return pref.hasPrefix("zh") ? "zh-CN" : "en"
    }

    static func load(_ setting: String) {
        sys = systemLanguage()
        code = supported.contains(setting) ? setting : sys
        zh = read("zh-CN")
        en = read("en")
        cur = code == "zh-CN" ? zh : en
        Log.write("界面语言：\(code)（设置：\(setting)，系统：\(sys)）")
    }

    private static func read(_ c: String) -> [String: Any]? {
        let url = Paths.pageDir.appendingPathComponent("i18n/\(c).json")
        return (JSON.read(url) as? [String: Any])?["host"] as? [String: Any]
    }

    static func t(_ key: String, _ vars: [String: String] = [:]) -> String {
        var str: String = key
        outer: for k in [key + "Mac", key] {
            for table in [cur, en, zh] {
                if let v = table?[k] as? String { str = v; break outer }
            }
        }
        for (k, v) in vars { str = str.replacingOccurrences(of: "{\(k)}", with: v) }
        return str
    }
}

// 主题清单：prototype/themes.json。只加载 status = ready 且 product = free 的主题（体验版）
enum Themes {
    private static func find(_ id: String) -> [String: Any]? {
        guard let root = JSON.read(Paths.pageDir.appendingPathComponent("themes.json")) as? [String: Any],
              let list = root["themes"] as? [[String: Any]] else {
            Log.write("读取 themes.json 失败")
            return nil
        }
        return list.first { ($0["id"] as? String) == id && ($0["status"] as? String) == "ready" }
    }

    static func page(for id: String) -> String? { find(id)?["page"] as? String }

    static func allowed(_ id: String) -> Bool {
        guard let t = find(id), t["page"] is String else { return false }
        return (t["product"] as? String) == "free"
    }
}

enum AppInfo {
    static let name = "Desktopia"
    static let bundleID = Bundle.main.bundleIdentifier ?? "app.desktopia.mac"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0" }
}
