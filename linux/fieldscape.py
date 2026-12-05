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
import uuid

PLUGIN = "org.fieldscape.wallpaper"
ROOT = Path(__file__).resolve().parents[1]
STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "fieldscape"
DATA = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "fieldscape"


def local_themes():
    library = DATA / "local-themes.json"
    return json.loads(library.read_text()) if library.exists() else []


def theme_config(theme):
    if theme in ("beach", "meadow"):
        return {"Theme": theme, "LocalThemeUrl": "", "LocalThemeSettings": "{}"}
    selected = next((t for t in local_themes() if t["id"] == theme), None)
    if not selected:
        raise SystemExit(f"Unknown theme: {theme}. Import its local files first.")
    return {"Theme": theme, "LocalThemeUrl": selected["url"],
            "LocalThemeSettings": json.dumps(selected["params"])}


def import_themes(source):
    """Keep user-supplied theme files outside the repo and public package."""
    source = source.resolve()
    manifest = source / "themes.json"
    if not manifest.is_file():
        raise SystemExit("Choose a theme library directory containing themes.json.")
    registry = json.loads(manifest.read_text())
    candidates = []
    english_file = source / "i18n/en.json"
    english = json.loads(english_file.read_text()).get("themes", {}) if english_file.is_file() else {}
    for theme in registry.get("themes", []):
        page = theme.get("page", "")
        path = (source / page).resolve()
        if not page or not path.is_relative_to(source) or not path.is_file():
            continue
        params = {p["key"]: p["default"] for g in theme.get("groups", [])
                  for p in g.get("params", []) if "key" in p and "default" in p}
        candidates.append((theme, path.relative_to(source), params))
    if not candidates:
        raise SystemExit("No local theme pages found in this library.")
    destination = DATA / "private-themes" / uuid.uuid4().hex
    if destination.is_relative_to(source):
        raise SystemExit("Source directory must be separate from Fieldscape's data directory.")
    allowed = {".html", ".htm", ".js", ".mjs", ".css", ".json", ".png", ".jpg", ".jpeg",
               ".webp", ".gif", ".svg", ".ico", ".avif", ".mp4", ".webm", ".woff", ".woff2",
               ".ttf", ".otf", ".glsl", ".vert", ".frag", ".txt"}
    for path in source.rglob("*"):
        if path.is_symlink() or not path.is_file() or path.suffix.lower() not in allowed:
            continue
        relative = path.relative_to(source)
        if any(part.startswith(".") for part in relative.parts):
            continue
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, target)
    imported = []
    for theme, page, params in candidates:
        imported.append({"id": "local-" + theme["id"],
                         "name": english.get(theme["id"], {}).get("name", theme.get("name", theme["id"])) + " (local)",
                         "url": (destination / page).as_uri(), "params": params})
    replaced = {t["id"] for t in imported}
    merged = [t for t in local_themes() if t["id"] not in replaced] + imported
    library = DATA / "local-themes.json"
    temporary = library.with_suffix(".tmp")
    temporary.write_text(json.dumps(merged, indent=2) + "\n")
    temporary.replace(library)
    for desktop in status():
        if desktop["screen"] >= 0 and desktop["plugin"] == PLUGIN:
            configure(desktop["screen"], "LocalThemes", json.dumps(merged))
    print(json.dumps([{"id": t["id"], "name": t["name"]} for t in imported], indent=2))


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
    settings = theme_config(theme)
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
           f'const settings={json.dumps(settings)}; '
           'for(const key of Object.keys(settings)) d.writeConfig(key,settings[key]); }')
    configure(screen, "LocalThemes", json.dumps(local_themes()))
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
    imported = sub.add_parser("import-themes")
    imported.add_argument("source", type=Path)
    sub.add_parser("themes")
    active = sub.add_parser("activate")
    active.add_argument("--screen", type=int, default=0)
    active.add_argument("--theme", default="beach")
    config = sub.add_parser("configure")
    config.add_argument("--screen", type=int, default=0)
    config.add_argument("--theme")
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
    elif args.command == "import-themes":
        import_themes(args.source)
    elif args.command == "themes":
        print(json.dumps(local_themes(), indent=2))
    elif args.command == "configure":
        if args.theme is not None:
            for key, value in theme_config(args.theme).items():
                configure(args.screen, key, value)
        for key, value in (("Paused", args.pause),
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
