import QtQuick
import QtQuick.Controls

CheckBox {
    id: control
    property color accentColor: Theme.accent
    property color checkColor: Theme.accentText

    spacing: 10
    font.pixelSize: 13
    padding: 0
    implicitWidth: control.text.length > 0
        ? Math.max(indicator.implicitWidth, contentItem.implicitWidth)
        : indicator.implicitWidth
    implicitHeight: Math.max(24, contentItem.implicitHeight)

    indicator: Rectangle {
        implicitWidth: 20
        implicitHeight: 20
        x: control.leftPadding
        y: (control.height - height) / 2
        radius: 4
        color: control.checked ? control.accentColor : Theme.input
        border.width: control.activeFocus ? 2 : 1
        border.color: control.checked
            ? control.accentColor
            : (control.activeFocus ? control.accentColor : Theme.borderStrong)

        Label {
            visible: control.checked
            anchors.centerIn: parent
            text: "\u2713"
            color: control.checkColor
            font.pixelSize: 13
            font.weight: Font.Bold
        }
    }

    contentItem: Label {
        text: control.text
        font: control.font
        color: control.enabled ? Theme.text : Theme.subtle
        verticalAlignment: Text.AlignVCenter
        leftPadding: control.text.length > 0
            ? control.indicator.width + control.spacing : 0
    }
}
