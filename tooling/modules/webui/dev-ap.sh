#!/bin/sh
# MENU-HIDE: 1
# MENU-TITLE: Dev / update Wi-Fi: toggle
# MENU-DESC: Stops wireless Android Auto cleanly, opens a dedicated 2.4 GHz Wi-Fi (Ioniq5NDG) with the web page on http://10.10.0.1, and restarts Android Auto when switched off.
# Dedicated RAM-only dev / update Wi-Fi (the "dev hotspot" idea from UltraHQ's i30 fork, built on our shared-AP owner):
#   on : stops wireless Android Auto cleanly (wireless-stop.sh + StopListenSPP + CarPlay worker + projection AP owners),
#        then acquires the shared AP with owner "dev" (SSID/PSK below, 2.4 GHz ch 6, 10.10.0.1/24) through
#        android-auto/projection-ap.sh, starts ndg_web on 10.10.0.1:80 + :8080 + DNS :53 (the flag file makes the DNS
#        answer 10.10.0.1 and /generate_204 answer 204, so Android validates this Wi-Fi and uses it for the browser),
#        firewall only for 10.10.0.0/24 on wlan0. A guard loop keeps the AP owner record, IP, udhcpd, the web server
#        and the status file alive.
#   off: stops the web server, releases the AP (wlan0 back to managed) and - when AA_WIRELESS_AUTO=1 - relaunches
#        wireless Android Auto by itself (no Start tap, no reboot).
# SSID/PSK defaults: Ioniq5NDG / ioniq5ndg; override on the stick in <stick>/ndg-webap.conf (SSID=..., PSK=...).
# Status for the hub card: /tmp/.ndg_webap.status (mode=, ssid=, psk=, ip=, web=, clients=, msg=)
# Actions: on|off|toggle|guard|status
. "$(dirname "$0")/../_common.sh"

R=/run/ndg_webap
ACTIVE=$R/active
GUARD=$R/guard.pid
STATF=/tmp/.ndg_webap.status
LOG=$R/log
LOCK=/run/.ndg_webap.lock
WLAN=wlan0
IP=10.10.0.1
WEBPORT=8080
ALTPORT=80
DNSPORT=53
TOKF=/tmp/.ndg_web.token
BINRAM=/tmp/.ndg_web_bin
WEBPIDF=$R/web.pid
AAP=$NDG_MODS/android-auto/projection-ap.sh
APP_ROOT=/run/ndg_projection_ap
AAUUID="4DE17A00-52CB-11E6-BDF4-0800200C9A66"

