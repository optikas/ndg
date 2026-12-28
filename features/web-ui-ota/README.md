# Phone web interface + OTA update (`webui` module)

**Status: 🧪 new; host-tested, not yet run on the car.** Developer tool (`debug = 1`): the Tweaks › System card and the
hotspot startup need Developer tools on (`DEBUG_TOOLS=1`); `WEB_UI` defaults to 0.

## What it is

`bin/ndg_web` (static x86-64, source `tooling/modules/webui/ndg_web.c`) is a one-thread HTTP/1.1 server that serves a
small self-contained mobile page (inline CSS/JS, no external assets) on the wireless Android Auto hotspot:

- **Installed build** version / build id / build time / car type (from `/tmp/.ndg_build.json`, falling back to
  `<stick>/ndg-build.conf`).
- **Android Auto** status (`/tmp/.ndg_aa_status`, `/tmp/.ndg_aa_session`) and Start / Stop / Restart buttons.
- **Update check** entirely in the phone browser: `GET https://api.github.com/repos/optikas/ndg/releases?per_page=20`,
  picks the `develop-latest` prerelease, reads its first body line `ver=<git describe>` and compares commit count + hash
  with the installed version (no commit count = older). Shows the changelog (release body).
- **Download & install**: fetches the release asset (`NDG-<ver>.zip`) as a blob and uploads it to `/api/upload` with the
  asset's `digest` as `sha256=`; falls back to a plain download link + manual file picker when the GitHub asset CDN
  refuses cross-origin fetches.
- **Manual ZIP upload** and live OTA state (`/tmp/.ndg_ota_status.json`: installing / done / error).
- **Small settings** (keys present in `/tmp/.ndg_settings.conf` that have ≤4 pre-seeded choice files): toggle for 0/1,
  segmented pills for 2–4 values, applied through `/api/set` (an existing `/tmp/.ndg_tap/aa/<KEY>_<VAL>` choice file is
  read + atime-bumped, then `core.settings-apply` is tapped).

## Security / server behaviour

- Binds **10.10.0.1 only** (default port 8080); `--bind` exists for host tests. `web-ui.sh` adds iptables ACCEPT rules for
  `:8080` (and an optional `:80` redirect) on `wlan0` only from `10.10.0.0/24`, and removes them on stop.
- Per-boot random 24-char token in `/tmp/.ndg_web.token`, injected into the page placeholder `%%TOKEN%%`. Every POST
  endpoint requires `X-NDG-Token` (constant per-boot secret; missing/wrong → 403).
- Tap whitelist: `android-auto.wireless-start`, `android-auto.wireless-stop`, `android-auto.wireless-restart`,
  `core.settings-apply`, `webui.ota-update`. Only existing choice files can be set; the server never creates them.
- `/api/upload`: `Content-Length` required, 8 KB–16 MB, streamed in an 8 KB buffer, ZIP magic `PK\x03\x04` checked and
  SHA-256 computed in-process (no external libs; `--self-test` covers known vectors). Wrong `sha256=` → 400 and the
  temporary ZIP is deleted. A valid upload writes `/tmp/.ndg_ota.zip`, sets status `installing`, spawns
  `/bin/sh <ota-update.sh>` and returns `{"ok":1,"bytes":N,"sha256":"..."}`.
- `SIGTERM`/`SIGINT` use `sigaction` without `SA_RESTART` and the accept loop uses `poll()` with a 500 ms timeout, so
  `web-ui.sh off` stops it promptly.

## OTA script (`modules/webui/ota-update.sh`)

Unpacks `/tmp/.ndg_ota.zip` in RAM (`/tmp/.ndg_ota_stage`), accepts the flat NDG ZIP layout (as produced by
`ndgbuild.py zips`: `payload.sh`, `ndg_runner.sh`, `modules/`, `bin/`, `homescreen-pages/`, …) or a single sub-folder,
validates those paths plus `ndg-build.conf` (`NDG_VER=`), refuses an unwritable stick folder, copies every root entry
except `ndg-settings.conf` and `ndg-private.conf` onto the stick, syncs, refreshes the RAM runtime `/tmp/.ndg_rt` and
the hub pages in `/tmp/.ndg_hs`, writes the final status JSON and removes the ZIP/stage.

## Build / test

- `bash tooling/modules/webui/build_ndg_web.sh` builds `tooling/bin/ndg_web` (static, `gcc -O2 -Wall -Wextra -static -s`)
  and runs `--self-test`; `third_party/build-all.sh` calls it (no binary is committed).
- `sh tooling/modules/webui/test_web.sh` compiles to a temp dir, runs `--self-test`, starts the server on 127.0.0.1 with a
  private state dir and checks `/`, `/api/all`, token 403s, tap whitelist, `/api/set`, upload (good/bad sha256), OTA stub
  spawn and SIGTERM exit — no car needed.

## CI prerelease

`.github/workflows/build.yml` keeps the existing main/tag release path untouched and, on pushes to `develop`, deletes and
recreates the rolling prerelease tag `develop-latest` (cleanup first so old versioned zips do not accumulate), attaching
`dist/*.zip` and a generated `latest.json` (`ver`, `sha`, `built`, `zips[{name,sha256}]`) with a release body whose first
line is `ver=<git describe>` followed by the last 20 commit subjects. The page reads that body and those assets.
