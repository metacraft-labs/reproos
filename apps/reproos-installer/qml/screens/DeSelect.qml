import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("Graphical session")
    title: qsTr("Desktop profile")
    description: qsTr("This image includes one desktop whose complete runtime closure is built from source and validated in the boot test.")

    IncludedSummary {
        Layout.fillWidth: true
        title: "Sway"
        description: qsTr("A focused Wayland desktop with keyboard-driven tiling, predictable resource use, and an i3-compatible configuration.")

        Rectangle {
            implicitWidth: waylandChip.implicitWidth + 16
            implicitHeight: 24
            radius: 12
            color: Theme.canvas
            border.width: 1
            border.color: Theme.border
            Label {
                id: waylandChip
                anchors.centerIn: parent
                text: qsTr("Wayland native")
                color: Theme.textSoft
                font.family: Theme.fontMono
                font.pixelSize: 11
            }
        }

        Rectangle {
            implicitWidth: wlrootsChip.implicitWidth + 16
            implicitHeight: 24
            radius: 12
            color: Theme.canvas
            border.width: 1
            border.color: Theme.border
            Label {
                id: wlrootsChip
                anchors.centerIn: parent
                text: qsTr("Source-built wlroots")
                color: Theme.textSoft
                font.family: Theme.fontMono
                font.pixelSize: 11
            }
        }

        Rectangle {
            implicitWidth: sddmChip.implicitWidth + 16
            implicitHeight: 24
            radius: 12
            color: Theme.canvas
            border.width: 1
            border.color: Theme.border
            Label {
                id: sddmChip
                anchors.centerIn: parent
                text: qsTr("SDDM login")
                color: Theme.textSoft
                font.family: Theme.fontMono
                font.pixelSize: 11
            }
        }
    }

    Label {
        Layout.fillWidth: true
        Layout.topMargin: 4
        text: qsTr("Additional desktops stay hidden until their source package closure and installed-session health checks are complete.")
        color: Theme.muted
        font.family: Theme.fontBody
        font.pixelSize: 13
        lineHeight: 1.35
        wrapMode: Text.WordWrap
    }

    Item { Layout.fillHeight: true }

    Component.onCompleted: installerState.desktopKind = "sway"
}
