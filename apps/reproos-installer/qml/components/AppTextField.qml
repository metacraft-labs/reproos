import QtQuick
import QtQuick.Controls

TextField {
    id: control
    property bool invalid: false
    property bool warning: false
    implicitHeight: 44
    leftPadding: 14
    rightPadding: 14
    color: Theme.text
    placeholderTextColor: Theme.subtle
    selectionColor: Theme.accent
    selectedTextColor: Theme.accentText
    font.family: Theme.fontBody
    font.pixelSize: 13

    background: Rectangle {
        radius: Theme.radiusInput
        color: Theme.input
        border.width: (control.activeFocus || control.invalid || control.warning) ? 2 : 1
        border.color: control.invalid
            ? Theme.danger
            : control.warning
                ? Theme.warning
                : (control.activeFocus ? Theme.accent : Theme.borderStrong)
    }
}
