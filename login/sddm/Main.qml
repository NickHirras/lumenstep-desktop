// SPDX-License-Identifier: GPL-2.0-or-later
import QtQuick
import QtQuick.Controls.Basic

Rectangle {
    id: root
    color: "#122768"
    readonly property string uiFamily: "Google Sans Flex"
    property bool pending: false
    property string status: ""
    property string now: Qt.formatTime(new Date(), "hh:mm")
    function signIn() {
        if (pending || !account.text.length || session.currentIndex < 0) return
        pending = true
        status = ""
        sddm.login(account.text, password.text, session.currentIndex)
        password.clear()
    }
    Connections {
        target: sddm
        function onLoginFailed() {
            root.pending = false
            root.status = qsTr("Sign-in failed. Check your name and password.")
            password.forceActiveFocus()
        }
    }
    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: root.now = Qt.formatTime(new Date(), "hh:mm")
    }
    Image {
        anchors.fill: parent
        source: "Dusk.png"
        fillMode: Image.PreserveAspectCrop
    }
    Rectangle { anchors.fill: parent; color: "#2210224e" }
    Text {
        anchors { left: parent.left; top: parent.top; margins: 25 }
        text: "✦  LumenStep"
        color: "white"
        font { family: root.uiFamily; pixelSize: 18; weight: Font.DemiBold }
    }
    Text {
        anchors { right: parent.right; top: parent.top; margins: 25 }
        text: root.now
        color: "white"
        font { family: root.uiFamily; pixelSize: 18; weight: Font.DemiBold }
    }
    component Entry: TextField {
        width: parent.width
        height: 44
        leftPadding: 14
        color: "#142340"
        font { family: root.uiFamily; pixelSize: 16 }
        placeholderTextColor: "#607390"
        selectByMouse: true
        enabled: !root.pending
        background: Rectangle {
            radius: 10
            border.width: parent.activeFocus ? 2 : 1
            border.color: parent.activeFocus ? "#1766d8" : "#c4cfe0"
        }
    }
    component Picker: ComboBox {
        width: parent.width
        height: 36
        font { family: root.uiFamily; pixelSize: 14 }
        textRole: "name"
        enabled: !root.pending
        palette.text: "#21375c"
        palette.buttonText: "#21375c"
        palette.base: "white"
        background: Rectangle {
            radius: 9
            color: "#e6edf9"
            border.color: parent.activeFocus ? "#1766d8" : "#e6edf9"
        }
    }
    Rectangle {
        width: Math.min(390, root.width - 32)
        height: form.height + 48
        anchors.centerIn: parent
        radius: 22
        color: "#f8f8faff"
        border.color: "#e7edf9"
        Column {
            id: form
            anchors.centerIn: parent
            width: parent.width - 56
            spacing: 12
            Text {
                text: qsTr("Sign in")
                font { family: "Google Sans Flex Display"; pixelSize: 28; weight: Font.DemiBold }
                color: "#142340"
            }
            Entry {
                id: account
                text: userModel.lastUser
                placeholderText: qsTr("Username")
                onAccepted: password.forceActiveFocus()
                KeyNavigation.tab: password
            }
            Entry {
                id: password
                echoMode: TextInput.Password
                placeholderText: qsTr("Password")
                onAccepted: root.signIn()
                KeyNavigation.tab: submit
            }
            Button {
                id: submit
                width: parent.width
                height: 44
                enabled: !root.pending && account.text.length > 0 && session.currentIndex >= 0
                onClicked: root.signIn()
                contentItem: Text {
                    text: root.pending ? qsTr("Signing in…") : qsTr("Sign in")
                    color: "white"
                    font { family: root.uiFamily; pixelSize: 16; weight: Font.DemiBold }
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                background: Rectangle {
                    radius: 10
                    color: submit.down ? "#1249a1" : submit.enabled ? "#1766d8" : "#768cae"
                    border.width: submit.activeFocus ? 2 : 0
                    border.color: "#122768"
                }
            }
            Text {
                width: parent.width
                text: root.status
                color: "#a62a33"
                font { family: root.uiFamily; pixelSize: 13 }
                wrapMode: Text.Wrap
                visible: text.length > 0
            }
            Picker {
                id: session
                model: sessionModel
                currentIndex: Math.max(0, sessionModel.lastIndex)
                Accessible.name: qsTr("Desktop session")
            }
            Picker {
                model: keyboard.layouts
                textRole: "longName"
                visible: keyboard.enabled && count > 1
                currentIndex: keyboard.currentLayout
                onActivated: keyboard.currentLayout = currentIndex
                Accessible.name: qsTr("Keyboard layout")
            }
        }
    }
    Row {
        anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 18 }
        spacing: 16
        component Power: Button {
            font.family: root.uiFamily
            width: 116
            height: 36
            palette.buttonText: "white"
            background: Rectangle {
                radius: 18
                color: parent.activeFocus || parent.hovered ? "#1766d8" : "#9913244d"
            }
        }
        Power { text: qsTr("Restart"); visible: sddm.canReboot; onClicked: sddm.reboot() }
        Power { text: qsTr("Shut down"); visible: sddm.canPowerOff; onClicked: sddm.powerOff() }
    }
    Component.onCompleted: {
        if (account.text.length) password.forceActiveFocus()
        else account.forceActiveFocus()
    }
}
