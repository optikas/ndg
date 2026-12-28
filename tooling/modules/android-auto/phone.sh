#!/bin/sh
# Wireless Android Auto: choose which paired phone gets the session.
# MENU-HIDE: 1
# MENU-TITLE: Android Auto: choose the phone
# MENU-DESC: Lists the Bluetooth-paired phones (bluez session D-Bus, one bus name per device) and switches / prefers the wireless Android Auto phone.
#   phone.sh list                 -> write /tmp/.ndg_aa_phones ("mac|name|connected|paired|last") + choice files
#                                    /tmp/.ndg_tap/aa/AA_PHONE_<n> (content = mac) for the hub card
#   phone.sh switch <mac|index>   -> pin the vbtd bridge to that phone, stop AA, start AA again (pin is read by wireless.sh S7)
#   phone.sh switch-tap           -> same, the target comes from the newest choice file (hub card tap)
#   phone.sh prefer <mac|->       -> persist the preferred phone (stick file ndg-aa-phone.conf, PREF_BT=<mac>); at start it is
#                                    pinned ONLY when that phone is currently connected over Bluetooth (in the car)
#   phone.sh connected <mac>      -> exit 0 when the bluez device is Connected (used by wireless.sh before pinning)
#   phone.sh name <mac>           -> print the phone's alias
#   phone.sh current              -> print "mac|name" of the phone on the AA session (from vbtd.log) + the connected one
# Device interface: org.bluez.Device.Device.v2_0, object /dev_<MAC with _>, bus name org.bluez.Device.Device.v2_0_dev_<MAC with _>.
# Methods used: org.bluez.Device.Device.v2_0.getAliasAttribute / getConnectedAttribute / getPairedAttribute / getLastConnectedTimeAttribute.
. "$(dirname "$0")/../_common.sh"

LIST=/tmp/.ndg_aa_phones
CUR=/tmp/.ndg_aa_phone
FORCE=/tmp/.ndg_aa_pin_force
CD=/tmp/.ndg_tap/aa
PRIV="$USB_ROOT/ndg-aa-phone.conf"
VLOG=/run/ndg_aa/vbtd.log
D="$(cd "$(dirname "$0")" && pwd)"

mac_up(){ printf '%s' "$1" | tr 'A-F' 'a-f' | tr -cd '0-9a-f:'; }
mac_dev(){ printf '%s' "$1" | tr 'a-f' 'A-F' | tr ':' '_'; }

# devices: MACs of every bluez Device bus (paired phones; one bus name per device)
devices(){
  T 4 dbus-send --session --print-reply --reply-timeout=2000 --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null \
    | tr -d '"' | sed -n 's/^ *string org\.bluez\.Device\.Device\.v2_0_dev_\([0-9A-F_]*\)$/\1/p' | while read -r _d; do
        printf '%s\n' "$(printf '%s' "$_d" | tr 'A-F' 'a-f' | tr '_' ':')"; done
}
# attr MAC METHOD -> print the last line of the reply (string "..." | boolean true | uint32 N)
attr(){
  _dev=$(mac_dev "$1")
  T 4 dbus-send --session --print-reply --reply-timeout=2000 --dest="org.bluez.Device.Device.v2_0_dev_$_dev" "/dev_$_dev" \
    "org.bluez.Device.Device.v2_0.$2" 2>/dev/null | tail -n 1 | sed 's/^ *//'
}
dev_name(){ attr "$1" getAliasAttribute | sed -n 's/^string "\(.*\)"$/\1/p' | tr -d '\000' | cut -c1-60; }
dev_conn(){ [ "$(attr "$1" getConnectedAttribute)" = "boolean true" ]; }

do_list(){
  mkdir -p "$CD"; _o=/tmp/.ndg_aa_phones.$$; : > "$_o"; _n=0
  for _m in $(devices); do
    _nm=$(dev_name "$_m"); _co=0; dev_conn "$_m" && _co=1
    _pa=$(attr "$_m" getPairedAttribute); [ "$_pa" = "boolean true" ] || _co=0
    _la=$(attr "$_m" getLastConnectedTimeAttribute | sed 's/^uint32 //')
    printf '%s|%s|%s|%s|%s\n' "$_m" "${_nm:-?}" "$_co" "$_la" >> "$_o"
    _n=$((_n + 1)); _f="$CD/AA_PHONE_$_n"
    [ -f "$_f" ] || : > "$_f"; printf '%s\n' "$_m" > "$_f"
    # the reader bumps the atime of the chosen file; keep the list files "old" so a fresh listing does not look like a pick
    touch -a -t 202001010000 "$_f" 2>/dev/null || true
  done
  # drop stale choices beyond the count
  _k=$((_n + 1)); while [ "$_k" -le 12 ]; do _f="$CD/AA_PHONE_$_k"; [ -f "$_f" ] && rm -f "$_f"; _k=$((_k + 1)); done
  _pr=$(sed -n 's/^PREF_BT=//p' "$PRIV" 2>/dev/null | head -n 1 | tr -d '"\r ')
  printf 'pref|%s\n' "${_pr:--}" >> "$_o"
  mv -f "$_o" "$LIST"
  echo "phones: $_n -> $LIST"; cat "$LIST"
}

