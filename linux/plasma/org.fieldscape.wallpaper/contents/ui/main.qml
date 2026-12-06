// SPDX-License-Identifier: GPL-3.0-only
import QtQuick
import QtQuick.Window
import org.kde.plasma.plasmoid
import org.kde.taskmanager as TaskManager
import org.kde.kwindowsystem

WallpaperItem {
    id: root
    property bool covered: false
    function updateCoverage() {
        let cover = false
        for (let i = 0; i < windows.count; ++i) {
            const task = windows.objectAt(i)
            if (task && task.covering) { cover = true; break }
        }
        covered = cover
    }
    TaskManager.VirtualDesktopInfo { id: desktops }
    TaskManager.ActivityInfo { id: activities }
    TaskManager.TasksModel {
        id: tasks
        groupMode: TaskManager.TasksModel.GroupDisabled
        filterByVirtualDesktop: true
        virtualDesktop: desktops.currentDesktop
        filterByActivity: true
        activity: activities.currentActivity
        filterByScreen: true
        screenGeometry: Qt.rect(root.Screen.virtualX, root.Screen.virtualY,
            root.Screen.width, root.Screen.height)
    }
    Instantiator {
        id: windows
        model: tasks
        delegate: QtObject {
            required property var model
            readonly property bool covering: model.IsWindow && !model.IsMinimized
                && !model.IsHidden && (model.IsMaximized || model.IsFullScreen)
            onCoveringChanged: Qt.callLater(root.updateCoverage)
        }
        onObjectAdded: Qt.callLater(root.updateCoverage)
        onObjectRemoved: Qt.callLater(root.updateCoverage)
    }
    // Folder View is a sibling of the wallpaper in Plasma's desktop scene.
    // Only geometry is read. No names, URLs, model data or file contents.
    function findGrid(item, depth) {
        if (!item || depth > 20 || item === scene) return null
        if (item.isRootView === true && typeof item.itemAtIndex === "function"
                && item.cellWidth !== undefined) return item
        const children = item.children || []
        for (let i = 0; i < children.length; ++i) {
            const found = findGrid(children[i], depth + 1)
            if (found) return found
        }
        return null
    }
    function collect() {
        let top = root
        while (top.parent) top = top.parent
        const grid = findGrid(top, 0)
        const rects = []
        if (grid && grid.visible) {
            for (let i = 0; i < Math.min(grid.count, 4096); ++i) {
                const item = grid.itemAtIndex(i)
                if (!item || item.blank || !item.visible || !item.iconArea) continue
                const icon = item.iconArea
                const p = icon.mapToItem(root, 0, 0)
                const label = item.labelArea
                const bottom = label ? label.mapToItem(root, 0, label.height).y : p.y + icon.height
                if (p.x + icon.width < 0 || p.y > root.height || p.x > root.width || bottom < 0) continue
                rects.push([p.x, p.y, p.x + icon.width, Math.max(bottom, p.y + icon.height)])
            }
        }
        const next = JSON.stringify(rects)
        if (next !== JSON.stringify(scene.rectangles)) scene.rectangles = rects
    }
    Scene {
        id: scene
        anchors.fill: parent
        theme: root.configuration.Theme
        localThemeUrl: root.configuration.LocalThemeUrl
        parameters: {
            try { return JSON.parse(root.configuration.LocalThemeSettings || "{}") }
            catch (e) { return {} }
        }
        paused: root.configuration.Paused || (root.configuration.AutoPause && root.covered
            && !KWindowSystem.showingDesktop)
        seed: root.configuration.Seed
        onReadyChanged: if (ready) console.info("Fieldscape: ready", theme, root.width, root.height)
        onRectanglesChanged: console.info("Fieldscape: icon count", rectangles.length)
        onPausedChanged: console.info("Fieldscape: paused", paused)
    }
    Timer {
        interval: 500
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.collect()
    }
}
