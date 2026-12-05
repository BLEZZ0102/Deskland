#!/usr/bin/env python3
"""Build, install and control the Fieldscape Plasma 6 wallpaper (stdlib only)."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

PLUGIN = "org.fieldscape.wallpaper"
ROOT = Path(__file__).resolve().parents[1]
STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "fieldscape"


def plasma(script):
    binary = shutil.which("qdbus6") or shutil.which("qdbus-qt6")
    if not binary:
        raise SystemExit("Install qt6-qttools (qdbus-qt6) first.")
    run = subprocess.run([binary, "org.kde.plasmashell", "/PlasmaShell",
                          "org.kde.PlasmaShell.evaluateScript", script],
                         check=True, capture_output=True, text=True)
    return run.stdout.strip()


def package(output):
    output = output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="fieldscape-") as tmp:
        stage = Path(tmp) / PLUGIN
        shutil.copytree(ROOT / "linux/plasma" / PLUGIN, stage,
                        ignore=shutil.ignore_patterns("scene"))
        scene = stage / "contents/scene"
        scene.mkdir()
        for name in ("flat.html", "meadow.html", "beach-palms.js", "meadow-boy.js",
                     "meadow-cat.js", "share.js"):
            shutil.copy2(ROOT / "prototype" / name, scene / name)
        shutil.copytree(ROOT / "prototype/assets", scene / "assets")
        for name in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md", "TRADEMARKS.md"):
            shutil.copy2(ROOT / name, stage / name)
        with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
            for path in sorted(stage.rglob("*")):
                if path.is_file():
                    archive.write(path, path.relative_to(stage))
    print(output)
    return output


def status():
    return json.loads(plasma('print(JSON.stringify(desktops().map(d => ({id:d.id,'
                             'screen:d.screen,plugin:d.wallpaperPlugin}))))'))


def activate(screen, theme):
    before = [d for d in status() if d["screen"] == screen]
    if not before:
        raise SystemExit(f"No active desktop on screen {screen}.")
    STATE.mkdir(parents=True, exist_ok=True)
    backup = STATE / "previous-wallpapers.json"
    saved = json.loads(backup.read_text()) if backup.exists() else []
    for desktop in before:
        if desktop["plugin"] != PLUGIN and not any(d["id"] == desktop["id"] for d in saved):
            saved.append(desktop)
    temporary = backup.with_suffix(".tmp")
    temporary.write_text(json.dumps(saved, indent=2) + "\n")
    temporary.replace(backup)
    # Original plugin settings remain untouched in their own config group.
    plasma(f'for (const d of desktops()) {{ if (d.screen !== {screen}) continue; '
           f'd.wallpaperPlugin={json.dumps(PLUGIN)}; '
           f'd.currentConfigGroup=["Wallpaper",{json.dumps(PLUGIN)},"General"]; '
           f'd.writeConfig("Theme",{json.dumps(theme)}); }}')
    print(json.dumps(status(), indent=2))


def configure(screen, key, value):
    plasma(f'for (const d of desktops()) {{ if (d.screen !== {screen} || '
           f'd.wallpaperPlugin !== {json.dumps(PLUGIN)}) continue; '
           f'd.currentConfigGroup=["Wallpaper",{json.dumps(PLUGIN)},"General"]; '
           f'd.writeConfig({json.dumps(key)},{json.dumps(value)}); }}')


def restore():
    backup = STATE / "previous-wallpapers.json"
    if not backup.exists():
        raise SystemExit("No saved wallpaper state.")
    saved = json.loads(backup.read_text())
    # Only restore desktops that still use this plugin. Preserve user changes.
    plasma(f'const saved={json.dumps(saved)}; for (const d of desktops()) {{ '
           f'if (d.wallpaperPlugin !== {json.dumps(PLUGIN)}) continue; '
           'const old=saved.find(x=>x.id===d.id); if(old) d.wallpaperPlugin=old.plugin; }')
    print(json.dumps(status(), indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    build = sub.add_parser("package")
    build.add_argument("output", type=Path)
    sub.add_parser("install")
    active = sub.add_parser("activate")
    active.add_argument("--screen", type=int, default=0)
    active.add_argument("--theme", choices=("beach", "meadow"), default="beach")
    config = sub.add_parser("configure")
    config.add_argument("--screen", type=int, default=0)
    config.add_argument("--theme", choices=("beach", "meadow"))
    config.add_argument("--pause", choices=("yes", "no"))
    config.add_argument("--auto-pause", choices=("yes", "no"))
    config.add_argument("--seed", type=int)
    sub.add_parser("status")
    sub.add_parser("restore")
    args = parser.parse_args()
    if args.command == "package":
        package(args.output)
    elif args.command == "install":
        with tempfile.TemporaryDirectory(prefix="fieldscape-install-") as tmp:
            archive = package(Path(tmp) / "fieldscape.zip")
            existing = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "plasma/wallpapers" / PLUGIN
            subprocess.run(["kpackagetool6", "--type", "Plasma/Wallpaper",
                            "--upgrade" if existing.exists() else "--install", str(archive)], check=True)
    elif args.command == "activate":
        activate(args.screen, args.theme)
    elif args.command == "configure":
        for key, value in (("Theme", args.theme), ("Paused", args.pause),
                           ("AutoPause", args.auto_pause), ("Seed", args.seed)):
            if value is not None:
                if key in ("Paused", "AutoPause"):
                    value = value == "yes"
                configure(args.screen, key, value)
    elif args.command == "status":
        print(json.dumps(status(), indent=2))
    elif args.command == "restore":
        restore()


if __name__ == "__main__":
    main()
