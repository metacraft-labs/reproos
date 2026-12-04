import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: card
    property string title
    property string description
    property string meta
    property bool selected: false
    signal chosen()

    implicitHeight: Math.max(96, contentRow.implicitHeight + 36)
    radius: Theme.radiusCard
    color: selected ? Theme.accentSoft : Theme.surface
    border.width: selected ? 2 : 1
    border.color: selected ? Theme.accent : Theme.border

    RowLayout {
        id: contentRow
        anchors.fill: parent
        anchors.margins: 18
        spacing: 14

        Rectangle {
            Layout.preferredWidth: 22
            Layout.preferredHeight: 22
            radius: 11
            color: card.selected ? Theme.primaryFill : "transparent"
            border.width: card.selected ? 0 : 1
            border.color: Theme.borderStrong

            Rectangle {
                visible: card.selected
                anchors.centerIn: parent
                width: 7
                height: 7
                radius: 4
                color: Theme.primaryText
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            RowLayout {
                Layout.fillWidth: true
                Label {
                    Layout.fillWidth: true
                    text: card.title
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 16
                    font.weight: Font.Normal
                    elide: Text.ElideRight
                }
                Label {
                    visible: card.meta.length > 0
                    text: card.meta
                    color: card.selected ? Theme.accent : Theme.muted
                    font.family: Theme.fontMono
                    font.pixelSize: 11
                }
            }
            Label {
                Layout.fillWidth: true
                text: card.description
                color: Theme.textSoft
                font.family: Theme.fontBody
                font.pixelSize: 13
                lineHeight: 1.3
                wrapMode: Text.WordWrap
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: card.chosen()
    }
}
