import QtQuick
import QtQuick.Controls

Button {
    id: control
    property bool primary: false
    property bool danger: false

    implicitHeight: 42
    implicitWidth: Math.max(104, contentItem.implicitWidth + 32)
    leftPadding: 16
    rightPadding: 16

    contentItem: Label {
        text: control.text
        color: !control.enabled ? Theme.subtle
            : control.primary ? Theme.accentText
            : control.danger ? Theme.dangerText : Theme.text
        font.pixelSize: 13
        font.weight: (control.primary || control.danger) ? Font.DemiBold : Font.Medium
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }

    background: Rectangle {
        radius: 6
        color: !control.enabled ? Theme.surface
            : control.primary
                ? (control.hovered ? Theme.accentHover : Theme.accent)
                : control.danger
                    ? (control.hovered ? Theme.dangerHover : Theme.dangerFill)
                    : control.hovered ? Theme.surfaceRaised : Theme.surface
        border.width: (!control.enabled || (!control.primary && !control.danger)) ? 1 : 0
        border.color: !control.enabled ? Theme.border : Theme.borderStrong
    }
}
