import QtQuick
import QtQuick.Controls

Button {
    id: control
    property bool primary: false
    property bool danger: false

    implicitHeight: 44
    implicitWidth: Math.max(108, contentItem.implicitWidth + 36)
    leftPadding: 18
    rightPadding: 18

    scale: (control.enabled && control.down) ? 0.97 : 1.0
    Behavior on scale {
        NumberAnimation { duration: 100; easing.type: Easing.OutQuad }
    }

    contentItem: Label {
        text: control.text
        color: !control.enabled ? Theme.subtle
            : control.primary ? Theme.primaryText
            : control.danger ? Theme.dangerText
            : control.hovered ? Theme.accentText : Theme.text
        font.family: Theme.fontDisplay
        font.pixelSize: 14
        font.weight: (control.primary || control.danger) ? Font.Medium : Font.Normal
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }

    background: Rectangle {
        radius: Theme.radiusButton
        color: !control.enabled ? Theme.sidebar
            : control.primary
                ? (control.down ? Theme.primaryPress
                    : control.hovered ? Theme.primaryHover : Theme.primaryFill)
                : control.danger
                    ? (control.down ? Theme.dangerPress
                        : control.hovered ? Theme.dangerHover : Theme.dangerFill)
                    : (control.down ? Theme.accentPress
                        : control.hovered ? Theme.accent : Theme.secondaryFill)
        border.width: (!control.enabled || (!control.primary && !control.danger && !control.hovered)) ? 1 : 0
        border.color: !control.enabled ? Theme.border : Theme.border
    }
}
