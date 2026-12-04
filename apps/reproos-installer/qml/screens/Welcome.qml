import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import ReproOS 1.0

import "../components"

InstallerPage {
    eyebrow: ""
    title: ""
    description: ""

    // Hero brand lockup card aligned with reproos-web-site dark statement bands
    Rectangle {
        id: welcomeHeroCard
        Layout.fillWidth: true
        implicitHeight: heroColumn.implicitHeight + 48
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
            id: heroColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: 28
            anchors.rightMargin: 28
            anchors.topMargin: 24
            spacing: 16

            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                Rectangle {
                    implicitWidth: eyebrowPillRow.implicitWidth + 20
                    implicitHeight: 26
                    radius: 13
                    color: Theme.canvas
                    border.width: 1
                    border.color: Theme.border

                    RowLayout {
                        id: eyebrowPillRow
                        anchors.centerIn: parent
                        spacing: 7

                        Rectangle {
                            Layout.preferredWidth: 7
                            Layout.preferredHeight: 7
                            radius: 4
                            color: Theme.accent
                        }

                        Label {
                            text: qsTr("OPEN-SOURCE DESKTOP OPERATING SYSTEM")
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
                id: welcomeHeroLogo
                objectName: "welcomeHeroLogo"
                source: ":/assets/brand/REPRO-OS.svg"
                color: Theme.text
                Layout.topMargin: 2
                Layout.preferredHeight: welcomeHeroCard.width < 680 ? 30 : 38
                Layout.preferredWidth: Math.round(Layout.preferredHeight * aspectRatio)
            }

            Label {
                id: welcomeHeroTagline
                objectName: "welcomeHeroTagline"
                Layout.fillWidth: true
                Layout.topMargin: -4
                text: qsTr("All the apps. Yours to shape.")
                color: Theme.text
                font.family: Theme.fontDisplay
                font.pixelSize: welcomeHeroCard.width < 680 ? 18 : 20
                font.weight: Font.Normal
                lineHeight: 1.25
                wrapMode: Text.WordWrap
            }

            Label {
                Layout.fillWidth: true
                Layout.maximumWidth: 680
                Layout.topMargin: -8
                text: qsTr("Configure your system once, inspect every file, and keep every choice editable after first boot.")
                color: Theme.textSoft
                font.family: Theme.fontBody
                font.pixelSize: 13
                font.letterSpacing: 0.15
                lineHeight: 1.4
                wrapMode: Text.WordWrap
            }
        }
    }

    RowLayout {
        id: welcomeCardsRow
        readonly property int cardHeight: Math.max(
            standardCol.implicitHeight, existingCol.implicitHeight) + 44
        Layout.fillWidth: true
        Layout.fillHeight: false
        Layout.preferredHeight: cardHeight
        spacing: 16

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: welcomeCardsRow.cardHeight
            radius: Theme.radiusCard
            color: Theme.surface
            border.width: 1
            border.color: Theme.border

            ColumnLayout {
                id: standardCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 22
                spacing: 10

                Label {
                    text: qsTr("RECOMMENDED PATH")
                    color: Theme.accent
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 1.1
                }

                Label {
                    text: qsTr("Standard configuration")
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 18
                    font.weight: Font.Normal
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Choose your region, account, target disk, and desktop profile. Before installation, ReproOS shows the exact declarative configuration it will write.")
                    color: Theme.muted
                    font.family: Theme.fontBody
                    font.pixelSize: 13
                    lineHeight: 1.35
                    wrapMode: Text.WordWrap
                }

                RowLayout {
                    Layout.topMargin: 6
                    spacing: 8

                    Rectangle {
                        implicitWidth: stepsChip.implicitWidth + 16
                        implicitHeight: 24
                        radius: 12
                        color: Theme.surfaceRaised
                        border.width: 1
                        border.color: Theme.border

                        Label {
                            id: stepsChip
                            anchors.centerIn: parent
                            text: qsTr("10 FOCUSED STEPS")
                            color: Theme.textSoft
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.letterSpacing: 0.5
                        }
                    }

                    Rectangle {
                        implicitWidth: backtrackChip.implicitWidth + 16
                        implicitHeight: 24
                        radius: 12
                        color: Theme.canvas
                        border.width: 1
                        border.color: Theme.border

                        Label {
                            id: backtrackChip
                            anchors.centerIn: parent
                            text: qsTr("BACKTRACK UNTIL INSTALL")
                            color: Theme.muted
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            font.letterSpacing: 0.5
                        }
                    }
                }
            }
        }

        Rectangle {
            Layout.preferredWidth: parent.width < 700 ? 250 : 300
            Layout.preferredHeight: welcomeCardsRow.cardHeight
            radius: Theme.radiusCard
            color: Theme.sidebar
            border.width: 1
            border.color: Theme.border

            ColumnLayout {
                id: existingCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 22
                spacing: 10

                Label {
                    text: qsTr("STATUS: PLANNED")
                    color: Theme.warning
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 1.1
                }

                Label {
                    text: qsTr("Existing configuration")
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 16
                    font.weight: Font.Normal
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Restore from USB and Git are not available in this source build yet. No disabled action is required to continue.")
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
        implicitHeight: Math.max(60, configStripRow.implicitHeight + 28)
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        RowLayout {
            id: configStripRow
            anchors.fill: parent
            anchors.leftMargin: 18
            anchors.rightMargin: 18
            anchors.topMargin: 14
            anchors.bottomMargin: 14
            spacing: 14

            Rectangle {
                implicitWidth: cfgFirstBadge.implicitWidth + 16
                implicitHeight: 24
                radius: 12
                color: Theme.surfaceRaised
                border.width: 1
                border.color: Theme.border

                Label {
                    id: cfgFirstBadge
                    anchors.centerIn: parent
                    text: qsTr("CONFIGURATION FIRST")
                    color: Theme.accent
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 0.8
                }
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("The installer produces system.nim, hardware.nim, and an unattended install configuration.")
                color: Theme.textSoft
                font.family: Theme.fontBody
                font.pixelSize: 13
                lineHeight: 1.3
                wrapMode: Text.WordWrap
            }
        }
    }

    Item { Layout.fillHeight: true }
}
