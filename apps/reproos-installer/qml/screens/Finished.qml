import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ReproOS 1.0

import "../components"

InstallerPage {
    eyebrow: ""
    title: ""
    description: ""

    // Hero completion lockup card with official ReproOS wordmark
    Rectangle {
        id: finishedHeroCard
        Layout.fillWidth: true
        implicitHeight: finishedHeroCol.implicitHeight + 44
        radius: Theme.radiusHeroCard
        border.width: 1
        border.color: Theme.border
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Theme.surface }
            GradientStop { position: 0.72; color: "#2F2C27" }
            GradientStop { position: 1.0; color: Theme.surfaceRaised }
        }

        // Subtle geometric blueprint registration marks
        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.leftMargin: 12
            anchors.topMargin: 12
            width: 14
            height: 1
            color: Theme.accent
            opacity: 0.35
        }
        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.leftMargin: 12
            anchors.topMargin: 12
            width: 1
            height: 14
            color: Theme.accent
            opacity: 0.35
        }
        Rectangle {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: 12
            anchors.bottomMargin: 12
            width: 14
            height: 1
            color: Theme.accent
            opacity: 0.35
        }
        Rectangle {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: 12
            anchors.bottomMargin: 12
            width: 1
            height: 14
            color: Theme.accent
            opacity: 0.35
        }

        ColumnLayout {
            id: finishedHeroCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: 26
            anchors.rightMargin: 26
            anchors.topMargin: 22
            spacing: 12

            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                Rectangle {
                    implicitWidth: completePillRow.implicitWidth + 20
                    implicitHeight: 26
                    radius: 13
                    color: Theme.canvas
                    border.width: 1
                    border.color: Theme.border

                    RowLayout {
                        id: completePillRow
                        anchors.centerIn: parent
                        spacing: 7

                        Rectangle {
                            Layout.preferredWidth: 7
                            Layout.preferredHeight: 7
                            radius: 4
                            color: Theme.accent
                        }

                        Label {
                            text: qsTr("INSTALLATION COMPLETE")
                            color: Theme.textSoft
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.letterSpacing: 0.9
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                Label {
                    text: qsTr("BY METACRAFT LABS")
                    color: Theme.accent
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 1.1
                }
            }

            ReproOsWordmark {
                id: finishedHeroLogo
                objectName: "finishedHeroLogo"
                source: ":/assets/brand/REPRO-OS.svg"
                color: Theme.text
                Layout.topMargin: 2
                Layout.preferredHeight: finishedHeroCard.width < 680 ? 24 : 30
                Layout.preferredWidth: Math.round(Layout.preferredHeight * aspectRatio)
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 5

                Label {
                    text: qsTr("ReproOS is ready")
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 22
                    font.weight: Font.Normal
                    font.letterSpacing: -0.3
                }

                Label {
                    Layout.fillWidth: true
                    Layout.maximumWidth: 680
                    text: qsTr("Remove the installation medium, then reboot into the source-built Sway desktop on the target disk.")
                    color: Theme.muted
                    font.family: Theme.fontBody
                    font.pixelSize: 13
                    lineHeight: 1.35
                    wrapMode: Text.WordWrap
                }
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 60
        radius: 14
        color: Theme.accentSoft
        border.width: 1
        border.color: Theme.accent

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 18
            anchors.rightMargin: 18
            spacing: 12

            Rectangle {
                Layout.preferredWidth: 22
                Layout.preferredHeight: 22
                radius: 11
                color: Theme.accent

                Label {
                    anchors.centerIn: parent
                    text: "\u2713"
                    color: Theme.accentText
                    font.pixelSize: 12
                    font.weight: Font.Bold
                }
            }

            Label {
                text: qsTr("HEALTH CHECK")
                color: Theme.accent
                font.family: Theme.fontMono
                font.pixelSize: 11
                font.letterSpacing: 0.9
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("Configuration written and target unmounted cleanly")
                color: Theme.text
                font.family: Theme.fontDisplay
                font.pixelSize: 14
                font.weight: Font.Normal
                elide: Text.ElideRight
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: durableCol.implicitHeight + 36
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        ColumnLayout {
            id: durableCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 18
            spacing: 12

            RowLayout {
                Layout.fillWidth: true
                Label {
                    Layout.fillWidth: true
                    text: qsTr("Durable configuration")
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 15
                    font.weight: Font.Normal
                }
                Label {
                    text: qsTr("ON TARGET DISK")
                    color: Theme.subtle
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 0.9
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: 2
                rowSpacing: 8
                columnSpacing: 24

                Label { text: "/etc/repro/system.nim"; color: Theme.text; font.family: Theme.fontMono; font.pixelSize: 12 }
                Label { text: qsTr("System choices and profile imports"); color: Theme.muted; font.family: Theme.fontBody; font.pixelSize: 13 }
                Label { text: "/etc/repro/hardware.nim"; color: Theme.text; font.family: Theme.fontMono; font.pixelSize: 12 }
                Label { text: qsTr("Disk and detected hardware"); color: Theme.muted; font.family: Theme.fontBody; font.pixelSize: 13 }
                Label { text: "/etc/repro/auto-config.toml"; color: Theme.text; font.family: Theme.fontMono; font.pixelSize: 12 }
                Label { text: qsTr("Replayable unattended-install input"); color: Theme.muted; font.family: Theme.fontBody; font.pixelSize: 13 }
            }
        }
    }

    Label {
        Layout.fillWidth: true
        textFormat: Text.RichText
        text: qsTr("After reboot, edit the configuration and run <span style='font-family:\"%1\", monospace; color:%2;'>repro infra apply</span> to create the next system generation.")
            .arg(Theme.fontMono)
            .arg(Theme.accent)
        color: Theme.muted
        font.family: Theme.fontBody
        font.pixelSize: 13
        wrapMode: Text.WordWrap
    }

    Item { Layout.fillHeight: true }
}