# MAC of the phone that opened the Android Auto SPP (last one in vbtd.log)
session_mac(){ sed -n 's/.*in_use opened=1 bd=\([0-9a-f:]*\).*<- Android Auto.*/\1/p' "$VLOG" 2>/dev/null | tail -n 1; }

do_current(){
  _m=$(session_mac); [ -n "$_m" ] || _m=""
  _nm=""; [ -n "$_m" ] && _nm=$(dev_name "$_m")
  [ -n "$_m" ] && printf '%s|%s\n' "$_m" "${_nm:-?}" > "$CUR"
  echo "session: ${_m:-none} ${_nm:+($_nm)}"
  [ -f "$LIST" ] || do_list >/dev/null 2>&1
  echo "-- paired phones --"; cat "$LIST" 2>/dev/null
  echo "preferred: $(sed -n 's/^PREF_BT=//p' "$PRIV" 2>/dev/null | head -n 1 | tr -d '"\r ')"
}

do_prefer(){
  _m=$(mac_up "$1"); _o=/tmp/.ndg_aa_pref.$$
  if [ -z "$_m" ] || [ "$1" = "-" ] || [ "$1" = "any" ]; then
    if [ -f "$PRIV" ]; then grep -v '^PREF_BT=' "$PRIV" > "$_o" 2>/dev/null; mv -f "$_o" "$PRIV"; else rm -f "$_o"; fi
    echo "preferred phone cleared (first phone wins, as before)"
  else
    [ -f "$PRIV" ] && grep -v '^PREF_BT=' "$PRIV" > "$_o" 2>/dev/null
    printf 'PREF_BT=%s\n' "$_m" >> "$_o"; mv -f "$_o" "$PRIV"
    echo "preferred phone: $_m ($(dev_name "$_m")) - pinned at the next wireless start when it is connected to the car"
  fi
  sync
}

pick_mac(){
  case "$1" in
    \"*\" ) ;; esac
  _m=$(mac_up "$1")
  case "$_m" in
    [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) printf '%s' "$_m"; return 0;;
  esac
  case "$1" in
    [0-9]|[1-9][0-9]) # index from the list written by list
      [ -f "$LIST" ] || do_list >/dev/null 2>&1
      sed -n "${1}p" "$LIST" | cut -d'|' -f1; return 0;;
  esac
  return 1
}

do_switch(){
  _m=$(pick_mac "$1"); [ -n "$_m" ] || { echo "phone.sh switch: need a MAC or a list index"; return 2; }
  printf '%s' "$_m" > "$FORCE"
  do_prefer "$_m" >/dev/null 2>&1
  echo "switching wireless Android Auto to $_m ($(dev_name "$_m")): stop + pinned start in the background"
  setsid sh "$D/_phone-switch-run.sh" "$_m" </dev/null >/dev/null 2>&1 &
  echo "switch launched (log /tmp/.ndg_aa_switch.log, progress /tmp/.ndg_aa_status)"
}

do_switch_tap(){   # newest choice file under /tmp/.ndg_tap/aa/AA_PHONE_*
  _best=""; _bt=0
  for _f in "$CD"/AA_PHONE_*; do [ -f "$_f" ] || continue
    _a=$(stat -c %X "$_f" 2>/dev/null || echo 0); _a=${_a:-0}
    if [ "$_a" -gt "$_bt" ] 2>/dev/null; then _bt=$_a; _best=$_f; fi
  done
  [ -n "$_best" ] || { echo "no AA_PHONE_* choice file"; return 2; }
  _m=$(mac_up "$(cat "$_best" 2>/dev/null | tr -d ' \r\n')")
  echo "tap choice: $_best -> $_m"
  do_switch "$_m"
}

case "${1:-current}" in
  list) do_list ;;
  current) do_current ;;
  switch) do_switch "${2:-}" ;;
  switch-tap) do_switch_tap ;;
  prefer) do_prefer "${2:-}" ;;
  connected) dev_conn "$(mac_up "$2")" ;;
  name) dev_name "$(mac_up "$2")" ;;
  *) echo "usage: phone.sh list|current|switch <mac|index>|switch-tap|prefer <mac|->|connected <mac>|name <mac>"; exit 2 ;;
esac