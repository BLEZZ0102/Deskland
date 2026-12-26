# Desktopia for macOS: technical guide

This is a native Swift/AppKit app that runs the theme pages in `prototype/` as a live wallpaper behind the macOS desktop icons. For the overview, themes and FAQ, see the [main README](../README.md). This page covers how the app is built and how it behaves.

## Build

You need macOS 13 or later and the Xcode command line tools (`xcode-select --install`). No Xcode project is needed.

```bash
host-mac/build.sh                       # host-mac/build/Desktopia.app
host-mac/build.sh --dev                 # pages symlinked to prototype/: edit a theme, then choose Reload
host-mac/build.sh --universal --dmg     # Apple silicon + Intel, plus a shareable DMG and .sha256
```

| Variable | Effect |
| --- | --- |
| `DESKLAND_SIGN_IDENTITY="Developer ID Application: …"` | Sign with the hardened runtime and a timestamp instead of an ad-hoc signature |
| `DESKLAND_NOTARY_PROFILE=<profile>` | With `--dmg`: submit to Apple notarisation, wait, staple the ticket and check with `spctl` |

An ad-hoc build is signed with a fixed designated requirement (`identifier "app.desktopia.mac"`), so macOS privacy grants usually survive a rebuild. A build made from a git clone (without `--dmg`) also stores the source folder and commit in `Info.plist`, which is what the updater uses.

## Permissions

| Permission | Why | Where |
| --- | --- | --- |
| Accessibility (recommended) | Reads the exact icon and label frame of every desktop icon from Finder, including Stacks | Privacy & Security → Accessibility → Desktopia |
| Automation → Finder (fallback) | Without Accessibility, gets icon centres via AppleScript and estimates labels from Finder's view options | Asked on first use |
| Files in Downloads, Desktop or Documents | Only the updater needs this, and only when the source clone lives there | Asked on first update check |

Desktop widgets need no permission: only window bounds are read. If tracking stops after a rebuild, run `tccutil reset Accessibility app.desktopia.mac` and allow the app again.

## Window layers and desktops

- **Scene window** sits at `kCGDesktopWindowLevel`: above the macOS wallpaper picture, below Finder icons and widgets, and ignoring the mouse. In single-desktop mode it belongs to one Space and slides away with it. In all-desktops mode it joins every Space and stays put.
- **Lift window** is created up front at `kCGDesktopIconWindowLevel`, kept transparent and ordered behind Finder's icons. When you press a desktop widget, the web view moves into it until shortly after the drop. macOS hides every third-party desktop-level window during a widget lift, and decides this by the level a window was created at, so changing the level at that moment doesn't help. If macOS covers the icons for click-to-reveal, this window orders itself above that cover.
- **Spaces** are identified by reading SkyLight's managed-display-spaces through `dlsym`. This is read-only, and if it isn't available the app falls back to showing on all desktops.

## Icons, widgets and screens

- **Poller:** one shared reader for every display. It reads every 0.1 s while you drag and for 2 s after a mouse-up, every 0.4 s normally (1 s with AppleScript) and every 2 s while everything is paused. It doesn't read during sleep or a user switch.
- **Icons:** read from Finder's desktop `AXScrollArea` areas, never its menu bar or windows. With a Finder window open, Finder's accessibility list is unreliable (it drops icons, sometimes to none). So whenever the list shrinks or a Finder window is on screen, it's checked against Finder's own item list via AppleScript, at most once a second:
  - Icons that are listed keep their exact frame, or their last frame if they haven't moved.
  - Icons that have moved use Finder's position.
  - Anything Finder doesn't list is ignored.
  - The output order is fixed, so pages don't see phantom changes.
  - With Stacks on and no Accessibility permission, only widgets are sent.
- **Hidden icons:** "Show items" preferences plus a live check of whether Finder's icon window or WindowManager's cover is in front.
- **Widgets:** Notification Center windows two levels above the icon layer, with alpha of at least 0.5. Drag placeholders and the lifted widget are ignored. A widget only counts as gone after 1.2 s (immediately while a widget is lifted), because macOS briefly removes widgets from the window list during desktop switches.
- **Screens:** each rect goes to the display it overlaps most. Every display gets `?safe=top,right,bottom,left` from `visibleFrame` and reloads when the menu bar or Dock changes.
- **Messages to pages:** `{t:"icons", vis, r, w}` in physical pixels, sent only when something changed.
- **Cursor:** about 30 times a second, `NSEvent.mouseLocation` is converted to each display's page coordinates and sent as `{t:"cursor", x, y}`, only when it changes and not while paused. A display the cursor isn't on gets `-10000` once. No permission is needed.

