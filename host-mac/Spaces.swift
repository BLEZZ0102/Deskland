import AppKit

// 桌面（调度中心里的"桌面 1 / 2 / 3"）：只读取当前桌面的标识，用来把壁纸只放在用户选中的那一个桌面上。
// macOS 没有公开接口，这里用窗口管理工具常用的只读私有调用（SkyLight 的 CGSCopyManagedDisplaySpaces），
// 运行时用 dlsym 查找；找不到就当作"不支持"，退回到所有桌面都显示。不移动、不修改任何桌面。
enum Spaces {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyManaged = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let mainConnection: MainConnection? = handle.flatMap { dlsym($0, "SLSMainConnectionID") ?? dlsym($0, "CGSMainConnectionID") }
        .map { unsafeBitCast($0, to: MainConnection.self) }
    private static let copyManaged: CopyManaged? = handle.flatMap { dlsym($0, "SLSCopyManagedDisplaySpaces") ?? dlsym($0, "CGSCopyManagedDisplaySpaces") }
        .map { unsafeBitCast($0, to: CopyManaged.self) }

    static var supported: Bool { mainConnection != nil && copyManaged != nil }

    /// 主屏当前桌面的 uuid（主屏的第一个显示器条目；"每个显示器有单独的空间"关掉时只有一个条目）
    static func currentUUID() -> String? {
        guard let main = mainConnection, let copy = copyManaged,
              let list = copy(main())?.takeRetainedValue() as? [[String: Any]], let first = list.first,
              let current = first["Current Space"] as? [String: Any] else { return nil }
        return current["uuid"] as? String
    }
}
