import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    eyebrow: qsTr("Primary account")
    title: qsTr("Create your user")
    description: qsTr("Create the local account used to sign in and administer this ReproOS system.")

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: usersForm.implicitHeight + 40
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        GridLayout {
            id: usersForm
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 20
            columns: 2
            rowSpacing: 13
            columnSpacing: 24

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Full name")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppTextField {
                Layout.fillWidth: true
                text: installerState.fullName
                placeholderText: qsTr("Repro User")
                onTextChanged: installerState.fullName = text
            }

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Username")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppTextField {
                Layout.fillWidth: true
                text: installerState.username
                placeholderText: "repro"
                font.family: Theme.fontMono
                validator: RegularExpressionValidator { regularExpression: /^[a-z][a-z0-9_-]*$/ }
                onTextChanged: installerState.username = text
            }

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Password")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppTextField {
                id: passwordField
                objectName: "passwordField"
                Layout.fillWidth: true
                echoMode: TextInput.Password
                text: installerState.password
                placeholderText: qsTr("Choose a password")
                onTextChanged: installerState.password = text
            }

            Label {
                Layout.preferredWidth: 132
                text: qsTr("Confirm password")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }
            AppTextField {
                id: confirmField
                objectName: "confirmPasswordField"
                Layout.fillWidth: true
                echoMode: TextInput.Password
                text: installerState.passwordConfirmation
                placeholderText: qsTr("Type the password again")
                invalid: installerState.passwordMismatch
                warning: !installerState.passwordsMatch
                    && installerState.passwordConfirmation.length === 0
                onTextChanged: installerState.passwordConfirmation = text
            }

            Item { Layout.preferredWidth: 1; Layout.preferredHeight: 1 }
            Label {
                objectName: "passwordValidationLabel"
                Layout.fillWidth: true
                Layout.preferredHeight: 18
                opacity: !installerState.passwordsMatch ? 1 : 0
                text: installerState.passwordConfirmation.length === 0
                    ? qsTr("Confirm your password")
                    : qsTr("Passwords do not match")
                color: installerState.passwordConfirmation.length === 0
                    ? Theme.warning : Theme.danger
                font.family: Theme.fontBody
                font.pixelSize: 12
            }

            Item { Layout.preferredWidth: 1; Layout.preferredHeight: 1 }
            AppCheckBox {
                objectName: "adminCheckBox"
                checked: installerState.isAdmin
                text: qsTr("Allow this user to administer the system")
                onToggled: installerState.isAdmin = checked
            }
        }
    }

    Item { Layout.fillHeight: true }
}
