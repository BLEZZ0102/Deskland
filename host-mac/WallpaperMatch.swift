// Keeps the macOS wallpaper in step with the live scene: macOS hides every third-party desktop-level window
// while a widget is being dragged (and in Mission Control's new-desktop thumbnail), so the system picture shows
// through. Event-driven still snapshots of the WKWebView only; no Finder content or screen pixels are read.
// The original wallpaper settings are journaled first and restored on disable / quit / next launch.
// GPL-3.0-or-later; see LICENSE at the repository root.

import Cocoa
import WebKit

protocol SnapshotSource: AnyObject {
  var view: WKWebView { get }
  var ready: Bool { get }
  /// 壁纸窗口所在的桌面是不是当前桌面：系统设置壁纸只作用于当前桌面，不在就绝不能设（否则会改到别的桌面）
  var onActiveSpace: Bool { get }
}

final class DesktopPreview {
  static let preferenceKey = "matchSystemWallpaper"
  private let store = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
  private let folder = Paths.dataDir.appendingPathComponent("wallpaper-match", isDirectory: true)
  private let journal = WallpaperRestoreJournal(url: Paths.dataDir.appendingPathComponent("wallpaper-restore.plist"))
  private weak var page: SnapshotSource?
  private weak var screen: NSScreen?
  private var pending: DispatchWorkItem?
  private var busy = false
  private var recovering = true
  private var stopping = false
  private var disabledForSession = false
  private var needsRefresh = false
  private var uncertainApplication = false
  private var allowDifferentDesktop = false
  private var suspended = false
  private var captureGeneration = 0
  private var snapshotPending: Int?
  private var finishStop: (() -> Void)?

  var enabled: Bool { Settings.matchWallpaper && !disabledForSession }

  /// Recover before allowing a new snapshot, even when the preference was disabled meanwhile.
  func start() {
    guard !busy else { return }
    recovering = true
    busy = true
    restore { [weak self] succeeded in
      guard let self else { return }
      self.recovering = false
      self.busy = false
      if !succeeded { self.disabledForSession = true }
      self.continueWork()
    }
  }

  func setEnabled(_ enabled: Bool) {
    Settings.matchWallpaper = enabled; Settings.save()
    if enabled {
      disabledForSession = false
      stopping = false
      finishStop = nil
      needsRefresh = true
      guard !busy else { return }
      start()
    } else {
      stop {}
    }
  }

  /// Repeated icon changes coalesce into a single capture after their terrain transition ends.
  func schedule(page: SnapshotSource?, screen: NSScreen?, spaceChanged: Bool = false, delay: TimeInterval = 2.8) {
    self.page = page
    self.screen = screen
    if spaceChanged { allowDifferentDesktop = true }
    guard enabled, !stopping else { return }
    needsRefresh = true
    guard !busy, !recovering, !suspended else { return }
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.capture() }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  func setSuspended(_ suspended: Bool) {
    self.suspended = suspended
    if suspended {
      pending?.cancel()
      pending = nil
    } else if needsRefresh {
      schedule(page: page, screen: screen)
    }
  }

  /// Completion may be asynchronous while a setter propagates or the previous wallpaper restores.
  func stop(completion: @escaping () -> Void) {
    pending?.cancel()
    pending = nil
    needsRefresh = false
    stopping = true
    finishStop = completion
    if snapshotPending != nil {
      snapshotPending = nil
      busy = false
    }
    guard !busy else { return }
    restoreForStop()
  }

  private func continueWork() {
    if stopping { restoreForStop() }
    else if needsRefresh { schedule(page: page, screen: screen) }
  }

  private func restoreForStop() {
    busy = true
    restore { [weak self] succeeded in
      guard let self else { return }
      self.busy = false
      if !succeeded { self.disabledForSession = true }
      let completion = self.finishStop
      self.finishStop = nil
      completion?()
      if !self.stopping { self.continueWork() }
    }
  }