## Pause, lock and the wallpaper picture

- **Pauses** only for manual pause, display sleep, a user switch or the lock screen. With **Pause when covered (save battery)**, it also pauses for occlusion, a window covering at least 94% of the usable area (32×20 sample grid) and the screensaver. WebKit's own occlusion throttling, page-visibility suppression and App Nap are all disabled, so only this logic decides.
- **Animation clock:** the pages use a clock that only advances while playing, so a pause never causes a jump.
- **Match system wallpaper** (adapted from Jeremy Day's port): a still frame of the scene becomes the macOS wallpaper picture for the Desktopia desktop only. It's refreshed every 30 s and after layout changes, and is never applied to another Space. On lock, the scene freezes and that exact frame is applied, so unlocking resumes from what the lock screen showed.
- **Restore journal:** the original wallpaper settings are recorded first and restored on disable, on quit, or on the next launch after a crash. Snapshot encoding and all wallpaper-store work run on a background queue.

## Updates

**Check for Updates…** and an automatic check (2 minutes after launch, then every 6 hours) fetch the tracked branch and count commits ahead of the build. Updating does the following:
1. Refuses if the clone has uncommitted changes.
2. Runs `git pull --ff-only` and `host-mac/build.sh`, logged to `~/Library/Application Support/Desktopia/update.log`.
3. Waits for the app to quit, copies the new build over the running app and opens it.

Every step has a time limit.

## Command line

| Argument | Behaviour |
| --- | --- |
| none | Start and open Settings; if already running, open Settings in the running copy |
| `--autostart` | Start without Settings (login launches are detected automatically) |
| `--settings` / `--menu` | Open Settings or the menu in the running instance |
| `--exit` | Quit and restore the original wallpaper |
| `--share-image` / `--share-video` | Make the running instance save a share image or clip (for testing) |

A single instance is enforced with a lock on `instance.lock` in the data folder. SIGTERM and SIGINT quit cleanly.

## Files and debugging

| Path | Contents |
| --- | --- |
| `~/Library/Application Support/Desktopia/` | `settings.json`, `host.log`, `update.log`, `wallpaper-restore.plist`, `wallpaper-match/` |
| `~/Pictures/Desktopia/` | Shared images and clips |

- `DESKLAND_PROFILE_DIR=/abs/path` isolates settings and logs, and never touches Login Items.
- `DESKLAND_DEBUG_RECTS=1` logs every icon and widget rectangle.
- Page errors and frame stalls longer than 150 ms are written to `host.log`.
- Settings carry over from the old Deskland Preview data folder on first launch.

## Mapping to the Windows host

| Windows (`host/`, original Deskland) | macOS (Desktopia) |
| --- | --- |
| WebView2 under `Progman` / `WorkerW` | `NSWindow` at desktop level + icon-level lift window, `WKWebView` with a `window.chrome.webview` shim |
| `LVM_GETITEMRECT` in Explorer | Finder Accessibility, with an AppleScript fallback |
| Taskbar (48 px at the bottom) | Menu bar and Dock on any side via `?safe=` |
| `https://app.local/` | `deskland://app/` (scheme handler with Range support) |
| Tray icon, Ctrl+Alt+H | Menu bar icon, ⌃⌥H |
| Run key / Startup folder | `SMAppService` login item |

## Credits

This app takes ideas and code from other community Mac ports of Deskland:
- **Jeremy Day** (`JeremyADay/Deskland`, branch `macos-next`): wallpaper match and restore journal, mouse-up refresh, hidden-icon detection, separate pause reasons, transition fixes.
- **tmhoule:** one window per display, and icon assignment by largest overlap.
- **pythoninthegrass:** signing and notarisation pipeline, single-instance lock, login-item detection.
- **willi:** coverage grid, drag-time refresh.

## Known limitations

- The lock screen and Mission Control thumbnails can only show a still picture, and the thumbnails also include that desktop's open windows.
- Widget appearance (Dark, Clear, Tinted) is drawn by macOS. Desktopia can't make widgets translucent.
- The Intel slice of `--universal` builds is untested. The linker warns that a Swift compatibility library has no x86_64 slice.
