#!/bin/sh
# Detached switch worker (started by phone.sh switch): pin target -> stop AA -> start AA again.
# Runs in its own session so an SSH / hotspot drop during the stop does not abort it.
D="$(cd "$(dirname "$0")" && pwd)"
MAC="$(printf '%s' "$1" | tr 'A-F' 'a-f' | tr -cd '0-9a-f:')"
case "$MAC" in
  [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
  *) exit 2;;
esac
printf '%s' "$MAC" > /tmp/.ndg_aa_pin_force
[ -f "$D/wireless-stop.sh" ] && sh "$D/wireless-stop.sh" >/tmp/.ndg_aa_switch.log 2>&1
# second stop pass: a start that was still in its bring-up may have written the lock after our first stop
[ -f "$D/wireless-stop.sh" ] && sh "$D/wireless-stop.sh" >>/tmp/.ndg_aa_switch.log 2>&1
# the start may have raced and consumed the force file without pinning? it only removes it after reading it at S4 - 
# re-write it right before the start so the pin is certain
printf '%s' "$MAC" > /tmp/.ndg_aa_pin_force
echo "$(date +%H:%M:%S) switch-run: starting pinned to $MAC" >>/tmp/.ndg_aa_switch.log
# WIFI_DUAL=1 (developer tools): the second link goes idle with every AA start (the supervisor does not auto-join);
# bring it back after the hotspot has settled, so a switched session does not lose the home network / SSH.
if [ "$(sed -n 's/^WIFI_DUAL=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 1 ] && \
   [ "$(sed -n 's/^DEBUG_TOOLS=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 1 ] && \
   [ -f "$D/../ssh/_wifi_dual.sh" ]; then
  ( sleep 45; sh "$D/../ssh/_wifi_dual.sh" up ) </dev/null >>/tmp/.ndg_aa_switch.log 2>&1 &
fi
sh "$D/wireless-start.sh" >>/tmp/.ndg_aa_switch.log 2>&1
echo "$(date +%H:%M:%S) switch-run: end" >>/tmp/.ndg_aa_switch.log
