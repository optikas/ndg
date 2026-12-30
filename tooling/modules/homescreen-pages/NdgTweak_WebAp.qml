// Tweaks card (module webui, developer tools): Dev / update Wi-Fi - a dedicated 2.4 GHz access point (Ioniq5NDG) with the
// phone web interface on http://10.10.0.1. ON stops wireless Android Auto cleanly (the radio is needed for the AP) and
// starts the page; OFF closes the AP and restarts wireless Android Auto by itself. No captive-portal popup: join the
// Wi-Fi by hand and open the address. State: /tmp/.ndg_webap.status (mode=, ssid=, psk=, ip=, web=, clients=, msg=).
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property string mode: "off"
    property string apSsid: "Ioniq5NDG"
    property string apPsk: "ioniq5ndg"
    property string apIp: "10.10.0.1"
    property int clients: 0
    property string msg: "Off (Android Auto mode)"
    property int holdUntil: 0
    property string holdTarget: ""

    property bool isOn: cc.mode === "on" || cc.mode === "starting"
    property bool isBusy: cc.mode === "starting" || cc.mode === "stopping"

    width: pg ? pg.cw : 1000
    height: 214
    title: "Dev / Update Wi-Fi"
    note: "Stops Android Auto · own 2.4 GHz Wi-Fi + web page · RAM-only"
    help: "Switches wireless Android Auto off cleanly (incl. its Bluetooth SPP listener, so the phone cannot take the radio back) and opens a dedicated 2.4 GHz access point (Ioniq5NDG) with the phone web page on http://10.10.0.1 (ports 80 and 8080; the page asks for nothing extra, the token is built in). Join that Wi-Fi from a laptop or phone and open the address: build version, Android Auto Start/Stop, settings and the ZIP update. Turning this off closes the access point and restarts wireless Android Auto by itself. SSID and key can be changed on the stick in ndg-webap.conf (SSID=, PSK=). Developer tool: needs Developer tools on (DEBUG_TOOLS=1)."

    function parseKv(txt) {
        var o = {}, lines = (txt || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
            var eq = lines[i].indexOf("=")
            if (eq > 0) o[lines[i].substring(0, eq)] = lines[i].substring(eq + 1).replace(/\r/g, "")
        }
        return o
    }

    function refreshInfo() {
        try {
            var x = new XMLHttpRequest()
            x.onreadystatechange = function() {
                if (x.readyState !== XMLHttpRequest.DONE) return
                var kv = cc.parseKv(x.responseText || "")
                var m = kv.mode || "off"
                if (Date.now() < cc.holdUntil) {
                    if ((cc.holdTarget === "on" && (m === "starting" || m === "on")) ||
                        (cc.holdTarget === "off" && (m === "stopping" || m === "off"))) {
                        cc.holdUntil = 0
                    } else {
                        m = cc.holdTarget === "on" ? "starting" : "stopping"
                    }
                }
                cc.mode = m
                if (kv.ssid) cc.apSsid = kv.ssid
                if (kv.psk) cc.apPsk = kv.psk
                if (kv.ip) cc.apIp = kv.ip
                cc.clients = kv.clients ? Number(kv.clients) : 0
                if (Date.now() >= cc.holdUntil && kv.msg) cc.msg = kv.msg
            }
            x.open("GET", "file:///tmp/.ndg_webap.status", true)
            x.send()
        } catch (e) {}
    }

    function flip() {
        if (cc.isBusy || !cc.hub) return
        if (cc.mode === "on") {
            cc.holdTarget = "off"; cc.holdUntil = Date.now() + 8000
            cc.mode = "stopping"; cc.msg = "Stopping the Wi-Fi & restarting Android Auto..."
            cc.hub.tap("webui.dev-ap")
        } else {
            cc.holdTarget = "on"; cc.holdUntil = Date.now() + 20000
            cc.mode = "starting"; cc.msg = "Stopping Android Auto & starting the Wi-Fi..."
            cc.hub.tap("webui.dev-ap")
        }
    }

    Timer { interval: 2000; running: cc.visible; repeat: true; triggeredOnStart: true; onTriggered: cc.refreshInfo() }

    Text {
        x: 0; y: 0; width: parent.width - 104; elide: Text.ElideRight
        color: cc.mode === "on" ? (cc.clients > 0 ? "#5BD17A" : "#90CAF9") : (cc.isBusy ? "#E5B24C" : "#E6E8EA")
        font.family: "HKMC_FONT_B"; font.pixelSize: 21
        text: cc.mode === "on"
              ? (cc.clients > 0 ? ("● Wi-Fi connected (" + cc.clients + ")  ·  http://" + cc.apIp) : ("● Wi-Fi on · joining Wi-Fi " + cc.apSsid))
              : (cc.isBusy ? ("◌ " + cc.msg) : ("○ " + cc.msg))
    }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.isOn; busy: cc.isBusy; onToggled: cc.flip() }

    Rectangle {
        x: 0; y: 42; width: parent.width; height: 66; radius: 14
        color: cc.mode === "on" ? "#152538" : "#181E29"
        border.color: cc.mode === "on" ? "#64B5F6" : "#26FFFFFF"; border.width: 1
        Text {
            x: 16; y: 8; width: parent.width - 32; elide: Text.ElideRight
            color: cc.mode === "on" ? "#E3F2FD" : "#9FB0C7"; font.family: "HKMC_FONT_B"; font.pixelSize: 20
            text: "Wi-Fi: " + cc.apSsid + "   ·   Key: " + cc.apPsk + "   ·   2.4 GHz ch 6"
        }
        Text {
            x: 16; y: 37; width: parent.width - 32; elide: Text.ElideRight
            color: "#8FA0B8"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
            text: "Join '" + cc.apSsid + "' on the phone or laptop, then open http://" + cc.apIp + " (or :8080)."
        }
    }

    Text {
        x: 0; y: 118; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
        text: "Turning it off here (or on the page) stops the Wi-Fi and starts Wireless Android Auto again by itself."
    }
}
