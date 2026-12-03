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
            spacing: 3
            Label {
                objectName: "installStatusLabel"
                text: installerState.installStatus
                color: installerState.installProgress >= 1.0 ? Theme.accent : Theme.text
                font.pixelSize: 14
                font.weight: Font.DemiBold
            }
            Label {
                text: qsTr("Target: %1").arg(installerState.targetDevice)
                color: Theme.muted
                font.pixelSize: 11
            }
        }

        Item { Layout.fillWidth: true }

        Label {
            objectName: "installPercentLabel"
            visible: installerState.installProgress > 0
                || installerState.installRunning
            text: Math.round(installerState.installProgress * 100) + "%"
            color: installerState.installProgress >= 1.0 ? Theme.accent : Theme.text
            font.pixelSize: 13
            font.weight: Font.DemiBold
            Layout.alignment: Qt.AlignBottom
        }
    }

    Rectangle {
        visible: installerState.installProgress <= 0
            && !installerState.installRunning
        Layout.fillWidth: true
        Layout.preferredHeight: 58
        color: Theme.dangerSoft
        radius: 6
        border.width: 1
        border.color: Theme.danger

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 14
            anchors.rightMargin: 10
            spacing: 14
            Label {
                Layout.fillWidth: true
                text: qsTr("This is the final confirmation. Existing data cannot be recovered.")
                color: Theme.text
                font.pixelSize: 12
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
            color: Theme.surfaceRaised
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
                color: Theme.accent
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
            font.pixelSize: 12
            font.weight: Font.DemiBold
        }
        Label {
            text: installerState.installProgress >= 1.0
                ? qsTr("Install log") : qsTr("Live log")
            color: Theme.muted
            font.pixelSize: 10
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.fillHeight: true
        radius: 6
        color: Theme.input
        border.width: 1
        border.color: Theme.border

        ScrollView {
            anchors.fill: parent
            anchors.margins: 10
            clip: true
            TextArea {
                id: logArea
                readOnly: true
                selectByMouse: true
                color: Theme.accent
                font.family: "monospace"
                font.pixelSize: 11
                background: null
                text: installerState.installLog.length > 0
                    ? installerState.installLog
                    : qsTr("Install output will appear here after confirmation.")
                wrapMode: TextEdit.Wrap
            }
        }
    }
}
