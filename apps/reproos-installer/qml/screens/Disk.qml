import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import "../components"

InstallerPage {
    id: diskPage
    objectName: "diskPage"
    eyebrow: qsTr("Destructive operation")
    eyebrowColor: Theme.warning
    title: qsTr("Choose the installation disk")
    description: qsTr("The selected disk will be replaced by a source-built ReproOS system. Other disks are left untouched.")

    function pickDevicePath(entry) {
        var parts = entry.trim().split(/\s+/);
        return parts.length > 0 ? "/dev/" + parts[0] : "";
    }

    function formatEntry(entry) {
        var parts = entry.trim().split(/\s+/);
        if (parts.length < 2)
            return entry;
        var detail = parts.slice(2).join(" ").replace(/_/g, " ");
        return "/dev/" + parts[0] + " \u00B7 " + parts[1]
            + (detail.length > 0 ? " \u00B7 " + detail : "");
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: diskSelectRow.implicitHeight + 32
        radius: Theme.radiusCard
        color: Theme.surface
        border.width: 1
        border.color: Theme.border

        RowLayout {
            id: diskSelectRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: 18
            anchors.rightMargin: 18
            spacing: 12

            Label {
                Layout.preferredWidth: 100
                text: qsTr("Target disk")
                color: Theme.muted
                font.family: Theme.fontBody
                font.pixelSize: 13
            }

            AppComboBox {
                id: diskCombo
                Layout.fillWidth: true
                font.family: Theme.fontMono
                font.pixelSize: 13
                model: installerState.availableDisks
                displayText: currentText.length > 0
                    ? diskPage.formatEntry(currentText)
                    : qsTr("No disks detected")
                delegate: ItemDelegate {
                    width: diskCombo.width
                    text: diskPage.formatEntry(modelData)
                    contentItem: Label {
                        text: parent.text
                        color: parent.highlighted ? Theme.text : Theme.textSoft
                        font.family: Theme.fontMono
                        font.pixelSize: 12
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        color: parent.highlighted ? Theme.surfaceRaised : Theme.surface
                    }
                }
                onCurrentTextChanged: {
                    if (currentText.length > 0)
                        installerState.targetDevice = diskPage.pickDevicePath(currentText);
                }
                Component.onCompleted: {
                    for (var i = 0; i < model.length; ++i) {
                        if (diskPage.pickDevicePath(model[i]) === installerState.targetDevice) {
                            currentIndex = i;
                            break;
                        }
                    }
                }
            }

            AppButton {
                text: qsTr("Refresh")
                onClicked: {
                    installerState.refreshAvailableDisks();
                    diskCombo.currentIndex = 0;
                }
            }
        }
    }

    Label {
        text: qsTr("Disk layout")
        color: Theme.text
        font.family: Theme.fontDisplay
        font.pixelSize: 15
        font.weight: Font.Normal
        Layout.topMargin: 2
    }

    IncludedSummary {
        Layout.fillWidth: true
        title: qsTr("UEFI + ext4")
        description: qsTr("512 MiB EFI System Partition and one ext4 root filesystem. This is the currently validated unattended-install layout.")
        status: qsTr("VALIDATED")
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 80
        Layout.topMargin: 2
        radius: Theme.radiusCard
        color: Theme.warningSoft
        border.width: 1
        border.color: Theme.warning

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: installerState.wipeAcknowledged = !installerState.wipeAcknowledged
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 18
            anchors.rightMargin: 18
            spacing: 14
            AppCheckBox {
                objectName: "wipeAcknowledgeCheckBox"
                Layout.preferredWidth: 20
                Layout.preferredHeight: 20
                Layout.alignment: Qt.AlignVCenter
                accentColor: Theme.warning
                checkColor: Theme.primaryText
                checked: installerState.wipeAcknowledged
                onToggled: installerState.wipeAcknowledged = checked
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 3
                Label {
                    text: qsTr("Erase %1 and install ReproOS")
                        .arg(installerState.targetDevice.length > 0
                            ? installerState.targetDevice : qsTr("the selected disk"))
                    color: Theme.text
                    font.family: Theme.fontDisplay
                    font.pixelSize: 15
                    font.weight: Font.Normal
                }
                Label {
                    Layout.fillWidth: true
                    text: qsTr("I understand that all existing partitions and data on this disk will be destroyed.")
                    color: Theme.textSoft
                    font.family: Theme.fontBody
                    font.pixelSize: 12
                    wrapMode: Text.WordWrap
                }
            }
        }
    }

    Item { Layout.fillHeight: true }

    Component.onCompleted: {
        // The default layout comes from the registry, not from a
        // literal here: repro/disk_layouts.nim decides what ReproOS
        // installs by default, and the wizard follows it.
        if (installerState.diskLayoutRefusal(installerState.diskLayout).length > 0) {
            var installable = installerState.installableDiskLayouts();
            if (installable.length > 0)
                installerState.diskLayout = installable[0];
        }
        if (installerState.availableDisks.length === 0)
            installerState.refreshAvailableDisks();
    }
}
