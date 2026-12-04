import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: summary
    property string title
    property string description
    property string status: qsTr("INCLUDED")
    default property alias details: detailRow.data

    implicitHeight: content.implicitHeight + 36
    radius: Theme.radiusCard
    color: Theme.surface
    border.width: 1
    border.color: Theme.border

    Rectangle {
        anchors.left: parent.left
        anchors.leftMargin: 18
        anchors.top: parent.top
        anchors.topMargin: 18
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 18
        width: 3
        radius: 2
        color: Theme.accent
    }

    ColumnLayout {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 34
        anchors.rightMargin: 20
        anchors.topMargin: 18
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 12

            Label {
                Layout.fillWidth: true
                text: summary.title
                color: Theme.text
                font.family: Theme.fontDisplay
                font.pixelSize: 17
                font.weight: Font.Normal
                elide: Text.ElideRight
            }

            Rectangle {
                implicitWidth: statusLabel.implicitWidth + 18
                implicitHeight: 24
                radius: 12
                color: Theme.surfaceRaised
                border.width: 1
                border.color: Theme.border

                Label {
                    id: statusLabel
                    anchors.centerIn: parent
                    text: summary.status
                    color: Theme.accent
                    font.family: Theme.fontMono
                    font.pixelSize: 10
                    font.letterSpacing: 0.8
                }
            }
        }

        Label {
            Layout.fillWidth: true
            text: summary.description
            color: Theme.textSoft
            font.family: Theme.fontBody
            font.pixelSize: 13
            lineHeight: 1.35
            wrapMode: Text.WordWrap
        }

        RowLayout {
            id: detailRow
            visible: detailRow.children.length > 0
            Layout.fillWidth: true
            Layout.topMargin: 4
            spacing: 10
        }
    }
}
