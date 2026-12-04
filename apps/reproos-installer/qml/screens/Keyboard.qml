import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("Input")
    title: qsTr("Keyboard layout")
    description: qsTr("Select the layout used by the live session, the login screen, and the installed desktop.")

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: keyboardCardCol.implicitHeight + 40
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        ColumnLayout {
            id: keyboardCardCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 20
            spacing: 18

            RowLayout {
                Layout.fillWidth: true
                spacing: 24
                Label {
                    Layout.preferredWidth: 132
                    text: qsTr("Layout")
                    color: Theme.muted
                    font.family: Theme.fontBody
                    font.pixelSize: 13
                }
                AppComboBox {
                    id: layoutCombo
                    Layout.fillWidth: true
                    model: [
                        { display: qsTr("English (US)"), code: "us" },
                        { display: qsTr("English (US, international)"), code: "us-intl" },
                        { display: qsTr("English (UK)"), code: "gb" },
                        { display: qsTr("German"), code: "de" },
                        { display: qsTr("French"), code: "fr" },
                        { display: qsTr("Spanish"), code: "es" },
                        { display: qsTr("Italian"), code: "it" },
                        { display: qsTr("Bulgarian (BDS)"), code: "bg" },
                        { display: qsTr("Russian"), code: "ru" },
                        { display: qsTr("Japanese"), code: "jp" },
                        { display: qsTr("Dvorak"), code: "us-dvorak" },
                        { display: qsTr("Colemak"), code: "us-colemak" }
                    ]
                    textRole: "display"
                    Component.onCompleted: {
                        for (var i = 0; i < model.length; ++i) {
                            if (model[i].code === installerState.keymap) {
                                currentIndex = i;
                                return;
                            }
                        }
                    }
                    onCurrentIndexChanged: {
                        if (currentIndex >= 0)
                            installerState.keymap = model[currentIndex].code;
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Theme.border
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 8
                Label {
                    text: qsTr("Test the selected layout")
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 15
                    font.weight: Font.Normal
                }
                AppTextField {
                    Layout.fillWidth: true
                    placeholderText: qsTr("Type letters, numbers, and symbols here")
                }
                Label {
                    text: qsTr("Nothing typed here is saved.")
                    color: Theme.muted
                    font.family: Theme.fontBody
                    font.pixelSize: 12
                }
            }
        }
    }

    Item { Layout.fillHeight: true }
}