  private func readStore() throws -> Data {
    let attributes = try FileManager.default.attributesOfItem(atPath: store.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular,
      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    else { throw PreviewError("wallpaper store is not a regular file owned by the current user") }
    return try Data(contentsOf: store)
  }

  private func capture() {
    pending = nil
    guard enabled, !stopping, !busy, !suspended, let page, page.ready, let screen else { return }
    guard page.onActiveSpace else { needsRefresh = true; return }      // 回到壁纸所在的桌面时再截
    needsRefresh = false
    busy = true
    captureGeneration += 1
    let generation = captureGeneration
    snapshotPending = generation
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self, self.snapshotPending == generation else { return }
      self.snapshotPending = nil
      self.busy = false
      Log.write("壁纸同步：" + "desktop preview snapshot timed out; late callback discarded")
      self.continueWork()
    }
    let configuration = WKSnapshotConfiguration()
    configuration.afterScreenUpdates = false        // 不强制先刷新一帧（会卡一下）；直接拿当前画面
    page.view.takeSnapshot(with: configuration) { [weak self, weak page] image, error in
      guard let self, self.snapshotPending == generation else { return }
      self.snapshotPending = nil
      guard !self.stopping, !self.suspended, self.enabled, let page, self.page === page, page.ready else {
        self.busy = false
        self.continueWork()
        return
      }
      // 编码放到后台线程（全分辨率 PNG 在主线程上编码会让画面卡顿一下）；JPEG 0.92 快很多、体积也小
      guard error == nil, let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        Log.write("壁纸同步：scene snapshot failed")
        self.busy = false
        self.continueWork()
        return
      }
      DispatchQueue.global(qos: .utility).async { [weak self] in
        let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.applySnapshot(jpeg, page: page, screen: screen)
        }
      }
    }
  }

  // 读写系统壁纸存储、比较和合并恢复日志都是重活（存储里每个桌面一条，可能上百条）：全部放到这个后台串行队列，
  // 主线程只做"设壁纸"这一步和状态更新，画面不会因为同步壁纸而卡顿
  private let workQ = DispatchQueue(label: "deskland.wallpaper-match", qos: .utility)

  private func applySnapshot(_ encoded: Data?, page: SnapshotSource, screen: NSScreen) {
    // 截图到设置之间用户可能已经切走：先确认还在壁纸所在的桌面（在写恢复日志之前）
    guard let data = encoded, page.onActiveSpace else {
      if encoded != nil { needsRefresh = true }
      Log.write("壁纸同步：" + (encoded == nil ? "scene snapshot failed" : "left the wallpaper's desktop before applying; will retry there"))
      busy = false; continueWork(); return
    }
    let currentURL = NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL
    let allowDifferent = allowDifferentDesktop
    workQ.async { [weak self] in
      guard let self else { return }
      var result: Result<URL, Error>
      do {
        let current = try self.readStore()
        if let entry = try self.journal.load() {
          let plan = try self.journal.planRestore(current: current)
          let expectedURL = URL(string: entry.expectedImageURL)?.standardizedFileURL
          if plan.conflicts != 0 || (!allowDifferent && currentURL != expectedURL) { throw PreviewError("external wallpaper change detected") }
        }
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = self.folder.appendingPathComponent("scene-\(UUID().uuidString).jpg")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        // The expected URL is durable before the public setter, including its asynchronous work.
        if try self.journal.load() == nil {
          try self.journal.begin(original: current, expectedImageURL: url.absoluteString)
        } else {
          try self.journal.prepareApplication(current: current, expectedImageURL: url.absoluteString)
        }
        result = .success(url)
      } catch { result = .failure(error) }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        switch result {
        case .failure(let error):
          if (error as? PreviewError)?.message == "external wallpaper change detected" {
            self.disabledForSession = true
            Settings.matchWallpaper = false; Settings.save()
          }
          Log.write("壁纸同步：" + "desktop preview skipped: \(error.localizedDescription)")
          self.busy = false
          self.continueWork()
        case .success(let url):
          self.uncertainApplication = true
          do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
          } catch {
            // Keep the journal until we inspect the store; even a failed setter may have side effects.
            Log.write("壁纸同步：" + "desktop preview setter: \(error.localizedDescription)")
          }
          self.confirmApplication(url: url, screen: screen, remaining: 10)
        }
      }
    }
  }

  private func confirmApplication(url: URL, screen: NSScreen, remaining: Int,
                                  previous: Data? = nil, stableSamples: Int = 0) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self else { return }
      let visible = NSWorkspace.shared.desktopImageURL(for: screen)?.standardizedFileURL == url.standardizedFileURL
      self.workQ.async { [weak self] in
        guard let self else { return }
        enum Step { case done, again(Data, Int), retry, failed(String) }
        var step = Step.retry
        do {
          let current = try self.readStore()
          if try WallpaperRestore.referencesImage(current, url: url.absoluteString) && visible {
            let same = try previous.map {
              WallpaperRestore.semanticallyEqual(try WallpaperRestore.decode($0), try WallpaperRestore.decode(current))
            } ?? false
            let stable = same ? stableSamples + 1 : 1
            if stable >= 2 {
              try self.journal.recordApplied(current)
              self.cleanupSnapshots(current: current)
              step = .done
            } else { step = .again(current, stable) }
          }
        } catch { step = .failed(error.localizedDescription) }
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          switch step {
          case .done:
            self.uncertainApplication = false
            self.allowDifferentDesktop = false
            self.busy = false
            Log.write("壁纸同步：" + "desktop preview synchronized")
            self.continueWork()
            return
          case .again(let current, let stable) where remaining > 0:
            self.confirmApplication(url: url, screen: screen, remaining: remaining - 1, previous: current, stableSamples: stable)
            return
          case .failed(let why):
            Log.write("壁纸同步：" + "desktop preview verification: \(why)")
          default: break
          }
          if remaining > 0 {
            self.confirmApplication(url: url, screen: screen, remaining: remaining - 1)
          } else {
            // Never discard undo state for a setter whose eventual result is unknown.
            self.disabledForSession = true
            self.busy = false
            Log.write("壁纸同步：" + "desktop preview propagation timed out; recovery journal retained")
            self.continueWork()
          }
        }
      }
    }
  }

  private func restore(completion: @escaping (Bool) -> Void) {
    do {
      guard let entry = try journal.load() else { completion(true); return }
      let current = try readStore()
      if entry.applied == nil {
        if uncertainApplication {
          Log.write("壁纸同步：" + "desktop preview result still pending; retaining recovery journal for next launch")
          completion(false)
          return
        } else if try WallpaperRestore.referencesImage(current, url: entry.expectedImageURL) {
          // A process crash may leave the system agent finishing its setter. Require a stable
          // persisted state here as well before treating those changes as the final apply.
          confirmRecoveredApplication(expected: entry.expectedImageURL, previous: current, remaining: 10,
                                      completion: completion)
          return
        } else {
          // Only startup/recovery may prove a crashed setter never changed the durable before
          // state. Persist that proof so a crash during the undo remains recoverable too.
          try journal.confirmNotApplied(current: current)
        }
      }
      let plan = try journal.planRestore(current: current)
      if plan.changed {
        guard try readStore() == current else {
          throw PreviewError("wallpaper changed while preparing restoration; retaining journal")
        }
        let permissions = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions]
        try plan.data.write(to: store, options: .atomic)
        if let permissions { try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: store.path) }
        // The setter cannot reconstruct dynamic providers. Exact undo therefore uses the validated,
        // journaled private store schema; compatibility failures leave the journal intact.
        try restartWallpaperAgent()
        Log.write("壁纸同步：" + "desktop preview restored \(plan.restoredFields) owned wallpaper choices; preserved \(plan.conflicts) conflicts")
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + (plan.changed ? 0.8 : 0)) { [weak self] in
        guard let self else { return }
        do {
          let after = try self.readStore()
          let remaining = try self.journal.planRestore(current: after)
          guard !remaining.changed else { throw PreviewError("wallpaper restoration has not persisted") }
          try self.journal.clear()
          self.cleanupSnapshots(current: after)
          completion(true)
        } catch {
          Log.write("壁纸同步：" + "desktop preview restore verification failed; journal retained: \(error.localizedDescription)")
          completion(false)
        }
      }
    } catch {
      Log.write("壁纸同步：" + "desktop preview restore unavailable; journal retained: \(error.localizedDescription)")
      completion(false)
    }
  }

  private func confirmRecoveredApplication(expected: String, previous: Data, remaining: Int,
                                            completion: @escaping (Bool) -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self else { return }
      do {
        let current = try self.readStore()
        guard try WallpaperRestore.referencesImage(current, url: expected) else {
          throw PreviewError("pending preview changed during recovery; retaining journal")
        }
        if WallpaperRestore.semanticallyEqual(try WallpaperRestore.decode(previous), try WallpaperRestore.decode(current)) {
          try self.journal.recordApplied(current)
          self.restore(completion: completion)
        } else if remaining > 0 {
          self.confirmRecoveredApplication(expected: expected, previous: current, remaining: remaining - 1,
                                           completion: completion)
        } else {
          throw PreviewError("pending preview did not stabilize during recovery; retaining journal")
        }
      } catch {
        Log.write("壁纸同步：" + "desktop preview recovery failed: \(error.localizedDescription)")
        completion(false)
      }
    }
  }

  private func restartWallpaperAgent() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
    process.arguments = ["-u", NSUserName(), "WallpaperAgent"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
      throw PreviewError("could not restart the current user's WallpaperAgent")
    }
  }

  private func cleanupSnapshots(current: Data) {
    // Retain references held by both the live store and an unfinished undo journal. Do not touch
    // arbitrary support files, nor remove a frozen image still used by a conflicting/new Space.
    do {
      let entry = try journal.load()
      let protected = [current] + (entry.map { [$0.original, $0.baseline, $0.before] + ($0.applied.map { [$0] } ?? []) } ?? [])
      let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
      for file in files where file.lastPathComponent.hasPrefix("scene-") && ["png", "jpg"].contains(file.pathExtension) {
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        if entry?.expectedImageURL == file.absoluteString { continue }
        let retained = try protected.contains { try WallpaperRestore.referencesImage($0, url: file.absoluteString) }
        if !retained { try FileManager.default.removeItem(at: file) }
      }
    } catch { Log.write("壁纸同步：" + "desktop preview cleanup deferred") }
  }
}

private struct PreviewError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
