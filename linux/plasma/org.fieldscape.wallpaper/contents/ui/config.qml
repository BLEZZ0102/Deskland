// SPDX-License-Identifier: GPL-3.0-only
import QtQuick
import QtQuick.Controls
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    id: form
    property string cfg_Theme: "beach"
    property string cfg_LocalThemeUrl: ""
    property string cfg_LocalThemeSettings: "{}"
    property string cfg_LocalThemes: "[]"
    readonly property var availableThemes: {
        const base = [{id: "beach", name: "Beach", url: "", params: {}},
                      {id: "meadow", name: "Meadow", url: "", params: {}}]
        try { return base.concat(JSON.parse(cfg_LocalThemes)) }
        catch (e) { return base }
    }
    property alias cfg_Paused: pause.checked
    property alias cfg_AutoPause: autoPause.checked
    property alias cfg_Seed: seed.value
    property alias formLayout: form
    ComboBox {
        Kirigami.FormData.label: "Theme:"
        model: form.availableThemes
        textRole: "name"
        currentIndex: Math.max(0, form.availableThemes.findIndex(t => t.id === form.cfg_Theme))
        onActivated: {
            const selected = form.availableThemes[currentIndex]
            form.cfg_Theme = selected.id
            form.cfg_LocalThemeUrl = selected.url
            form.cfg_LocalThemeSettings = JSON.stringify(selected.params)
        }
    }
    CheckBox { id: pause; text: "Pause animation" }
    CheckBox { id: autoPause; text: "Pause behind maximized or full-screen windows" }
    SpinBox { id: seed; Kirigami.FormData.label: "Landscape seed:"; from: 1; to: 999999 }
    Label {
        text: "Fieldscape is an independent Linux port of Deskland Preview.\nBeach and Meadow are included under GPLv3."
        wrapMode: Text.WordWrap
    }
}
