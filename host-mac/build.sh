#!/bin/bash
# 从源码构建 macOS 版 Desktopia：只需要 Xcode 命令行工具（swiftc），不需要 Xcode 工程。
#   host-mac/build.sh            构建 host-mac/build/Desktopia.app（页面复制进包内）
#   host-mac/build.sh --dev      页面用符号链接指向仓库里的 prototype/，改主题后菜单"重新载入"即可
#   host-mac/build.sh --universal  同时编译 arm64 和 x86_64
#   host-mac/build.sh --dmg        另外打包 build/Desktopia-<版本>.dmg（带"应用程序"快捷方式）和 .sha256
# 正式签名与公证（可选，思路来自 pythoninthegrass 的 Mac 移植）：
#   DESKLAND_SIGN_IDENTITY="Developer ID Application: …"  用开发者证书签名（加固运行时 + 时间戳），否则本地 ad-hoc 签名
#   DESKLAND_NOTARY_PROFILE=<notarytool 钥匙串配置名>     配合 --dmg：提交公证、等待结果、装订票据、用 spctl 验证
set -euo pipefail
# 从 App 里运行时环境变量很少（没有 LANG），中文紧挨着 $变量 会被当成变量名的一部分：固定用 UTF-8
export LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
DEV=0; UNIVERSAL=0; DMG=0
for a in "$@"; do
  case "$a" in
    --dev) DEV=1 ;;
    --universal) UNIVERSAL=1 ;;
    --dmg) DMG=1 ;;
    *) echo "未知参数：$a"; exit 2 ;;
  esac
done

VERSION="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "$ROOT/tools/version.json")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "版本号无效：$VERSION"; exit 1; }
BUNDLE_ID="app.desktopia.mac"
APP="build/Desktopia.app"
MIN_OS="13.0"
SOURCES=(Updater.swift Support.swift Spaces.swift Desktop.swift Web.swift WallpaperRestore.swift WallpaperMatch.swift Wallpaper.swift SettingsWindow.swift AppController.swift main.swift)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

compile() {  # $1 = arch
  swiftc -O -swift-version 5 -target "$1-apple-macos$MIN_OS" -module-name Desktopia \
    -framework AppKit -framework WebKit -framework Carbon -framework ServiceManagement -framework ApplicationServices \
    -o "build/obj/Desktopia-$1" "${SOURCES[@]}"
}
if [[ $UNIVERSAL == 1 ]]; then
  compile arm64; compile x86_64
  lipo -create -output "$APP/Contents/MacOS/Desktopia" build/obj/Desktopia-arm64 build/obj/Desktopia-x86_64
else
  ARCH="$(uname -m)"; compile "$ARCH"
  cp "build/obj/Desktopia-$ARCH" "$APP/Contents/MacOS/Desktopia"
fi

sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUNDLE_ID__/$BUNDLE_ID/g" -e "s/__MIN_OS__/$MIN_OS/g" Info.plist > "$APP/Contents/Info.plist"
# 自更新用：源码文件夹和构建时的提交（DMG 版不需要，--dmg 时不写，分享出去的包里没有本机路径）
if [[ $DMG == 0 ]] && git -C "$ROOT" rev-parse HEAD >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Add :DesktopiaSourceRepo string $ROOT" -c "Add :DesktopiaCommit string $(git -C "$ROOT" rev-parse HEAD)" "$APP/Contents/Info.plist"
fi

# 图标：host-mac/AppIcon.png 生成 .icns
ICONSET="build/obj/AppIcon.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
cp AppIcon.png build/obj/icon.png   # Desktopia 自己的图标
for s in 16 32 128 256; do
  sips -z $s $s build/obj/icon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d build/obj/icon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# 主题页面
if [[ $DEV == 1 ]]; then
  ln -s "$ROOT/prototype" "$APP/Contents/Resources/prototype"
else
  rsync -a --delete --exclude '.DS_Store' --exclude 'serve.mjs' "$ROOT/prototype/" "$APP/Contents/Resources/prototype/"
fi

# 签名：有开发者证书就正式签（加固运行时 + 时间戳），否则 ad-hoc。ad-hoc 时指定固定的指定要求，
# 让重新构建后"辅助功能 / 自动化"授权尽量保持有效
if [[ -n "${DESKLAND_SIGN_IDENTITY:-}" ]]; then
  codesign --force --sign "$DESKLAND_SIGN_IDENTITY" --identifier "$BUNDLE_ID" --timestamp \
    --options runtime --entitlements entitlements.plist "$APP"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" \
    --options runtime --entitlements entitlements.plist "$APP"
fi
codesign --verify --strict "$APP"
/usr/libexec/PlistBuddy -c "Print :LSUIElement" "$APP/Contents/Info.plist" | grep -q true || { echo "Info.plist 缺少 LSUIElement"; exit 1; }

if [[ $DMG == 1 ]]; then
  STAGE="build/obj/dmg"; OUT="build/Desktopia-$VERSION.dmg"
  rm -rf "$STAGE" "$OUT"; mkdir -p "$STAGE"
  if [[ $DEV == 1 ]]; then echo "--dmg 不能和 --dev 一起用（包里的页面是符号链接）"; exit 2; fi
  cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "Desktopia" -srcfolder "$STAGE" -ov -format UDZO "$OUT"
  if [[ -n "${DESKLAND_SIGN_IDENTITY:-}" ]]; then codesign --force --sign "$DESKLAND_SIGN_IDENTITY" --timestamp "$OUT"; fi
  if [[ -n "${DESKLAND_NOTARY_PROFILE:-}" ]]; then
    [[ -n "${DESKLAND_SIGN_IDENTITY:-}" ]] || { echo "公证需要 DESKLAND_SIGN_IDENTITY"; exit 1; }
    xcrun notarytool submit "$OUT" --keychain-profile "$DESKLAND_NOTARY_PROFILE" --wait
    xcrun stapler staple "$OUT"
    spctl -a -t open --context context:primary-signature -v "$OUT"
  fi
  (cd build && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256")
  echo "安装包：host-mac/$OUT"
fi

echo "构建完成：host-mac/${APP}（版本 ${VERSION}）"
