// Android Auto page card (slot "aa"): which paired phone gets the wireless Android Auto session.
// The list comes from android-auto/phone.sh list (/tmp/.ndg_aa_phones: "mac|name|connected|last" lines + a "pref|<mac>" line);
// the active session phone from /tmp/.ndg_aa_phone ("mac|name", written by wireless.sh when the phone connects).
// Switching = bump the choice file /tmp/.ndg_tap/aa/AA_PHONE_<n> (read) and tap android-auto.phone-switch: the script pins
// the Bluetooth bridge to that phone, stops AA and starts it again; the choice is also saved as the preferred phone.
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    property var phones: []            // [{ idx, mac, name, conn }]
    property string pref: ""           // preferred MAC from the stick (ndg-aa-phone.conf)
    property string curMac: ""
    property string curName: ""
    property bool listed: false
    property real lastList: 0
    property bool busy: false
    property int rowH: 54
    height: 150 + Math.max(1, phones.length) * rowH + 26
    function readFile(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function refresh() {
        readFile("/tmp/.ndg_aa_phones", function(t) {
            var a = [], p = "", l = String(t).split("\n")
            for (var i = 0; i < l.length; i++) {
                var f = l[i].split("|")
                if (f[0] === "pref") { p = f[1] || ""; continue }
                if (f.length >= 3 && /^[0-9a-f:]{17}$/.test(f[0])) a.push({ idx: a.length, mac: f[0], name: f[1] || "?", conn: Number(f[2]) === 1 })
            }
            cc.phones = a; cc.pref = p
        })
        readFile("/tmp/.ndg_aa_phone", function(t) {
            var f = String(t).replace(/\s+$/, "").split("|")
            if (f.length >= 2 && /^[0-9a-f:]{17}$/.test(f[0])) { cc.curMac = f[0]; cc.curName = f[1] } else { cc.curMac = ""; cc.curName = "" }
        })
    }
    function nameOf(mac) {
        for (var i = 0; i < cc.phones.length; i++) if (cc.phones[i].mac === mac) return cc.phones[i].name
        return ""
    }
    function usePhone(idx) {
        if (cc.busy) return
        cc.busy = true
        readFile("/tmp/.ndg_tap/aa/AA_PHONE_" + (idx + 1), function(t) {
            if (String(t).replace(/\s+/g, "") !== "" && cc.hub) cc.hub.tap("android-auto.phone-switch")
            cc.busyTimer.restart()
        })
    }
    Timer { id: busyTimer; interval: 25000; onTriggered: cc.busy = false }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: {
        cc.refresh()
        // list once when the page opens, and again every 8 s while the list is still empty (the runner creates the tap
        // file for a new script within ~30 s of a plug)
        if (cc.hub && (!cc.listed || (cc.phones.length === 0 && Date.now() - cc.lastList > 8000))) {
            cc.listed = true; cc.lastList = Date.now(); cc.hub.tap("android-auto.phone-list")
        }
    } }
    NdgCard {
        width: cc.width; height: cc.height; title: "Phone"; note: "wireless Android Auto"
        accent: cc.curMac !== ""
        help: "With two Bluetooth-paired phones in the car, wireless Android Auto goes to whichever phone asks first. This card lists the phones paired with the car (Bluetooth): tap one to make it the Android Auto phone: the session is stopped, the Bluetooth bridge is pinned to that phone and Android Auto starts again (about 15-30 s). The pinned phone is also remembered on the stick (ndg-aa-phone.conf) and is used first whenever it is connected to the car; when it is not in the car, any paired phone can connect as before. The other phone is not served by the bridge while a phone is pinned, so it cannot take the session."
        Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: cc.curMac !== "" ? "#5BD17A" : "#F0F1F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
               text: cc.curName !== "" ? "Connected: " + cc.curName : (cc.phones.length > 0 ? "No phone on Android Auto - tap one below" : "Reading paired phones (Bluetooth)…") }
        Text { x: 0; y: 26; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: cc.pref !== "" ? "Preferred: " + (cc.nameOf(cc.pref) || cc.pref) + " (used when it is in the car)" : "No preferred phone: whichever phone asks first connects" }
        Column { x: 0; y: 52; width: parent.width; spacing: 6
            Repeater {
                model: cc.phones
                Rectangle { width: parent.width; height: cc.rowH - 6; radius: 12; color: "#2B2D33"
                    border.color: modelData.mac === cc.curMac ? "#4CAF62" : (modelData.mac === cc.pref ? "#3C5574" : "#43464D")
                    Text { x: 14; anchors.verticalCenter: parent.verticalCenter; width: parent.width - 174; elide: Text.ElideRight; color: "#F4F5F6"
                           font.family: "HKMC_FONT_R"; font.pixelSize: 19
                           text: modelData.name + (modelData.conn ? "  · connected" : "") + (modelData.mac === cc.pref ? "  · preferred" : "") }
                    Rectangle { anchors.right: parent.right; anchors.rightMargin: 10; anchors.verticalCenter: parent.verticalCenter
                        width: 128; height: 40; radius: 12; color: modelData.mac === cc.curMac ? "#1F3626" : (cc.busy ? "#2A2C31" : "#1B2430")
                        border.color: modelData.mac === cc.curMac ? "#4CAF62" : "#3C5574"
                        Text { anchors.centerIn: parent; color: modelData.mac === cc.curMac ? "#CFEBD6" : "#CFE0F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
                               text: modelData.mac === cc.curMac ? "In use" : (cc.busy ? "Switching…" : "Use this") }
                        MouseArea { anchors.fill: parent; enabled: modelData.mac !== cc.curMac && !cc.busy
                                    onClicked: cc.usePhone(modelData.idx) } }
                }
            }
        }
    }
}