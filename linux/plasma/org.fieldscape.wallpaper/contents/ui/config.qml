// SPDX-License-Identifier: GPL-3.0-only
import QtQuick
import QtQuick.Controls
import org.kde.kirigami as Kirigami

Kirigami.FormLayout {
    id: form
    property string cfg_Theme: "beach"
    property alias cfg_Paused: pause.checked
    property alias cfg_AutoPause: autoPause.checked
    property alias cfg_Seed: seed.value
    property alias formLayout: form
    ComboBox {
        Kirigami.FormData.label: "Theme:"
        model: ["Beach", "Meadow"]
        currentIndex: form.cfg_Theme === "meadow" ? 1 : 0
        onActivated: form.cfg_Theme = currentIndex === 1 ? "meadow" : "beach"
    }
    CheckBox { id: pause; text: "Pause animation" }
    CheckBox { id: autoPause; text: "Pause behind maximized or full-screen windows" }
    SpinBox { id: seed; Kirigami.FormData.label: "Landscape seed:"; from: 1; to: 999999 }
    Label {
        text: "Fieldscape is an independent Linux port of Deskland Preview.\nBeach and Meadow are included under GPLv3."
        wrapMode: Text.WordWrap
    }
}
