import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("Installed package set")
    title: qsTr("System profile")
    description: qsTr("Profiles add coherent package and service modules. This source image validates the base desktop profile end to end.")

    IncludedSummary {
        Layout.fillWidth: true
        title: qsTr("Base desktop")
        description: qsTr("Sway, terminal utilities, networking foundations, system administration tools, and editable ReproOS configuration.")
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: moreProfilesCol.implicitHeight + 36
        radius: Theme.radiusCard
        color: Theme.sidebar
        border.width: 1
        border.color: Theme.border

        ColumnLayout {
            id: moreProfilesCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 18
            spacing: 6

            Label {
                text: qsTr("MORE PROFILES")
                color: Theme.accent
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.letterSpacing: 1.0
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("Development, creative, gaming, and office profiles stay hidden until they provision complete source-built package sets.")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
                lineHeight: 1.35
                wrapMode: Text.WordWrap
            }
        }
    }

    Item { Layout.fillHeight: true }

    Component.onCompleted: installerState.activeActivities = []
}
