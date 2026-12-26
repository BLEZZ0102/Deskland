import AppKit

// 自更新（私有版）：构建时把源码文件夹和当时的提交写进 Info.plist。
// 检查：git fetch 跟踪分支，比较"构建时的提交"和远端最新提交；有新提交就提示。
// 更新：git pull --ff-only → host-mac/build.sh → 用新包替换正在运行的这个 .app → 重新打开。
// 从 DMG 安装、本机没有源码文件夹的用户没有这个功能（菜单里不显示）。
final class Updater {
    struct Status { let behind: Int; let error: String? }

    let repo: String?
    let builtCommit: String?
    private(set) var behind = 0
    private let queue = DispatchQueue(label: "desktopia.updater", qos: .utility)
    static let logURL = Paths.dataDir.appendingPathComponent("update.log")

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let path = info["DesktopiaSourceRepo"] as? String
        repo = path.flatMap { FileManager.default.fileExists(atPath: $0 + "/.git") ? $0 : nil }
        builtCommit = info["DesktopiaCommit"] as? String
    }

    var available: Bool { repo != nil && builtCommit != nil }

    /// 用登录 shell 跑命令（拿到 Homebrew 等 PATH，git 的 gh 凭据助手也能用）
    @discardableResult
    /// timeout：超时就结束子进程（例如网络或系统权限提示卡住时，不让检查一直挂着）
    private func shell(_ cmd: String, log: Bool = false, timeout: TimeInterval = 90) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", cmd]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        let out = String(data: data, encoding: .utf8) ?? ""
        if log, let h = try? FileHandle(forWritingTo: Updater.logURL) { h.seekToEndOfFile(); h.write(Data(("$ " + cmd + "\n" + out + "\n").utf8)); try? h.close() }
        return (p.terminationStatus, out)
    }

    private func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    func check(_ done: @escaping (Status) -> Void) {
        guard let repo, let built = builtCommit else { return done(Status(behind: 0, error: "no source folder")) }
        queue.async { [weak self] in
            guard let self else { return }
            let fetch = self.shell("git -C \(self.q(repo)) fetch --quiet 2>&1", timeout: 60)
            let count = self.shell("git -C \(self.q(repo)) rev-list --count \(built)..@{u} 2>&1")
            let n = Int(count.out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let err = fetch.status != 0 ? fetch.out.trimmingCharacters(in: .whitespacesAndNewlines) : (count.status != 0 ? count.out : nil)
            DispatchQueue.main.async {
                self.behind = n
                Log.write(err == nil ? "检查更新：落后 \(n) 个提交" : "检查更新失败：\(err!)")
                done(Status(behind: n, error: err))
            }
        }
    }

    /// 拉取、重建、替换并重启；出错时回调错误信息（详细输出在 update.log）
    func update(onError: @escaping (String) -> Void, relaunch: @escaping () -> Void) {
        guard let repo else { return onError("no source folder") }
        let appPath = Bundle.main.bundlePath
        queue.async { [weak self] in
            guard let self else { return }
            Paths.ensureDataDir()
            try? Data().write(to: Updater.logURL)
            func fail(_ msg: String) { DispatchQueue.main.async { onError(msg) } }
            if self.shell("cd \(self.q(repo)) && git diff --quiet && git diff --cached --quiet", log: true).status != 0 {
                return fail(I18n.t("updateDirty"))
            }
            guard self.shell("git -C \(self.q(repo)) pull --ff-only 2>&1", log: true).status == 0 else { return fail(I18n.t("updateFailed", ["path": Updater.logURL.path])) }
            guard self.shell("\(self.q(repo + "/host-mac/build.sh")) 2>&1", log: true, timeout: 900).status == 0 else { return fail(I18n.t("updateFailed", ["path": Updater.logURL.path])) }
            // 等当前进程退出后再替换并打开新版本（运行中的 .app 不能直接覆盖）
            let built = repo + "/host-mac/build/Desktopia.app"
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done; ditto \(self.q(built)) \(self.q(appPath)) && open \(self.q(appPath))"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", script]
            do { try p.run() } catch { return fail("\(error)") }
            Log.write("更新：已构建新版本，退出后替换 \(appPath) 并重新打开")
            DispatchQueue.main.async { relaunch() }
        }
    }
}
