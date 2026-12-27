#!/bin/sh
# MICOM CACHED M-CAN REPLAY (started by payload.sh; setting MICOM_CACHE=1, 3D-High cars / optCanDB=2).
# 0x25D (battery conditioning + heater power) and 0x2AD (preconditioning indicator) are NOT broadcast on E-GMP cars; the
# micom keeps a cached copy and re-plays it on the bus on AskCANMMCANMicomReq (hkg_SCOURGE's power-telemetry daemon polls
# the same way on an IONIQ 5 260128). Read-only: CANService cached sends no CAN frame and takes no TX lock.
# Restarts CANService each hour; stops when the stick is pulled (/tmp/.ndg_nousb) or on SIGTERM.
# MENU-HIDE: 1
echo $$ > /tmp/.ndg_micomicache.pid
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"
stage || { rm -f /tmp/.ndg_micomicache.pid; exit 4; }
CH=""
trap 'kill "$CH" 2>/dev/null; rm -f /tmp/.ndg_micomicache.pid; exit 0' TERM INT
while [ ! -f /tmp/.ndg_nousb ]; do
  "$CS_BIN" --log "$LOG" cached --for 3600 &
  CH=$!
  wait "$CH"; rc=$?
  echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) [cached-keepalive] CANService cached exited rc=$rc"
  [ "$rc" = 0 ] || break     # killed (SIGTERM) or error -> do not restart
  sleep 1
done
rm -f /tmp/.ndg_micomicache.pid
