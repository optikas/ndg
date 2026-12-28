#!/bin/sh
# Host test for the webui module (no car needed): compiles ndg_web into a temp folder, runs --self-test, starts the
# server on 127.0.0.1 with a private state dir and exercises /, /api/all, token checks, /api/tap, /api/set and
# /api/upload (good sha256 accepted, wrong sha256 rejected) plus a prompt SIGTERM shutdown.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d /tmp/ndg_web_test.XXXXXX)
BIN="$T/ndg_web"
SPID=""
cleanup() { [ -n "$SPID" ] && kill "$SPID" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT

if ! gcc -O2 -Wall -Wextra -static -s -o "$BIN" "$HERE/ndg_web.c" 2>/dev/null; then
  gcc -O2 -Wall -Wextra -o "$BIN" "$HERE/ndg_web.c"
fi
"$BIN" --self-test

STATE="$T/state"; mkdir -p "$STATE/.ndg_tap/aa"
TOKEN=testtoken0123456789abcd
printf '%s\n' "$TOKEN" > "$T/.ndg_web.token"
SETTINGS="$T/.ndg_settings.conf"
printf 'CHECK=0\nFLAG=1\nBIG=240\n' > "$SETTINGS"
for f in CHECK_0 CHECK_1 FLAG_0 FLAG_1 BIG_120 BIG_240; do printf 'p\n' > "$STATE/.ndg_tap/aa/$f"; done
for f in core.settings-apply android-auto.wireless-start android-auto.wireless-stop android-auto.wireless-restart webui.ota-update; do
  printf 'tap\n' > "$STATE/.ndg_tap/$f"
done
printf '{"build":"ndg","name":"NDG","ver":"v2026.12.18-158-gd9d30b1","built":"2026-12-28-00:00","car":"NE","inster":0}\n' > "$STATE/.ndg_build.json"
printf 'PHONE CONNECTED\n' > "$STATE/.ndg_aa_status"
printf 'wireless 100 200 connected 100\n' > "$STATE/.ndg_aa_session"
printf 'name=TestPhone\nmac=02:00:00:00:00:01\n' > "$STATE/.ndg_web_phone"
OTA_STUB="$T/ota-stub.sh"
cat > "$OTA_STUB" <<EOF
#!/bin/sh
echo ran > "$T/ota-ran"
printf '{"state":"done","msg":"stub done"}\n' > "$STATE/.ndg_ota_status.json"
EOF

PORT=$((18080 + ($$ % 500)))
"$BIN" "$PORT" --bind 127.0.0.1 --state-dir "$STATE" --token-file "$T/.ndg_web.token" \
  --settings "$SETTINGS" --ota-script "$OTA_STUB" >"$T/server.log" 2>&1 &
SPID=$!
i=0
while [ "$i" -lt 50 ]; do
  curl -fsS "http://127.0.0.1:$PORT/api/all" >/dev/null 2>&1 && break
  sleep 0.1; i=$((i + 1))
done
curl -fsS "http://127.0.0.1:$PORT/api/all" >/dev/null || { echo "FAIL: server did not start"; cat "$T/server.log"; exit 1; }

# 1. page with token + /api/all shape
curl -fsS "http://127.0.0.1:$PORT/" > "$T/page.html"
grep -q "var TOKEN=\"$TOKEN\";" "$T/page.html" || { echo "FAIL: token not injected in page"; exit 1; }
grep -q "%%TOKEN%%" "$T/page.html" && { echo "FAIL: placeholder left in page"; exit 1; }
grep -q "Check for updates" "$T/page.html" || { echo "FAIL: page missing update button"; exit 1; }
curl -fsS "http://127.0.0.1:$PORT/api/all" > "$T/all.json"
python3 - "$T/all.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
assert d["ver"] == "v2026.12.18-158-gd9d30b1", d.get("ver")
assert d["car"] == "NE", d.get("car")
assert d["settings"]["CHECK"] == 0 and d["settings"]["FLAG"] == 1 and d["settings"]["BIG"] == 240, d["settings"]
assert d["choices"]["CHECK"] == [0, 1], d["choices"]
assert d["aa"]["status"] == "PHONE CONNECTED", d["aa"]
assert d["aa"]["session"].startswith("wireless"), d["aa"]
assert d["phone"]["name"] == "TestPhone" and d["phone"]["mac"] == "02:00:00:00:00:01", d["phone"]
assert "android-auto.wireless-start" in d["taps"], d["taps"]
print("  /api/all OK")
PY

# 2. POST without / with wrong token -> 403
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST "http://127.0.0.1:$PORT/api/tap?id=android-auto.wireless-start")
[ "$CODE" = 403 ] || { echo "FAIL: POST without token -> $CODE"; exit 1; }
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST -H "X-NDG-Token: wrongtoken" "http://127.0.0.1:$PORT/api/set?k=CHECK&v=1")
[ "$CODE" = 403 ] || { echo "FAIL: POST wrong token -> $CODE"; exit 1; }
echo "  token checks OK"

