// NDG Settings card (core/hub): disable all USB stick logging (setting USB_LOGGING: 1 = log to USB, 0 = RAM-only).
// From UltraHQ/ndg-i30crdi d71ed5e (portable toggle: zero log files written to the stick when off).
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property bool on: cc.pg ? cc.pg.setting("USB_LOGGING", 1) === 1 : true
    width: pg ? pg.cw : 1000; height: 170; title: "USB logging"; note: cc.on ? "on · logs saved to the USB stick" : "off · RAM-only (zero writes to the stick)"
    help: "When OFF, NDG writes no logs/, recordings/, syslog dumps or CAN/audio captures to the USB stick: everything stays in a 4 MB RAM tmpfs and vanishes on reboot. Settings (ndg-settings.conf) are still saved. Full effect from the next plug; the marker is updated at once."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Write logs & captures to the USB stick" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.on; onToggled: if (cc.pg) cc.pg.pick("USB_LOGGING", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 20; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: cc.on ? "Saves session.log, startup/, syslog & captures into logs/ on the stick." : "OFF: zero log files written to the USB stick (next plug)." }
    Text { x: 0; y: 78; width: parent.width - 20; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
           text: "Useful on a worn USB stick: the stick is only read for the build and settings." }
}
