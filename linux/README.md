# Fieldscape for Fedora KDE / Plasma 6

Fieldscape is an independent Linux port of Deskland Preview's GPLv3 Beach and
Meadow themes. It is not an official Deskland or Fedora release. It uses its
own name and KDE's generic wallpaper icon, as requested by `TRADEMARKS.md`.
The existing Windows host and theme pages are unchanged.

## Install on Fedora KDE

Requirements: Plasma 6, Python 3, `kpackagetool6`, Qt 6 WebEngine and Qt's D-Bus
tool. Fedora package names:

```sh
sudo dnf install plasma-workspace qt6-qtwebengine qt6-qttools python3
```

From the repository root:

```sh
python3 linux/fieldscape.py install
python3 linux/fieldscape.py activate --screen 0 --theme beach
```

The install is per user and needs no root privileges. It installs a
`Plasma/Wallpaper` package, including the GPL source and notices, under
`$XDG_DATA_HOME/plasma/wallpapers/org.fieldscape.wallpaper` (normally
`~/.local/share/plasma/wallpapers/`). It requires no server, background Python
process, Node.js, additional startup entry or downloaded browser runtime.
Plasma restores the selected wallpaper on login.

Alternatively, right-click the desktop, choose **Desktop and Wallpaper**, and
select **Fieldscape** as the wallpaper type. Select Beach or Meadow, pause
manually, enable automatic pause, or change the landscape seed there.

The command-line controller supports each screen separately:

```sh
python3 linux/fieldscape.py status
python3 linux/fieldscape.py configure --screen 0 --theme meadow
python3 linux/fieldscape.py configure --screen 0 --pause yes
python3 linux/fieldscape.py configure --screen 0 --pause no --auto-pause yes
python3 linux/fieldscape.py activate --screen 1 --theme meadow
python3 linux/fieldscape.py restore
```

The first activation saves the previous plugin for each affected desktop under
`$XDG_STATE_HOME/fieldscape/previous-wallpapers.json`. The old wallpaper's own
settings are preserved in Plasma. `restore` switches back only desktops that
still use Fieldscape; it leaves subsequent user-selected wallpapers alone.
Automatic backups apply to command-line activation, not selections made in
KDE's settings dialog.

After updating an already-loaded package, Plasma may cache its old QML until
the next login or a desktop-shell refresh. Open applications stay running
during `systemctl --user restart plasma-plasmashell.service`, but the panel
and wallpaper briefly disappear.

## How it works

`WallpaperItem` embeds `Scene.qml`, a non-interactive Qt WebEngine view behind
the normal desktop icons. A document-creation script implements the upstream
`window.chrome.webview` message contract. The original `flat.html` and
`meadow.html` render the scenes and cap drawing at 30 fps.

Every 500 ms, the wallpaper locates its own containment's root Folder View
grid, reads visible delegates' icon and label geometry, and sends a message
only when the rectangles change. It does not read model roles containing
names or URLs, file contents, or another monitor's icons. Coordinates are
mapped into the wallpaper's logical space and multiplied by the web page's
own device-pixel ratio, including fractional display scaling.

KDE's task model pauses each wallpaper when a non-minimized maximized or
full-screen window covers that screen on the current virtual desktop and
activity. Showing the desktop overrides automatic pause. Manual pause
remains in effect. Remote access from the local scene is disabled.

With no desktop icons, Beach is open sea and Meadow is grass with its ambient
animation. Sample icons are never substituted for real desktop icons.

## Build a distributable package

```sh
python3 linux/fieldscape.py package /tmp/fieldscape-plasma.zip
kpackagetool6 --type Plasma/Wallpaper --install /tmp/fieldscape-plasma.zip
```

The ZIP includes the complete free-theme sources/assets, host QML, GPL license
and attribution notices. No paid theme implementation is present.

### Private themes from an official licensed installation

If you own the Wallpaper edition and have its official `Themes` directory,
import it into your user profile with:

```sh
python3 linux/fieldscape.py import-themes /path/to/Deskland/Themes
python3 linux/fieldscape.py themes
python3 linux/fieldscape.py configure --screen 0 --theme local-lake
```

The import copies supported theme files to `~/.local/share/fieldscape/private-themes/`
and adds the available themes to KDE's Fieldscape theme picker. It leaves paid
files outside the Git checkout and outside distributable ZIPs. To select the
same private theme on another screen, repeat the `configure` command with that
screen number. Keep the copied files private under your Deskland license.
Some seasonal themes, including Ski, are separate official downloads; obtain
their files through Deskland's own More Themes flow before importing them.

To remove it, select another wallpaper or run `restore`, then:

```sh
kpackagetool6 --type Plasma/Wallpaper --remove org.fieldscape.wallpaper
```

## Validation

For development, install `python3-pyside6`. Extract the built package to a
temporary directory and run the actual Qt component on a live display:

```sh
python3 linux/fieldscape.py package /tmp/fieldscape-plasma.zip
mkdir -p /tmp/fieldscape-test
unzip -o /tmp/fieldscape-plasma.zip -d /tmp/fieldscape-test
python3 linux/tests/scene_smoke.py /tmp/fieldscape-test --output /tmp/fieldscape-shots
python3 -m unittest discover -s linux/tests -p 'test_*.py'
```

The rendering test checks both themes: WebGL, host readiness, initial icon
layout, changed coordinates, empty layout, animation frame advancement,
pause/resume and screenshots. It also works with `QT_SCALE_FACTOR=1.5` to
check physical/logical coordinate conversion.

Tested on Fedora 44 KDE Plasma 6.7.5 / Wayland with Qt 6.11.2: both theme
renders, native installation/activation, real Folder View icon add/remove,
theme switching, manual/automatic pause configuration and original-wallpaper
restoration. Multi-screen operation is supported by independent wallpaper
instances; exhaustive mixed-DPI and hotplug testing remains outstanding.

## Scope and limitations

- Plasma 6 only; GNOME and Xfce need different desktop integrations.
- Real icon adaptation uses Plasma's private Folder View scene structure.
  If that changes, icons may stop being detected; the scene uses an empty
  layout instead of guessing positions. Desktop widgets are not icon targets.
- The port exposes theme, seed and pause settings. Upstream's full settings
  interface and image/video sharing are not hosted yet.
- Meadow's existing upstream behavior does not settle changes made while
  manually paused until it resumes. No upstream theme code is patched here.
- Mobile GPUs, other Plasma/Qt versions, login persistence and monitor
  hotplug need wider testing before upstream submission.

An earlier Linux implementation exists in upstream PR #13. This port takes a
smaller native-Plasma approach: direct geometry messages within each desktop,
without an icon-writer widget, shell polling or GTK/static-wallpaper fallback.

## 简体中文

Fieldscape 是基于 Deskland Preview 两个 GPLv3 免费主题的独立 Linux 移植，
不是官方发行版。适用于 Fedora KDE / Plasma 6，支持 Wayland。
运行 `python3 linux/fieldscape.py install` 安装当前用户壁纸插件，
再运行 `python3 linux/fieldscape.py activate --screen 0 --theme beach` 启用。
右击桌面，在壁纸设置中选择 Fieldscape，可切换沙滩和草地、暂停及调整种子。
运行 `python3 linux/fieldscape.py restore` 恢复之前的壁纸。
仅读取当前桌面图标及标签的位置和大小，不读取文件名或文件内容。
目前未承载完整设置页及分享功能，不支持 GNOME 或 Xfce。
