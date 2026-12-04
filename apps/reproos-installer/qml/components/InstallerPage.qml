import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: page
    property string eyebrow
    property color eyebrowColor: Theme.accent
    property string title
    property string description
    default property alias body: content.data
    readonly property int horizontalInset: width < 820 ? 28 : 40
    readonly property bool hasHeader: page.eyebrow.length > 0
        || page.title.length > 0
        || page.description.length > 0

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: page.horizontalInset
        anchors.rightMargin: page.horizontalInset
        anchors.topMargin: width < 820 ? 22 : 28
        anchors.bottomMargin: 20
        spacing: 0

        Label {
            visible: page.eyebrow.length > 0
            text: page.eyebrow.toUpperCase()
            color: page.eyebrowColor
            font.family: Theme.fontMono
            font.pixelSize: 11
            font.weight: Font.Normal
            font.letterSpacing: 1.1
        }

        Label {
            visible: page.title.length > 0
            Layout.topMargin: page.eyebrow.length > 0 ? 6 : 0
            text: page.title
            color: Theme.text
            font.family: Theme.fontDisplay
            font.pixelSize: 28
            font.weight: Font.Normal
            font.letterSpacing: -0.4
        }

        Label {
            visible: page.description.length > 0
            Layout.topMargin: 7
            Layout.fillWidth: true
            Layout.maximumWidth: 960
            text: page.description
            color: Theme.muted
            font.family: Theme.fontBody
            font.pixelSize: 14
            font.letterSpacing: 0.15
            lineHeight: 1.35
            wrapMode: Text.WordWrap
        }

        ColumnLayout {
            id: content
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.maximumWidth: 960
            Layout.topMargin: page.hasHeader ? (width < 820 ? 18 : 22) : 0
            spacing: 14
        }
    }
}
