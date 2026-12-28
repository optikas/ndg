// Tweaks card (module webui, developer tools): phone web interface on the Wireless Android Auto hotspot.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 1000
    height: 150
    title: "Phone Web Interface"
    note: "http://10.10.0.1:8080 · RAM-only"
    help: "Runs a small RAM-only web page on the wireless Android Auto hotspot (10.10.0.1:8080; the firewall opens the port only for the hotspot subnet 10.10.0.0/24). Open it on the phone while Android Auto runs: installed build version, Android Auto Start/Stop/Restart, a GitHub update check and ZIP upload (OTA: copied onto this stick with your settings kept), and small settings toggles. Developer tool: needs Developer tools on (DEBUG_TOOLS=1); the page is served in plain HTTP on the hotspot only."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Open http://10.10.0.1:8080 on the phone while Android Auto runs" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.pg ? cc.pg.setting("WEB_UI", 0) === 1 : false; onToggled: if (cc.pg) cc.pg.pick("WEB_UI", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 10; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: "Needs Developer tools on. Update check reads the develop-latest GitHub release; a ZIP can also be uploaded by hand." }
}