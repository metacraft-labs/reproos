import QtQuick
import QtQuick.Controls

TextField {
    id: control
    property bool invalid: false
    property bool warning: false
    implicitHeight: 44
    leftPadding: 13
    rightPadding: 13
    color: Theme.text
    placeholderTextColor: Theme.subtle
    selectionColor: Theme.accent
    selectedTextColor: Theme.accentText
    font.pixelSize: 13

    background: Rectangle {
        radius: 5
        color: Theme.input
        border.width: (control.activeFocus || control.invalid || control.warning) ? 2 : 1
        border.color: control.invalid
            ? Theme.danger
            : control.warning
                ? Theme.warning
                : (control.activeFocus ? Theme.accent : Theme.borderStrong)
    }
}