# 3. /api/tap whitelist
curl -fsS -X POST -H "X-NDG-Token: $TOKEN" "http://127.0.0.1:$PORT/api/tap?id=android-auto.wireless-start" > "$T/out"
grep -q '"ok":1' "$T/out" || { echo "FAIL: valid tap"; exit 1; }
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST -H "X-NDG-Token: $TOKEN" "http://127.0.0.1:$PORT/api/tap?id=evil.tap")
[ "$CODE" = 400 ] || { echo "FAIL: non-whitelisted tap -> $CODE"; exit 1; }
echo "  /api/tap OK"

# 4. /api/set uses only existing choice files
curl -fsS -X POST -H "X-NDG-Token: $TOKEN" "http://127.0.0.1:$PORT/api/set?k=CHECK&v=1" > "$T/out"
grep -q '"ok":1' "$T/out" || { echo "FAIL: valid set"; exit 1; }
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST -H "X-NDG-Token: $TOKEN" "http://127.0.0.1:$PORT/api/set?k=CHECK&v=2")
[ "$CODE" = 400 ] || { echo "FAIL: set without choice file -> $CODE"; exit 1; }
[ ! -e "$STATE/.ndg_tap/aa/CHECK_2" ] || { echo "FAIL: choice file was created"; exit 1; }
echo "  /api/set OK"

# 5. upload: >8 KB body with ZIP magic, bad sha256 rejected then good sha256 accepted
ZIP="$T/upload.zip"
printf 'PK\003\004' > "$ZIP"
dd if=/dev/zero bs=1 count=9000 2>/dev/null >> "$ZIP"
GOOD=$(sha256sum "$ZIP" | cut -c1-64)
BAD=0000000000000000000000000000000000000000000000000000000000000000
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST -H "X-NDG-Token: $TOKEN" -H 'Content-Type: application/zip' \
  --data-binary @"$ZIP" "http://127.0.0.1:$PORT/api/upload?sha256=$BAD")
[ "$CODE" = 400 ] || { echo "FAIL: wrong sha256 -> $CODE"; exit 1; }
grep -q 'sha256 mismatch' "$T/out" || { echo "FAIL: wrong sha256 response"; exit 1; }
[ ! -e "$STATE/.ndg_ota.zip" ] || { echo "FAIL: zip kept after sha mismatch"; exit 1; }
CODE=$(curl -s -o "$T/out" -w '%{http_code}' -X POST -H "X-NDG-Token: $TOKEN" -H 'Content-Type: application/zip' \
  --data-binary @"$ZIP" "http://127.0.0.1:$PORT/api/upload?sha256=$GOOD")
[ "$CODE" = 200 ] || { echo "FAIL: good upload -> $CODE: $(cat "$T/out")"; exit 1; }
SIZE=$(wc -c < "$ZIP")
python3 - "$T/out" "$SIZE" "$GOOD" <<'PY'
import json, sys
j = json.load(open(sys.argv[1], encoding="utf-8"))
assert j["ok"] == 1 and j["bytes"] == int(sys.argv[2]) and j["sha256"] == sys.argv[3], j
print("  /api/upload OK")
PY
i=0
while [ ! -f "$T/ota-ran" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -f "$T/ota-ran" ] || { echo "FAIL: ota script was not spawned"; exit 1; }
grep -q '"state":"done"' "$STATE/.ndg_ota_status.json" || { echo "FAIL: ota status not updated by stub"; exit 1; }

# 6. SIGTERM stops promptly (poll timeout 500 ms)
T0=$(date +%s)
kill -TERM "$SPID"
i=0
while [ -d "/proc/$SPID" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i + 1)); done
if [ -d "/proc/$SPID" ]; then echo "FAIL: server still running after SIGTERM"; exit 1; fi
T1=$(date +%s)
SPID=""
echo "  SIGTERM OK (${i} x 50 ms, ${T0}-${T1}s)"
echo "PASS: webui host test"