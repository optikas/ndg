# Validation 2026-12-27 — wireless Android Auto ~79 s stalls: AP on 5 GHz ch149/80 vs 2.4 GHz ch6/20

Car: IONIQ 5 (EU, 3D-High), firmware `NE_E.EUR.S5W_L.001.001.260128`, phone Samsung (One UI 9, latest update).
Carrier of the test: NDG `develop` builds `v2026.12.18-126 … -158`, stick EXT4/FAT32 as usual, `WIFI_DUAL=1` only where noted.

## Symptom

Every ~73–83 s the whole head unit froze for 3–10 s: AA audio stopped, `slow ping answer` lines in
`native.log` (staircases like 7197/6259/5322/4327/3331 ms), `aa_link_stats.csv` tx/rx → 0, the SSH
session froze and loadavg dropped. `wpa.log`: one `AP-ENABLED`, no `AP-DISABLED`, no disconnects.

## Result (logs from the stick, `logs/20261227-*/android-auto.wireless-*/`)

`slow ping answer` count per session vs the AP's real channel (`wl -i wlan0 chanspec`, `WIFI-STATE`):

| session (UTC) | chanspec / note | slow ping answers |
|---|---|---|
| 13:24 – 19:53 (7 sessions) | 149/80 (not logged yet; default config) | 20–31 each |
| 20:02:36 | 149/80 | 9 |
| 20:26:05 | 149/80 | 15 |
| 20:49:00 | 149/80 | 30 |
| 21:18:59 | 149/80 | 14 |
| 21:35:08 | 149/80 at start; dual dragged AP to ch6 at up≈120 s | 5, **all at 21:36:19** (before ch6); 0 after |
| 22:05:27 | 149/80 | 20 |
| 22:16:46 | ch6 (dual) | **0** |
| 22:31:00 | ch6 (dual) | **0** |
| 22:36:08 | 149/80 (dual off) | 14 |
| 22:52:58 | AP start failed (`start_ap1` 5030 MHz bug, PR #31) | — |
| 22:57:11 | ch149, dual joined 22:58:27 → ch6 | 10 (22:58:07 5.9 s on 149; 22:58:29/39 during channel change/reconnect) |
| 23:02:00 | **ch6 standalone (no dual), 23:02:11–23:04** | **1** (470 ms at 23:03:56) |
| 23:04 → | ch6, dual up | 0 |

Every session whose AP really ran on 5 GHz **ch149/80** produced sustained slow pings every ~79 s;
every session whose AP ran on **2.4 GHz ch6/20** (`0x1006`) was clean (the only blips were at the
session start / channel change: phone reconnects, and the dual `wlan1` association scan at 22:58:29/39).

Side observations:
- An **idle** (unassociated) `wlan1` next to the AP (S4b `AA_AP_STA2`) did **not** cure the stalls:
  after a reboot with `WIFI_DUAL=0` the AP stayed on 149/80 and stalls returned, although wlan1 existed.
- The dual's `wlan1` only ever joined via 2.4 GHz (`freq_list=2412…2462`), and because the chip is a
  single radio with two interfaces it **dragged the AP from 149/80 to 6/20** — that (not the dual
  itself) was what the earlier «dual = clean» observations were measuring.
- `PROJ_AP_WIDE=0` logged «width 20 MHz» but on 5 GHz the chanspec stayed **149/80** (not applied);
  on 2.4 GHz the same path gave 6/20 (`0x1006`). So the culprit is either 5 GHz AP mode, or 80 MHz /
  the width handling on 5 GHz — not settled.
- Quality trade-off seen by the driver on ch6/20: AA video «softer, less sharp». `wl sta_info` for the
  phone on ch6/20: HT20/SGI, last tx/rx rate **72.2 Mbps**, RSSI −34 dBm, tx failures 200/63147 (0.3 %),
  ~131 MB rx in 366 s (~2.9 Mbps AA stream) — versus 433 Mbps PHY on 5 GHz/80 MHz.

## Changes that came out of this (all merged into `develop`)

- **#28** `AA_AP_STA2` (S4b): idle `wlan1` (managed, up, no association) next to the AP — tried, kept
  default-on (harmless), **not** the fix.
- **#29** dual link: `WIFI_DUAL=1` no longer auto-joins the home Wi-Fi — `watch` only keeps `wlan1`
  idle (`idle()`), the `Second link` button joins when `wpa_state != COMPLETED`, `down()` leaves the
  interface (never `iw dev wlan1 del` while AA runs).
- **#30** 2.4 GHz hotspot support: `PROJ_AP_CH` accepts 1 / 6 / 11 (`projection-config.sh`,
  `projection-ap.sh`), `radio_width()` → 20 MHz for ch ≤ 14, `wireless.sh` `FREQ=2407+CH*5`.
- **#31** `projection-ap.sh start_ap1()` still computed `freq=5000+ch*5` → ch6 tried 5030 MHz →
  `wpa_supplicant did not report AP-ENABLED within 10 s` → hub «couldn't start». Now the same
  `2407+ch*5` mapping for ch ≤ 14.
- **#32** default `PROJ_AP_CH` = **6** (`MODULES.conf`, `projection-config.sh` fallbacks); Projection
  UI chips now 1/6/11 + 36…161 (two rows), card note shows band + channel.

Test stick settings used for the clean ch6 runs: `PROJ_AP_CH=6`, `PROJ_AP_WIDE=0`, `WIFI_DUAL=0`,
`TRY_UNTESTED=1`, `AA_NET_TUNE=1`, `DEBUG_TOOLS=1`, `AA_AP_SSH=1`, `CAN_RECORD=0`.

## Open / next

1. **80 MHz vs 5 GHz**: try `PROJ_AP_CH=149` + `PROJ_AP_WIDE=1` — with `AA_NET_TUNE=1`,
   `TRY_UNTESTED=1` and `radio_eu` `radio_width()` returns **40** (`radio_pre`: `bw_cap 5g 0x3`,
   `vhtmode 0`) → 40 MHz 5 GHz (~150 Mbps, double of ch6/20). If clean → use 149/40 (better picture
   than ch6/20); if stalls return → 5 GHz AP is the problem on this chip → ch6 stays.
2. Why `PROJ_AP_WIDE=0` does not produce 149/20 on 5 GHz (chanspec stayed 149/80) — fix the width
   application before the 40 MHz test can be trusted (check `wl chanspec` after AP-ENABLED).
3. Image quality on 2.4 GHz: AA video bitrate adapts (72 Mbps PHY) — expected softer picture.
4. Mechanism itself (bcmdhd/LG firmware freeze on 5 GHz AP or 80 MHz, ~79 s period) — not decoded;
   dmesg shows LG `EVENT_LOG_BUF` bursts at stalls (`tag=56`), still undecoded.

## Related

- `research/ioniq5-260128/TEST-PLAN.md` — T1–T14 drive tests.
- Live-debug access used here: AA hotspot SSH (dropbear on 10.10.0.1:22), dual link `wlan1` joined to a
  2.4 GHz guest network at home (`ssh -J pfsense root@192.168.72.10x`; DHCP address changes between
  .104 / .107; `ip route add 192.168.0.0/24 via 192.168.72.1 dev wlan1` for direct SSH).
