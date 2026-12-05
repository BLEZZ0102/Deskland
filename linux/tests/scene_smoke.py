#!/usr/bin/env python3
"""Exercise the actual wallpaper component with Qt WebEngine on a live display."""
import argparse
import json
import sys
from pathlib import Path

from PySide6.QtCore import QEventLoop, QTimer, QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQuick import QQuickView
from PySide6.QtQml import QQmlComponent
from PySide6.QtWebEngineQuick import QtWebEngineQuick

parser = argparse.ArgumentParser()
parser.add_argument("package", type=Path)
parser.add_argument("--output", type=Path, required=True)
parser.add_argument("--library", type=Path, help="Optional local themes.json library to validate privately")
args = parser.parse_args()
QtWebEngineQuick.initialize()
app = QGuiApplication(sys.argv)
view = QQuickView()
view.setResizeMode(QQuickView.SizeRootObjectToView)
view.resize(960, 640)
base = QUrl.fromLocalFile(str(args.package.resolve() / "contents/ui/Smoke.qml"))
component = QQmlComponent(view.engine())
component.setData(b'''import QtQuick
Scene {
    signal evaluated(string value)
    function evaluate(source) { webView.runJavaScript(source, value => evaluated(String(value))) }
}''', base)
instance = component.create()
assert instance, component.errors()
view.setContent(base, component, instance)
assert view.status() == QQuickView.Ready, view.errors()
root = view.rootObject()
view.show()


def wait(ms):
    loop = QEventLoop()
    QTimer.singleShot(ms, loop.quit)
    loop.exec()


def js(source):
    loop = QEventLoop()
    result = []
    def receive(value):
        result.append(value)
        loop.quit()
    root.evaluated.connect(receive)
    root.evaluate(source)
    QTimer.singleShot(5000, loop.quit)
    loop.exec()
    root.evaluated.disconnect(receive)
    assert result, "JavaScript timed out"
    return result[0]


def metrics():
    return json.loads(js("JSON.stringify({ready:iconsSeen, count:icons.length, x:icons[0]?.x, paused:paused, width:cv.width, height:cv.height, webgl:!!gl, dpr:devicePixelRatio})"))


args.output.mkdir(parents=True, exist_ok=True)
results = []
if args.library:
    library = args.library.resolve()
    entries = json.loads((library / "themes.json").read_text())["themes"]
    for entry in entries:
        page = library / entry.get("page", "missing")
        if not page.is_file():
            continue
        root.setProperty("localThemeUrl", QUrl.fromLocalFile(str(page)))
        root.setProperty("rectangles", [[100, 100, 164, 184], [400, 250, 464, 334]])
        wait(200)
        for _ in range(50):
            wait(200)
            if root.property("ready"):
                break
        assert root.property("ready"), f'{entry["id"]}: handshake failed'
        wait(1700)
        assert root.property("scriptErrors") == 0, f'{entry["id"]}: JavaScript errors'
        state = json.loads(js("JSON.stringify({icons:typeof icons !== 'undefined' ? icons.length : null, frame:typeof frameN !== 'undefined' ? frameN : null, paused:typeof paused !== 'undefined' ? paused : null})"))
        image = view.grabWindow()
        colors = {image.pixelColor(x, y).rgba() for x in range(0, image.width(), 40)
                  for y in range(0, image.height(), 40)}
        assert len(colors) > 10, f'{entry["id"]}: blank/flat render'
        assert image.save(str(args.output / (entry["id"] + ".png")))
        root.setProperty("paused", True)
        wait(300)
        paused = js("typeof paused !== 'undefined' ? paused : null")
        assert paused in ("true", "null"), f'{entry["id"]}: pause lost'
        root.setProperty("paused", False)
        wait(300)
        results.append({"theme": entry["id"], "ready": True, "script_errors": 0,
                        "sampled_colors": len(colors), "state": state})
    print(json.dumps(results, indent=2))
    view.close()
    sys.exit(0)
for theme in ("beach", "meadow"):
    root.setProperty("theme", theme)
    root.setProperty("rectangles", [[100, 100, 164, 184], [400, 250, 464, 334]])
    root.setProperty("paused", False)
    for _ in range(50):
        wait(200)
        if root.property("ready"):
            break
    assert root.property("ready"), f"{theme}: host handshake failed"
    wait(1800)
    assert root.property("scriptErrors") == 0, f"{theme}: JavaScript errors"
    initial = metrics()
    assert initial["ready"] and initial["webgl"] and initial["count"] == 2, initial
    assert initial["x"] == 100, initial
    first = js("frameN")
    wait(300)
    assert js("frameN") != first, f"{theme}: animation frozen"
    root.setProperty("rectangles", [[250, 130, 314, 214]])
    wait(1400)
    moved = metrics()
    assert moved["count"] == 1 and moved["x"] == 250, moved
    root.setProperty("paused", True)
    wait(300)
    assert metrics()["paused"], f"{theme}: pause message lost"
    frozen = js("frameN")
    wait(300)
    assert js("frameN") == frozen, f"{theme}: renders while paused"
    root.setProperty("paused", False)
    wait(500)
    assert not metrics()["paused"]
    assert js("frameN") != frozen, f"{theme}: did not resume"
    assert view.grabWindow().save(str(args.output / f"{theme}.png"))
    root.setProperty("rectangles", [])
    wait(200)
    assert metrics()["count"] == 0, f"{theme}: stale icons"
    results.append({"theme": theme, "initial": initial, "moved": moved,
                    "animation": True, "pause_resume": True, "empty_layout": True})
print(json.dumps(results, indent=2))
view.close()
