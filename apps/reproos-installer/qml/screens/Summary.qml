import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("Final confirmation")
    title: qsTr("Review the installation")
    description: qsTr("Confirm the destination and account before entering the destructive install stage.")

    GridLayout {
        Layout.fillWidth: true
        columns: 3
        rowSpacing: 8
        columnSpacing: 10

        Repeater {
            model: [
                { label: qsTr("TARGET"), value: installerState.targetDevice.length > 0 ? installerState.targetDevice : qsTr("Not selected"), mono: true, warn: true },
                { label: qsTr("ACCOUNT"), value: installerState.username, mono: true, warn: false },
                { label: qsTr("DESKTOP"), value: "Sway", mono: false, warn: false },
                { label: qsTr("LOCALE"), value: installerState.locale, mono: true, warn: false },
                { label: qsTr("TIMEZONE"), value: installerState.timezone, mono: true, warn: false },
                { label: qsTr("KEYBOARD"), value: installerState.keymap.toUpperCase(), mono: true, warn: false }
            ]
            delegate: Rectangle {
                required property var modelData
                Layout.fillWidth: true
                Layout.preferredHeight: 54
                radius: 12
                color: Theme.surface
                border.width: 1
                border.color: modelData.warn ? Theme.warning : Theme.border
                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    anchors.topMargin: 8
                    anchors.bottomMargin: 8
                    spacing: 2
                    Label {
                        text: modelData.label
                        color: modelData.warn ? Theme.warning : Theme.subtle
                        font.family: Theme.fontMono
                        font.pixelSize: 10
                        font.letterSpacing: 0.9
                    }
                    Label {
                        Layout.fillWidth: true
                        text: modelData.value
                        color: Theme.text
                        font.family: modelData.mono ? Theme.fontMono : Theme.fontDisplay
                        font.pixelSize: modelData.mono ? 13 : 14
                        font.weight: Font.Normal
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 44
        color: Theme.warningSoft
        radius: 12
        border.width: 1
        border.color: Theme.warning

        Label {
            anchors.fill: parent
            anchors.leftMargin: 16
            anchors.rightMargin: 16
            text: qsTr("All partitions and data on %1 will be permanently erased.")
                .arg(installerState.targetDevice.length > 0
                    ? installerState.targetDevice : qsTr("the selected disk"))
            color: Theme.text
            font.family: Theme.fontBody
            font.pixelSize: 13
            font.weight: Font.Medium
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.WordWrap
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: 2
        Label {
            Layout.fillWidth: true
            text: qsTr("Generated system.nim")
            color: Theme.text
            font.family: Theme.fontDisplay
            font.pixelSize: 15
            font.weight: Font.Normal
        }
        Label {
            text: qsTr("EDITABLE AFTER INSTALLATION")
            color: Theme.accent
            font.family: Theme.fontMono
            font.pixelSize: 10
            font.letterSpacing: 0.9
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: 14
        color: Theme.input
        border.width: 1
        border.color: Theme.border

        ScrollView {
            id: previewScroll
            anchors.fill: parent
            anchors.margins: 12
            clip: true
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
                visible: size < 1.0
                width: 8
                contentItem: Rectangle {
                    implicitWidth: 6
                    radius: 3
                    color: parent.pressed || parent.hovered ? Theme.accent : Theme.borderStrong
                    opacity: parent.size < 1.0 ? 0.85 : 0.0
                }
                background: Rectangle {
                    implicitWidth: 6
                    radius: 3
                    color: Theme.surface
                    opacity: parent.size < 1.0 ? 0.55 : 0.0
                }
            }
            TextArea {
                id: previewArea
                readOnly: true
                selectByMouse: true
                rightPadding: 14
                color: Theme.textSoft
                font.family: Theme.fontMono
                font.pixelSize: 11
                background: null
                text: installerState.renderSystemNim()

                Connections {
                    target: installerState
                    function refresh() { previewArea.text = installerState.renderSystemNim(); }
                    function onHostnameChanged() { refresh(); }
                    function onLocaleChanged() { refresh(); }
                    function onTimezoneChanged() { refresh(); }
                    function onKeymapChanged() { refresh(); }
                    function onUsernameChanged() { refresh(); }
                    function onFullNameChanged() { refresh(); }
                    function onIsAdminChanged() { refresh(); }
                    function onDesktopKindChanged() { refresh(); }
                    function onActiveActivitiesChanged() { refresh(); }
                }
            }
        }
    }
}
