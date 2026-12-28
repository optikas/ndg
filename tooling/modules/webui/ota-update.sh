#!/bin/sh
# MENU-HIDE: 1
# MENU-TITLE: OTA update from an uploaded ZIP
# MENU-DESC: Validates /tmp/.ndg_ota.zip in RAM, updates the stick (keeping ndg-settings.conf and ndg-private.conf) and refreshes the RAM copies.
# Unpacks /tmp/.ndg_ota.zip in RAM, checks it is an NDG build (flat or one sub-folder), copies it onto the stick folder keeping
# ndg-settings.conf / ndg-private.conf, refreshes the RAM runtime (/tmp/.ndg_rt) and hub pages (/tmp/.ndg_hs), then reports in
# /tmp/.ndg_ota_status.json ({"state":"done"|"error","msg":"..."}). The uploaded ZIP is removed at the end.
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"

ZIP=/tmp/.ndg_ota.zip
STAGE=/tmp/.ndg_ota_stage
STAT=/tmp/.ndg_ota_status.json
BBRAM=/tmp/.ndg_ota_busybox

set_stat() {
  # $1=state $2=msg (fixed English messages, no quotes/backslashes)
  printf '{"state":"%s","msg":"%s"}\n' "$1" "$2" > "$STAT.tmp" && mv -f "$STAT.tmp" "$STAT"
}

cleanup() {
  rm -rf "$STAGE" "$ZIP" "$BBRAM" "$STAT.tmp"
}

unpack() {
  if command -v busybox >/dev/null 2>&1 && busybox unzip -o -q "$ZIP" -d "$STAGE" 2>>"$L"; then return 0; fi
  if command -v unzip >/dev/null 2>&1 && unzip -o -q "$ZIP" -d "$STAGE" 2>>"$L"; then return 0; fi
  for _bb in "$USB_ROOT/bin/ndg_busybox" "$NDG_CODE/bin/ndg_busybox"; do
    [ -f "$_bb" ] || continue
    cp "$_bb" "$BBRAM" 2>/dev/null && chmod 0755 "$BBRAM"
    if [ -x "$BBRAM" ] && "$BBRAM" unzip -o -q "$ZIP" -d "$STAGE" 2>>"$L"; then return 0; fi
  done
  return 1
}

set_stat "installing" "Checking the ZIP file..."
[ -s "$ZIP" ] || { set_stat "error" "No update ZIP found"; cleanup; exit 1; }
[ -n "${USB_ROOT:-}" ] && [ -d "$USB_ROOT" ] && [ -w "$USB_ROOT" ] || {
  set_stat "error" "USB stick folder is not writable"
  cleanup; exit 1
}

rm -rf "$STAGE"
mkdir -p "$STAGE"
set_stat "installing" "Unpacking in RAM..."
if ! unpack; then
  set_stat "error" "Unpack failed (corrupt ZIP?)"
  cleanup; exit 1
fi

# accept a flat ZIP (payload.sh at the root) or one sub-folder around it
SRC="$STAGE"
if [ ! -f "$SRC/payload.sh" ]; then
  for _d in "$STAGE"/*; do
    if [ -d "$_d" ] && [ -f "$_d/payload.sh" ]; then SRC="$_d"; break; fi
  done
fi

if [ ! -s "$SRC/payload.sh" ] || [ ! -s "$SRC/ndg_runner.sh" ] || [ ! -d "$SRC/modules" ] || [ ! -d "$SRC/bin" ]; then
  set_stat "error" "Invalid NDG ZIP (payload.sh, ndg_runner.sh, modules or bin missing)"
  cleanup; exit 1
fi
if [ ! -r "$SRC/ndg-build.conf" ]; then
  set_stat "error" "Invalid NDG ZIP (ndg-build.conf missing)"
  cleanup; exit 1
fi

NEWVER=""
while IFS='=' read -r _k _v; do
  case "$_k" in
    NDG_VER|ver) [ -n "$NEWVER" ] || NEWVER=$_v ;;
  esac
done < "$SRC/ndg-build.conf"
if [ -z "$NEWVER" ]; then
  set_stat "error" "Invalid NDG ZIP (no version in ndg-build.conf)"
  cleanup; exit 1
fi

set_stat "installing" "Copying $NEWVER to the USB stick (settings stay)..."
_fail=0
for _item in "$SRC"/*; do
  [ -e "$_item" ] || continue
  _bn=${_item##*/}
  case "$_bn" in ndg-settings.conf|ndg-private.conf) continue ;; esac
  if [ -d "$_item" ]; then
    mkdir -p "$USB_ROOT/$_bn" 2>>"$L" || _fail=1
    cp -rf "$_item/." "$USB_ROOT/$_bn/" 2>>"$L" || _fail=1
  else
    cp -f "$_item" "$USB_ROOT/$_bn" 2>>"$L" || _fail=1
  fi
done
sync
if [ "$_fail" != 0 ]; then
  set_stat "error" "Copy to the USB stick failed (see log)"
  cleanup; exit 1
fi

# refresh the RAM runtime copies exactly like payload.sh lays them out (/tmp/.ndg_rt)
if [ -d /tmp/.ndg_rt ] && [ "$USB_ROOT" != "/tmp/.ndg_rt" ]; then
  for _d in bin modules homescreen-pages payloads; do
    if [ -d "$USB_ROOT/$_d" ]; then
      mkdir -p "/tmp/.ndg_rt/$_d"
      cp -rf "$USB_ROOT/$_d/." "/tmp/.ndg_rt/$_d/" 2>>"$L" || true
    fi
  done
  for _f in payload.sh ndg_runner.sh run_stuff.sh ndg-build.conf ndg-settings.default.conf ndg-support.conf ndg-files.lst; do
    [ -f "$USB_ROOT/$_f" ] && { cp -f "$USB_ROOT/$_f" "/tmp/.ndg_rt/$_f" 2>>"$L" || true; }
  done
fi

# refresh the hub QML / JS / JSON pages in RAM (what payload.sh copies to /tmp/.ndg_hs)
if [ -d /tmp/.ndg_hs ] && [ -d "$USB_ROOT/homescreen-pages" ]; then
  for _f in "$USB_ROOT"/homescreen-pages/Ndg*.qml "$USB_ROOT"/homescreen-pages/*.js "$USB_ROOT"/homescreen-pages/*.json; do
    [ -f "$_f" ] && { cp -f "$_f" /tmp/.ndg_hs/ 2>/dev/null || true; }
  done
fi

cleanup
set_stat "done" "Update to $NEWVER installed on the USB stick (RAM pages and binaries refreshed; full effect at the next plug)"
echo "ota-update: updated $USB_ROOT to $NEWVER" >>"$L"
exit 0