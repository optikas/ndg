# Validation 2026-12-27 — wireless AA diagnostics plumbing on IONIQ 5 260128 (SSH, dual link, link stats)

Companion to `VALIDATION-2026-12-27-aa-stalls-2g4.md`. Builds `v2026.12.18-126 … -158`, stick settings
`DEBUG_TOOLS=1`, `TRY_UNTESTED=1`, `AA_AP_SSH=1`, `AA_LINK_DIAG=1`, `AA_LINK_FIX=1`, `AA_NET_TUNE=1`.

## SSH on the AA hotspot (10.10.0.1:22) — works

- `S5b SSH UP on 10.10.0.1:22` in the wireless log; PuTTY / OpenSSH with the stick's `SSH_PUBKEY`
  (`ndg-private.conf`) gets `root@prm-gen-5:~#`. Also `SSH_PUBKEY2` (phone Termux key) since #19.
- Three bugs had to be fixed first: (1) `wireless.sh` reset `APS=0` after starting dropbear (#15);
  (2) dropbear foreground flag, cosmetic (#17); (3) **root's shell on the car is `/usr/sbin/nologin`** and
  `/etc/shells` lists only that → dropbear «no such user» / «invalid shell». S5b now picks a real sh
  (`/bin/sh`), rewrites `/tmp/passwd` with a **pure ash read loop — the car's awk dies with glibc
  `free(): invalid pointer`, toybox sed ignores intervals** (#26), and binds `/etc/shells` (RAM-only).
- ICMP from the hotspot subnet was blocked by the AP firewall (`-P INPUT DROP`, only :5288/:22/:67) — an
  ICMP accept was added (#25); before that `ping 10.10.0.1` said nothing.
- **Termux on the phone cannot reach 10.10.0.1** (Android routes app sockets via the cellular default; the
  internet-less hotspot is not a default network; `ping -I wlan0` is denied). Phone→HU SSH is not a usable
  relay — a laptop on the hotspot or the stick logs instead.
- Status: `/tmp/.ndg_aa_ssh.status` drives a `RUNNING: dropbear on 10.10.0.1:22 up HH:MM:SS` label on the
  Projection / AA cards (#20).

## Dual link (`WIFI_DUAL`) — home-Wi-Fi second client for SSH while AA runs

- `wlan1` (managed) associates to `Busiai-Guest` (2.4 GHz guest; `freq_list=2412…2462`); the association
  needs `wl scansuppress 0` around it (otherwise `escan error -26`, `wpa_state=DISCONNECTED`, 5 retries) (#27).
- DHCP lease from pfSense: `192.168.72.104/.107` (address changes); the unit keeps its default route on the
  car modem (`rmnet_usb0`), so use `ssh -J pfsense root@192.168.72.10x` or add
  `ip route add 192.168.0.0/24 via 192.168.72.1 dev wlan1` (RAM-only).
- Because the chip is a single radio with two interfaces, the wlan1 association **drags the AP onto 2.4 GHz
  ch6/20** — see the stall validation (that, not the dual, cured the stalls).
- Since #29 `WIFI_DUAL=1` only keeps `wlan1` **idle** (no auto-join); the **Second link** button joins
  (when `wpa_state != COMPLETED`) or disconnects; `down()` leaves the interface (never `iw dev wlan1 del`
  while AA runs). A manual `Second link` press while piloting AA justified `WIFI_DUAL=0` on the test stick.
- While the AA hotspot is owned, the head unit's normal Wi-Fi client is off; the Wi-Fi switch `home` stops
  wireless AA outright.

## Link diagnostics on the stick (all present in logs)

- **`native.log`** (from the injected `ndg_aa_native.so`): `link fix: slow ping answer N ms tolerated` and
  `ping answer N ms over 250 ms` (`AA_PING_LOG_MS=250`; rate-limited after 120), `AA_AUDIO_WINDOW=32`
  (absorbs 250–600 ms spikes), `S2/S3/S4/S5b` step marks, fingerprints.
- **`aa_link_stats.csv`** on the stick + `/tmp/.ndg_aa_link.now`: 1 s sampler (rssi, tx, fail, rx, load) flushed
  every 60 s; the AA page shows the live line `-35 dBm · tx … · fail … · rx … · load …`. Sampler PID bug fixed
  in #18 (`$$` in a subshell).
- **AP diagnostics** (#23): S5b snapshot (`wl scansuppress / chanim_mode / chanspec / country / mpc`,
  `/tmp/passwd` root shell, `/etc/shells`, procs, units), per-minute `WIFI-STATE ss= cm= … ch=…` line,
  `WPA-AP-EVENT` with 30-line `wpa.log` + 25-line `dmesg` tails when AP-ENABLED / AP-DISABLED counters change,
  `wpa.log` / `dhcp.log` copies per minute, `LINK ss=… cm=…` every 10 s.
- `iwinfo`-style tools are absent; `iw dev wlan0 info` prints no channel on this car — use `wl -i wlan0
  chanspec` (the status card's `hotspot … 149` from `/run/ndg_projection_ap/channel` is stale after a live
  channel change — chanspec is the truth).
- `scp` to the unit fails (no sftp-server): pipe files via `ssh … 'cat > /tmp/x' < local`; background probes
  with `setsid`.

## Notes

- `/tmp/.ndg_dual.log`, `/run/ndg_aa/native.log`, `/tmp/.ndg_aa_stats.csv`, `/tmp/.ndg_aa_link.now`,
  `/tmp/.ndg_aa_ssh.status` are the live files; copies land under `logs/<ts>/` on the stick.
- `WIFI_DUAL=1` link up on 5 GHz AP-channel cars: dual = only idle since #29; the AA AP channel is set by
  `PROJ_AP_CH` (default 6 since #32).