SSID=Ioniq5NDG
PSK=ioniq5ndg
if [ -f "$USB_ROOT/ndg-webap.conf" ]; then
  while IFS='=' read -r _k _v; do
    _v=$(printf '%s' "$_v" | tr -cd 'A-Za-z0-9._-')
    case "$_k" in
      SSID) [ -n "$_v" ] && [ ${#_v} -le 32 ] && SSID="$_v" ;;
      PSK)  [ ${#_v} -ge 8 ] && [ ${#_v} -le 32 ] && PSK="$_v" ;;
    esac
  done < "$USB_ROOT/ndg-webap.conf"
fi

say(){ _m="$(date +%H:%M:%S 2>/dev/null) $*"; echo "$_m" >> "$LOG" 2>/dev/null; [ -n "${L:-}" ] && echo "$_m" >> "$L" 2>/dev/null; return 0; }

write_state(){ # $1 mode $2 web $3 clients $4 msg
  case "$4" in *\"*|*\\*) return 0;; esac
  printf 'mode=%s\nssid=%s\npsk=%s\nip=%s\nweb=%s\nclients=%s\nmsg=%s\n' "$1" "$SSID" "$PSK" "$IP" "${2:-0}" "${3:-0}" "$4" > "$STATF.tmp" 2>/dev/null && mv -f "$STATF.tmp" "$STATF" 2>/dev/null
  return 0
}

tmo(){ _t=$1; shift; "$@" & _p=$!; ( sleep "$_t"; kill -9 "$_p" 2>/dev/null ) >/dev/null 2>&1 & _w=$!
  wait "$_p" 2>/dev/null; _r=$?; { kill "$_w"; wait "$_w"; } >/dev/null 2>&1; return "$_r"; }

lock(){
  _n=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    _p=$(cat "$LOCK/pid" 2>/dev/null)
    [ -n "$_p" ] && [ -d "/proc/$_p" ] || { rm -rf "$LOCK"; continue; }
    _n=$((_n+1)); [ "$_n" -lt 350 ] || { echo "dev Wi-Fi lock timed out (pid $_p)" >> "$LOG"; exit 1; }
    sleep 0.1
  done
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT; trap 'exit 1' HUP INT TERM
}

find_bin(){ for _b in "${NDG_CODE:-/tmp/.ndg_rt}/bin/ndg_web" /tmp/.ndg_rt/bin/ndg_web "$USB_ROOT/bin/ndg_web" /tmp/.ndg_code/bin/ndg_web; do
    [ -s "$_b" ] && { echo "$_b"; return 0; }; done; return 1; }
find_bb(){ for _b in "${NDG_CODE:-/tmp/.ndg_rt}/bin/ndg_busybox" /tmp/.ndg_rt/bin/ndg_busybox "$USB_ROOT/bin/ndg_busybox" /tmp/.ndg_code/bin/ndg_busybox; do
    [ -s "$_b" ] && { echo "$_b"; return 0; }; done; return 1; }

ensure_token(){
  _t=""
  [ -f "$TOKF" ] && _t=$(tr -cd 'A-Za-z0-9' 2>/dev/null < "$TOKF" | head -c 24)
  if [ ${#_t} -lt 24 ]; then
    _t=$(tr -dc 'A-Za-z0-9' 2>/dev/null < /dev/urandom | head -c 24)
    [ ${#_t} -ge 24 ] || _t=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | tr -cd 'A-Za-z0-9' | head -c 24)
    while [ ${#_t} -lt 24 ]; do _t="${_t}0"; done
    _t=$(printf '%s' "$_t" | head -c 24)
    printf '%s\n' "$_t" > "$TOKF.tmp" && chmod 600 "$TOKF.tmp" 2>/dev/null && mv -f "$TOKF.tmp" "$TOKF"
  fi
}

fw_open(){
  command -v iptables >/dev/null 2>&1 || return 0
  for _r in "udp $DNSPORT" "tcp $DNSPORT" "tcp $ALTPORT" "tcp $WEBPORT"; do
    set -- $_r
    iptables -C INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p "$1" --dport "$2" -j ACCEPT 2>/dev/null || \
      iptables -I INPUT 1 -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p "$1" --dport "$2" -j ACCEPT 2>/dev/null || true
  done
  iptables -C INPUT -i "$WLAN" -s 10.10.0.0/24 -p icmp -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i "$WLAN" -s 10.10.0.0/24 -p icmp -j ACCEPT 2>/dev/null || true
}
fw_close(){
  command -v iptables >/dev/null 2>&1 || return 0
  for _r in "udp $DNSPORT" "tcp $DNSPORT" "tcp $ALTPORT" "tcp $WEBPORT"; do
    set -- $_r
    while iptables -D INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p "$1" --dport "$2" -j ACCEPT 2>/dev/null; do :; done
  done
  while iptables -D INPUT -i "$WLAN" -s 10.10.0.0/24 -p icmp -j ACCEPT 2>/dev/null; do :; done
}

web_alive(){ _p=$(cat "$WEBPIDF" 2>/dev/null); [ -n "$_p" ] && [ -d "/proc/$_p" ] && tr '\0' ' ' 2>/dev/null < "/proc/$_p/cmdline" | grep -q 'ndg_web'; }

web_start(){
  ip -4 addr show "$WLAN" 2>/dev/null | grep -q "inet $IP/" || { say "web: $IP is not on $WLAN - not starting"; return 1; }
  fw_open
  web_alive && return 0
  _bin=$(find_bin) || { say "web: ndg_web binary not found"; return 1; }
  ensure_token
  { cp "$_bin" "$BINRAM.ndgnew" 2>/dev/null && chmod 0755 "$BINRAM.ndgnew" && mv -f "$BINRAM.ndgnew" "$BINRAM"; } || { say "web: could not stage the binary in /tmp"; return 1; }
  echo $(( $(date +%s 2>/dev/null || echo 0) + 600 )) > "$R/validate" 2>/dev/null
  "$BINRAM" "$WEBPORT" --bind "$IP" --also-port "$ALTPORT" --dns-port "$DNSPORT" --flag-file "$R/validate" \
    --token-file "$TOKF" --ota-script "$NDG_MODS/webui/ota-update.sh" --settings /tmp/.ndg_settings.conf >> "$LOG" 2>&1 </dev/null &
  _np=$!; echo "$_np" > "$WEBPIDF"
  sleep 0.4 2>/dev/null || sleep 1
  if [ -d "/proc/$_np" ]; then say "web: ON (pid $_np) -> http://$IP/ and :$WEBPORT"; return 0; fi
  rm -f "$WEBPIDF"; say "web: FAILED to start (bind $IP failed? see $LOG)"; return 1
}

web_stop(){
  if [ -f "$WEBPIDF" ]; then
    _p=$(cat "$WEBPIDF" 2>/dev/null); [ -n "$_p" ] && kill "$_p" 2>/dev/null
    _i=0; while [ -n "$_p" ] && [ -d "/proc/$_p" ] && [ "$_i" -lt 20 ]; do sleep 0.1 2>/dev/null || sleep 1; _i=$((_i+1)); done
    [ -n "$_p" ] && [ -d "/proc/$_p" ] && kill -9 "$_p" 2>/dev/null
    rm -f "$WEBPIDF"
  fi
  for _p in $(pidof .ndg_web_bin ndg_web 2>/dev/null); do
    case "$(tr '\0' ' ' 2>/dev/null < "/proc/$_p/cmdline")" in *"$IP"*) kill "$_p" 2>/dev/null;; esac
  done
  fw_close
}

count_clients(){ _c=$(iw dev "$WLAN" station dump 2>/dev/null | grep -c '^Station '); echo "${_c:-0}"; }

stop_projections(){
  if [ -f "$NDG_MODS/android-auto/_aa_state.sh" ]; then
    . "$NDG_MODS/android-auto/_aa_state.sh"
    touch "$AA_STOPF" 2>/dev/null
    if [ -n "$(aa_owner_pid)" ] && [ -f "$NDG_MODS/android-auto/wireless-stop.sh" ]; then
      say "stopping wireless Android Auto"; tmo 40 sh "$NDG_MODS/android-auto/wireless-stop.sh" >> "$LOG" 2>&1
    fi
    _w=0; while [ "$_w" -lt 15 ] && aa_owner_pid >/dev/null; do sleep 1; _w=$((_w+1)); done
    _op=$(aa_owner_pid)
    if [ -n "$_op" ]; then say "forcing remaining wireless.sh pid $_op down"; kill "$_op" 2>/dev/null; sleep 1; kill -9 "$_op" 2>/dev/null; rm -f "$AA_LOCKP"; fi
  fi
  # StopListenSPP (AA UUID): the phone cannot trigger Android Auto while the dev Wi-Fi runs
  tmo 3 dbus-send --session --type=method_call --print-reply --reply-timeout=1500 \
    --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
    org.bluez.Adapter.Adapter.v2_0.StopListenSPP string:"$AAUUID" string:"Android Auto" >> "$LOG" 2>&1
  _cp=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
  if [ -n "$_cp" ] && [ -d "/proc/$_cp" ] && [ -f "$NDG_MODS/carplay/stop.sh" ]; then
    say "stopping the CarPlay worker"; tmo 12 sh "$NDG_MODS/carplay/stop.sh" >> "$LOG" 2>&1
  fi
  tmo 25 sh "$AAP" release aa >> "$LOG" 2>&1
  tmo 25 sh "$AAP" release carplay >> "$LOG" 2>&1
}

# wireless Android Auto back after the dev Wi-Fi (or a failed attempt): the same relaunch the off path does
aa_relaunch(){
  _auto=$(sed -n 's/^AA_WIRELESS_AUTO=\([01]\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | tail -n 1)
  if [ "${_auto:-1}" = 1 ] && [ -f "$NDG_MODS/android-auto/wireless-start.sh" ]; then
    ( sleep 3; PJ_WAIT=0 AA_WAIT_APP=60 sh "$NDG_MODS/android-auto/wireless-start.sh" ) </dev/null >/dev/null 2>&1 &
    say "wireless Android Auto relaunched"
    return 0
  fi
  ( tmo 3 connmanctl enable wifi >/dev/null 2>&1 ) &
  tmo 6 systemctl start supplicantmanager.path >/dev/null 2>&1
  return 1
}

do_guard(){
  echo $$ > "$APP_ROOT/owners/dev" 2>/dev/null
  web_start
  while [ -f "$ACTIVE" ]; do
    tmo 10 sh "$AAP" guard >> "$LOG" 2>&1
    echo $$ > "$APP_ROOT/owners/dev" 2>/dev/null
    web_alive || web_start
    echo $(( $(date +%s 2>/dev/null || echo 0) + 600 )) > "$R/validate" 2>/dev/null
    _cl=$(count_clients)
    if [ "$_cl" -ge 1 ] 2>/dev/null; then
      write_state on "$(web_alive && echo 1 || echo 0)" "$_cl" "Connected ($_cl) · http://$IP"
    else
      write_state on "$(web_alive && echo 1 || echo 0)" 0 "Ready · http://$IP"
    fi
    sleep 5
  done
  say "guard: active flag gone - exiting"
}

do_on(){
  lock
  if [ -f "$ACTIVE" ] && [ -f "$APP_ROOT/wpa.pid" ] && kill -0 "$(cat "$APP_ROOT/wpa.pid" 2>/dev/null)" 2>/dev/null; then
    web_start; write_state on "$(web_alive && echo 1 || echo 0)" "$(count_clients)" "Ready · http://$IP"; say "already ON ($SSID @ $IP)"; return 0
  fi
  mkdir -p "$R"; : > "$ACTIVE"
  write_state starting 0 0 "Stopping Android Auto..."
  say "ON: stopping Android Auto, then AP $SSID on $WLAN ch 6"
  stop_projections
  BB=$(find_bb)
  if [ -z "$BB" ]; then say "no ndg_busybox for udhcpd"; rm -f "$ACTIVE"; write_state off 0 0 "Error: no busybox for DHCP"; return 1; fi
  # the unit's busybox is a multi-call binary that only knows itself as "busybox" (running ndg_busybox gives
  # "applet not found"): stage a copy under that name, like wireless.sh does for the AA hotspot
  cp -f "$BB" "$R/busybox" 2>/dev/null && chmod 0755 "$R/busybox" 2>/dev/null && BB="$R/busybox"
  write_state starting 0 0 "Starting the dev Wi-Fi ($SSID)..."
  _apout=$(tmo 60 sh "$AAP" acquire dev $$ "$SSID" "$PSK" 6 "$BB" 0 2>&1); _arc=$?
  echo "$_apout" >> "$LOG" 2>/dev/null
  if [ "$_arc" != 0 ]; then
    say "AP acquire failed rc=$_arc: $(echo "$_apout" | tail -n 2 | tr '\n' ' ')"
    say "acquire output: $(echo "$_apout" | tr '\n' '|' | cut -c1-700)"
    rm -f "$ACTIVE"
    tmo 20 sh "$AAP" release dev >> "$LOG" 2>&1
    write_state off 0 0 "Error: could not start the Wi-Fi — Android Auto restarts"
    aa_relaunch
    return 1
  fi
  say "AP up: $SSID ch 6 $IP"
  if [ -f "$GUARD" ]; then _g=$(cat "$GUARD" 2>/dev/null); [ -n "$_g" ] && kill "$_g" 2>/dev/null; fi
  sh "$0" guard </dev/null >> "$LOG" 2>&1 &
  echo $! > "$GUARD"
  _i=0; while [ "$_i" -lt 24 ]; do web_alive && break; sleep 0.5; _i=$((_i+1)); done
  write_state on "$(web_alive && echo 1 || echo 0)" 0 "Ready · http://$IP"
  say "ON: Wi-Fi '$SSID' (key $PSK) at $IP - join it and open http://$IP"
  echo "Dev Wi-Fi ON: join '$SSID' (key $PSK), open http://$IP (or http://$IP:$WEBPORT). Turn it off to restart Android Auto."
  return 0
}

do_off(){
  lock
  write_state stopping 0 0 "Stopping the dev Wi-Fi & restarting Android Auto..."
  rm -f "$ACTIVE"
  if [ -f "$GUARD" ]; then _g=$(cat "$GUARD" 2>/dev/null); [ -n "$_g" ] && { kill "$_g" 2>/dev/null; sleep 0.5; kill -9 "$_g" 2>/dev/null; }; rm -f "$GUARD"; fi
  web_stop
  tmo 25 sh "$AAP" release dev >> "$LOG" 2>&1
  say "OFF: dev Wi-Fi stopped, wlan0 back to managed mode"
  if aa_relaunch; then
    write_state off 0 0 "Off · Wireless Android Auto starting again..."
    say "OFF: wireless Android Auto relaunched"
    echo "Dev Wi-Fi OFF - Wireless Android Auto is starting again"
  else
    write_state off 0 0 "Off"
    echo "Dev Wi-Fi OFF (AA_WIRELESS_AUTO is 0: Android Auto was not restarted)"
  fi
  return 0
}

is_on(){ [ -f "$ACTIVE" ] && _g=$(cat "$GUARD" 2>/dev/null) && [ -n "$_g" ] && [ -d "/proc/$_g" ]; }

case "${1:-toggle}" in
  on|1|start) do_on ;;
  off|0|stop) do_off ;;
  guard) do_guard ;;
  status) if is_on; then echo "ON: $SSID/$PSK @ $IP"; else echo "OFF"; fi ;;
  toggle|*) if is_on; then do_off; else do_on; fi ;;
esac
