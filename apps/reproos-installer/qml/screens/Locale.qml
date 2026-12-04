import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("System identity")
    title: qsTr("Region and machine name")
    description: qsTr("These settings configure the live environment and installed system, and remain editable in system.nim.")

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: localeForm.implicitHeight + 40
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        GridLayout {
            id: localeForm
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 20
            columns: 2
            rowSpacing: 16
            columnSpacing: 24

            Label {
                Layout.preferredWidth: 132
                text: qsTr("System locale")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppComboBox {
                id: localeCombo
                Layout.fillWidth: true
                model: ["en_US.UTF-8", "en_GB.UTF-8", "de_DE.UTF-8", "fr_FR.UTF-8", "es_ES.UTF-8", "it_IT.UTF-8", "pt_BR.UTF-8", "ja_JP.UTF-8", "zh_CN.UTF-8", "bg_BG.UTF-8"]
                Component.onCompleted: {
                    var idx = model.indexOf(installerState.locale);
                    if (idx >= 0) currentIndex = idx;
                }
                onCurrentTextChanged: installerState.locale = currentText
            }

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Timezone")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppComboBox {
                id: timezoneCombo
                Layout.fillWidth: true
                model: ["Europe/Sofia", "Europe/Berlin", "Europe/London", "Europe/Paris", "Europe/Madrid", "America/New_York", "America/Los_Angeles", "America/Chicago", "Asia/Tokyo", "Asia/Shanghai", "Australia/Sydney", "UTC"]
                Component.onCompleted: {
                    var idx = model.indexOf(installerState.timezone);
                    if (idx >= 0) currentIndex = idx;
                }
                onCurrentTextChanged: installerState.timezone = currentText
            }

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Machine name")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppTextField {
                Layout.fillWidth: true
                text: installerState.hostname
                placeholderText: "reproos"
                font.family: Theme.fontMono
                onTextChanged: installerState.hostname = text
            }
        }
    }

    Label {
        Layout.fillWidth: true
        text: qsTr("The machine name identifies this installation in logs, shells, and local networking. Use lowercase letters, numbers, and hyphens.")
        color: Theme.muted
        font.family: Theme.fontBody
        font.pixelSize: 13
        lineHeight: 1.35
        wrapMode: Text.WordWrap
    }

    Item { Layout.fillHeight: true }
}
