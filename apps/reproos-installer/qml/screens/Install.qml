import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    id: installPage
    objectName: "installPage"
    eyebrow: qsTr("Installation")
    title: installerState.installProgress >= 1.0
        ? qsTr("ReproOS is installed")
        : installerState.installRunning
            ? qsTr("Installing ReproOS")
            : qsTr("Ready to write the system")
    description: installerState.installProgress >= 1.0
        ? qsTr("Installation completed and the target disk was unmounted cleanly. Review the log below or continue to finish.")
        : installerState.installRunning
            ? qsTr("Keep the machine powered on while ReproOS writes and verifies the target disk.")
            : qsTr("Starting installation erases the selected disk. Progress and command output remain visible throughout the operation.")

    Connections {
        target: installerState
        function onInstallLogChanged() {
            logArea.text = installerState.installLog;
            logArea.cursorPosition = logArea.length;
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 12

        ColumnLayout {
            spacing: 4
            Label {
                objectName: "installStatusLabel"
                text: installerState.installStatus
                color: installerState.installProgress >= 1.0 ? Theme.accent : Theme.text
                font.family: Theme.fontDisplay
                font.pixelSize: 16
                font.weight: Font.Normal
            }
            Label {
                text: qsTr("Target: %1").arg(installerState.targetDevice)
                color: Theme.muted
                font.family: Theme.fontMono
                font.pixelSize: 12
            }
        }

        Item { Layout.fillWidth: true }

        Label {
            objectName: "installPercentLabel"
            visible: installerState.installProgress > 0
                || installerState.installRunning
            text: Math.round(installerState.installProgress * 100) + "%"
            color: installerState.installProgress >= 1.0 ? Theme.accent : Theme.text
            font.family: Theme.fontMono
            font.pixelSize: 14
            Layout.alignment: Qt.AlignBottom
        }
    }

    Rectangle {
        visible: installerState.installProgress <= 0
            && !installerState.installRunning
        Layout.fillWidth: true
        Layout.preferredHeight: 66
        color: Theme.dangerSoft
        radius: Theme.radiusCard
        border.width: 1
        border.color: Theme.danger

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 18
            anchors.rightMargin: 12
            spacing: 14
            Label {
                Layout.fillWidth: true
                text: qsTr("This is the final confirmation. Existing data cannot be recovered.")
                color: Theme.text
                font.family: Theme.fontBody
                font.pixelSize: 13
                wrapMode: Text.WordWrap
            }
            AppButton {
                objectName: "eraseAndInstallButton"
                danger: true
                text: qsTr("Erase disk and install")
                onClicked: installerState.install()
            }
        }
    }

    ProgressBar {
        id: installProgressBar
        objectName: "installProgressBar"
        visible: installerState.installProgress > 0
            || installerState.installRunning
        Layout.fillWidth: true
        implicitHeight: 10
        from: 0.0
        to: 1.0
        value: installerState.installProgress
        indeterminate: installerState.installRunning
            && installerState.installProgress < 0.05

        background: Rectangle {
            implicitHeight: 10
            radius: 5
            color: Theme.surface
            border.width: 1
            border.color: Theme.border
        }

        contentItem: Item {
            implicitHeight: 10
            clip: true

            Rectangle {
                id: progressFill
                objectName: "installProgressFill"
                height: parent.height
                radius: 5
                color: installerState.installProgress >= 1.0
                    ? Theme.accent : Theme.primaryFill
                width: installProgressBar.indeterminate
                    ? Math.max(48, parent.width * 0.28)
                    : Math.max(0, Math.min(1, installProgressBar.visualPosition)) * parent.width
                x: installProgressBar.indeterminate
                    ? indeterminateOffset * (parent.width - width)
                    : 0

                property real indeterminateOffset: 0
                SequentialAnimation on indeterminateOffset {
                    running: installProgressBar.visible && installProgressBar.indeterminate
                    loops: Animation.Infinite
                    NumberAnimation { from: 0; to: 1; duration: 900; easing.type: Easing.InOutQuad }
                    NumberAnimation { from: 1; to: 0; duration: 900; easing.type: Easing.InOutQuad }
                }
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        Label {
            Layout.fillWidth: true
            text: qsTr("Install output")
            color: Theme.text
            font.family: Theme.fontDisplay
            font.pixelSize: 14
            font.weight: Font.Normal
        }
        Label {
            text: installerState.installProgress >= 1.0
                ? qsTr("INSTALL LOG") : qsTr("LIVE LOG")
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
                id: logArea
                readOnly: true
                selectByMouse: true
                rightPadding: 14
                color: Theme.textSoft
                font.family: Theme.fontMono
                font.pixelSize: 12
                background: null
                text: installerState.installLog.length > 0
                    ? installerState.installLog
                    : qsTr("Install output will appear here after confirmation.")
                wrapMode: TextEdit.Wrap
            }
        }
    }
}
