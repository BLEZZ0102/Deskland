// SPDX-License-Identifier: GPL-3.0-only
import QtQuick
import QtWebEngine

Item {
    id: scene
    property string theme: "beach"
    property url localThemeUrl: ""
    property var parameters: ({})
    property bool paused: false
    property var rectangles: [] // Logical coordinates relative to this wallpaper.
    property int seed: 42
    property bool ready: false
    property int scriptErrors: 0
    property string lastIcons: ""
    property string lastState: ""
    readonly property alias webView: web

    function deliver(message) {
        web.runJavaScript("window.fieldscapeDeliver && window.fieldscapeDeliver("
                          + JSON.stringify(message) + ")")
    }
    function sync() {
        if (!ready) return
        const icons = JSON.stringify(rectangles)
        if (icons !== lastIcons) {
            // The upstream pages consume physical pixels; use their own DPR,
            // which also covers fractional scaling and moving between outputs.
            web.runJavaScript("window.fieldscapeIcons(" + icons + ")")
            lastIcons = icons
        }
        const state = JSON.stringify({seed: seed, paused: paused, parameters: parameters})
        if (state !== lastState) {
            deliver({t: "settings", v: Object.assign({}, parameters, {seed: seed})})
            deliver({t: "pause", v: paused})
            lastState = state
        }
    }
    onRectanglesChanged: sync()
    onPausedChanged: sync()
    onSeedChanged: sync()
    onParametersChanged: sync()

    WebEngineView {
        id: web
        anchors.fill: parent
        enabled: false // Preserve Plasma's icon dragging and desktop context menu.
        backgroundColor: scene.theme === "meadow" ? "#77ad55" : "#35b4c0"
        url: scene.localThemeUrl.toString() ? scene.localThemeUrl.toString() + "?wallpaper=1"
             : Qt.resolvedUrl("../scene/" + (scene.theme === "meadow" ? "meadow.html" : "flat.html") + "?wallpaper=1")
        settings.localContentCanAccessRemoteUrls: false
        settings.localContentCanAccessFileUrls: true
        settings.localStorageEnabled: false
        settings.javascriptCanOpenWindows: false
        settings.fullScreenSupportEnabled: false
        userScripts.collection: [{
            name: "fieldscape-host",
            injectionPoint: WebEngineScript.DocumentCreation,
            worldId: WebEngineScript.MainWorld,
            runsOnSubFrames: false,
            sourceCode: `
                (() => {
                    const listeners = [];
                    window.chrome = window.chrome || {};
                    window.chrome.webview = {
                        addEventListener(type, fn) { if (type === 'message') listeners.push(fn); },
                        postMessage(message) { if (message === 'ready') console.info('fieldscape:ready'); }
                    };
                    window.fieldscapeDeliver = message => {
                        for (const fn of listeners) fn({data: JSON.stringify(message)});
                    };
                    window.fieldscapeIcons = rectangles => {
                        const k = devicePixelRatio || 1;
                        window.fieldscapeDeliver({t:'icons', vis:true,
                            r:rectangles.map(r => r.map(v => v * k))});
                    };
                })();`
        }]
        onJavaScriptConsoleMessage: function(level, message, line, source) {
            if (message === "fieldscape:ready") {
                scene.ready = true
                scene.lastIcons = ""
                scene.lastState = ""
                scene.sync()
            } else {
                if (level === WebEngineView.ErrorMessageLevel) scene.scriptErrors++
                console.log("Fieldscape page:", message, source, line)
            }
        }
        onLoadingChanged: function(info) {
            if (info.status === WebEngineView.LoadStartedStatus) {
                scene.ready = false
                scene.scriptErrors = 0
            }
            if (info.status === WebEngineView.LoadFailedStatus)
                console.warn("Fieldscape load failed:", info.errorString)
        }
    }
}
