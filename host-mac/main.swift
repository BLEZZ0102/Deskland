import AppKit

// 命令行参数（与 Windows 版一致）：
//   无参数        启动壁纸并打开设置；已运行时打开设置
//   --autostart   后台启动，不弹设置（系统登录项启动时由 Apple 事件判断，不需要这个参数）
//   --settings    打开设置
//   --menu        打开菜单栏菜单
//   --exit        正常退出（恢复系统壁纸）
//   --share-image / --share-video  让正在运行的实例生成一张分享图 / 录一段分享动画（测试用）

let args = Set(CommandLine.arguments.dropFirst())

func send(_ c: Command) {
    DistributedNotificationCenter.default().postNotificationName(AppController.commandNote, object: c.rawValue, userInfo: nil, deliverImmediately: true)
}

Paths.migrateFromDeskland()
// 单实例：数据目录里的文件锁，进程退出（包括崩溃）时系统自动释放；开发版和正式版共用同一个数据目录也不会同时跑两份
Paths.ensureDataDir()
let lockFD = open(Paths.dataDir.appendingPathComponent("instance.lock").path, O_CREAT | O_RDWR, 0o600)
let running = lockFD < 0 || flock(lockFD, LOCK_EX | LOCK_NB) != 0

if args.contains("--exit") {
    if running { send(.exit) }
    exit(0)
}
if running {                                               // 已在运行：把命令交给正在运行的实例
    send(args.contains("--share-image") ? .shareImage : args.contains("--share-video") ? .shareVideo : args.contains("--menu") ? .menu : .settings)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)                        // 不占程序坞、不出现在 ⌘Tab
let controller = AppController(showSettings: !args.contains("--autostart"))
app.delegate = controller
if args.contains("--menu") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { send(.menu) } }
app.run()
