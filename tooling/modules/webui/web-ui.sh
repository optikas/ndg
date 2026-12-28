#!/bin/sh
# MENU-HIDE: 1   (driven from the Android Auto hotspot and the settings-apply tap)
# MENU-TITLE: Phone web interface (WEB_UI)
# MENU-DESC: Start or stop the RAM-only phone web page (http://10.10.0.1:8080) on the Android Auto hotspot.
# Phone web interface (ndg_web) on the wireless Android Auto hotspot: http://10.10.0.1:8080
# RAM-only: the binary is copied to /tmp and runs from there; iptables opens :8080 ONLY on wlan0 for 10.10.0.0/24
# (plus an optional :80 -> :8080 redirect). Needs the AP address 10.10.0.1 on wlan0 and WEB_UI=1 + DEBUG_TOOLS=1.
# Actions: on | off | apply (reads WEB_UI + DEBUG_TOOLS) | ap-up | ap-down
L="${L:-/dev/null}"
PIDF=/tmp/.ndg_web.pid
PORT=8080
IP=10.10.0.1
WLAN=wlan0
TOKF=/tmp/.ndg_web.token
BINRAM=/tmp/.ndg_web_bin
D=$(cd "$(dirname "$0")" && pwd)

find_bin() {
  [ -n "${NDG_CODE:-}" ] && [ -f "$NDG_CODE/bin/ndg_web" ] && { echo "$NDG_CODE/bin/ndg_web"; return 0; }
  [ -f /tmp/.ndg_rt/bin/ndg_web ] && { echo /tmp/.ndg_rt/bin/ndg_web; return 0; }
  [ -n "${USB_ROOT:-}" ] && [ -f "$USB_ROOT/bin/ndg_web" ] && { echo "$USB_ROOT/bin/ndg_web"; return 0; }
  [ -f /tmp/.ndg_code/bin/ndg_web ] && { echo /tmp/.ndg_code/bin/ndg_web; return 0; }
  return 1
}

ap_ip_up() {
  ip -4 addr show "$WLAN" 2>/dev/null | grep -q "inet $IP/"
}

ensure_token() {
  _t=""
  [ -f "$TOKF" ] && _t=$(tr -cd 'A-Za-z0-9' 2>/dev/null < "$TOKF" | head -c 24)
  if [ ${#_t} -lt 24 ]; then
    _t=$(tr -dc 'A-Za-z0-9' 2>/dev/null < /dev/urandom | head -c 24)
    [ ${#_t} -ge 24 ] || _t=$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | tr -cd 'A-Za-z0-9' | head -c 24)
    [ ${#_t} -ge 24 ] || _t=$(printf 'ndg%s%s%s' "$(date +%s 2>/dev/null)" "$$" "$(cut -d. -f1 /proc/uptime 2>/dev/null)" | tr -cd 'A-Za-z0-9' | head -c 24)
    while [ ${#_t} -lt 24 ]; do _t="${_t}0"; done
    _t=$(printf '%s' "$_t" | head -c 24)
    printf '%s\n' "$_t" > "$TOKF.tmp" && chmod 600 "$TOKF.tmp" 2>/dev/null && mv -f "$TOKF.tmp" "$TOKF"
  fi
}

fw_open() {
  command -v iptables >/dev/null 2>&1 || return 0
  iptables -C INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null || true
  iptables -C INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j ACCEPT 2>/dev/null || true
  # optional :80 -> :8080 redirect so http://10.10.0.1 works without typing the port (if the nat table exists)
  iptables -t nat -C PREROUTING -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j REDIRECT --to-port "$PORT" 2>/dev/null || \
    iptables -t nat -I PREROUTING 1 -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j REDIRECT --to-port "$PORT" 2>/dev/null || true
}

fw_close() {
  command -v iptables >/dev/null 2>&1 || return 0
  while iptables -D INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null; do :; done
  while iptables -D INPUT -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j ACCEPT 2>/dev/null; do :; done
  while iptables -t nat -D PREROUTING -i "$WLAN" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 80 -j REDIRECT --to-port "$PORT" 2>/dev/null; do :; done
}

do_on() {
  if ! ap_ip_up; then echo "web-ui: AP address $IP is not on $WLAN - not starting" >>"$L"; return 1; fi
  fw_open
  if [ -f "$PIDF" ]; then
    _p=$(cat "$PIDF" 2>/dev/null)
    if [ -n "$_p" ] && [ -d "/proc/$_p" ] && tr '\0' ' ' 2>/dev/null <"/proc/$_p/cmdline" | grep -q '\.ndg_web_bin'; then
      echo "web-ui: already running (pid $_p) on http://$IP:$PORT" >>"$L"; return 0
    fi
  fi
  _bin=$(find_bin) || { echo "web-ui: ndg_web binary not found" >>"$L"; return 1; }
  ensure_token
  if ! { cp "$_bin" "$BINRAM.ndgnew" 2>/dev/null && chmod 0755 "$BINRAM.ndgnew" && mv -f "$BINRAM.ndgnew" "$BINRAM"; }; then
    echo "web-ui: could not stage the binary in /tmp" >>"$L"; return 1
  fi
  _ota="$D/ota-update.sh"
  "$BINRAM" "$PORT" --bind "$IP" --token-file "$TOKF" --ota-script "$_ota" --settings /tmp/.ndg_settings.conf >>"$L" 2>&1 </dev/null &
  _np=$!
  echo "$_np" > "$PIDF"
  sleep 0.3 2>/dev/null || sleep 1
  if [ -d "/proc/$_np" ]; then echo "web-ui: ON (pid $_np) -> http://$IP:$PORT" >>"$L"; return 0; fi
  rm -f "$PIDF"; fw_close
  echo "web-ui: FAILED to start (bind $IP:$PORT failed? see the log above)" >>"$L"
  return 1
}

do_off() {
  if [ -f "$PIDF" ]; then
    _p=$(cat "$PIDF" 2>/dev/null)
    [ -n "$_p" ] && kill "$_p" 2>/dev/null
    i=0
    while [ -n "$_p" ] && [ -d "/proc/$_p" ] && [ "$i" -lt 20 ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done
    [ -n "$_p" ] && [ -d "/proc/$_p" ] && kill -9 "$_p" 2>/dev/null
    rm -f "$PIDF"
  fi
  for _p in $(pidof .ndg_web_bin ndg_web 2>/dev/null); do kill "$_p" 2>/dev/null; done
  fw_close
  echo "web-ui: OFF" >>"$L"
}

sv() { sed -n "s/^$1=\([01]\)\$/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }

case "${1:-apply}" in
  on|1|start) do_on ;;
  off|0|stop) do_off ;;
  ap-down|down) do_off ;;
  ap-up|apply|"")
    _v=$(sv WEB_UI); _d=$(sv DEBUG_TOOLS)
    if [ "${_v:-0}" = 1 ] && [ "${_d:-0}" = 1 ]; then do_on; else do_off; fi
    ;;
  *) echo "usage: web-ui.sh [on|off|apply|ap-up|ap-down]" >&2; exit 2 ;;
esac