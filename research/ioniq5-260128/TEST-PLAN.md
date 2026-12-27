# IONIQ 5 (260128, E-GMP / 3D-High) — what to test next

Goal: confirm which NDG features really work on the IONIQ 5 and which still need work, one change per drive.
Firmware gate: `NE_E.EUR.S5W_L.001.001.260128` (do not update the head unit; 260820 closes the launcher paths).

## Before every drive

- Stick: `ndg-settings.conf` → `DEBUG_TOOLS=1`, `CAN_RECORD=1` (records every CAN frame to `recordings/can/<ts>/`),
  `TRY_UNTESTED=1` only for the `try` items below; `AA_LINK_DIAG=1` (link metrics during wireless Android Auto).
- Car: EV settings → **Battery conditioning ON** (the preconditioning needs it; `PCMODE` 0x25D d5>>6 = 2).
- Cold battery for preconditioning tests: min cell temperature `BT_MIN` ≤ about 8 °C (Dash › Battery shows it);
  SoC > 20 %. A warm battery will not heat (the BMS refuses; not an NDG bug).
- Note the clock time (UTC) of every action; logs use UTC (stick folder names too).
- After the drive: stop, wait 10 s, unplug, bring the stick (or copy `logs/<ts>/` and `recordings/can/<ts>/`).

## Tests

### T1 — Manual preconditioning, single Start button (NDG sequence)
1. Parked, READY, navigation **inactive** on both the head unit and Android Auto.
2. NDG hub → Drive › Preconditioning → **Start** (default plan: 15 min, ultra-fast).
3. Wait **90–120 s**. Expected: battery heater `HEATW` ≈ 5.6–5.7 kW (Dash › Battery / Preconditioning page
   "Battery heater"), `PCST` = Heating, `PCIND` 0x10/0x15; countdown runs; at the end (or Stop) the vendor cancel and
   `HEATW` → 0 within ~2 s.
4. Also do one run **while driving** (gear 5): same expectation (the BMS may cycle the heater on/off ~50 s on / ~110 s off).
5. Log: `PRECOND_<time>.log`, `CANTX_<time>.log`, `recordings/can/<ts>/can_all.log` (0x25D, 0x2AD frames).
Result to write: time from Start to first `HEATW > 0`, kW, whether it ran while driving, cancel worked (y/n).

### T2 — Preconditioning with navigation active (regression of the 2026-12-27 fix)
1. Start Google Maps navigation to a **non-charging** destination (so it shows on the cluster too if
   AA_CLUSTER_TBT=1).
2. While navigating: start manual preconditioning (T1).
3. Expected (after the nav route-state fix): heating starts as in T1 and **stays on** — the `0x0C7 FF 00 00 20`
   route-state frame must not be sent while the manual timer runs.
4. Then stop the manual timer: navigation's own state may cancel the preheat (expected).

### T3 — Arm first: Force (car setting OFF)
1. Car: Battery conditioning **OFF** (`PCMODE` should read 1).
2. Preconditioning → Plan → **Arm first: Force** → Start.
3. Expected: mode-enable burst (`0x0C7 F0 07×3 + E0 07×3`) → `PCMODE` 1→2 in <1 s, then heating as T1.
4. Note whether the car's own EV setting stays off after this (it arms only for this run?).

### T4 — Google Maps preconditioning (relay)
1. Android Auto → Google Maps route to a fast charger (≥50 kW), AA_PRECOND=1 (default).
2. Expected: NDG's relay sends `0x227`/`0x558` (translated `0x0C7`/`0x4ED`) while Maps guides; the Preconditioning
   page shows "Started by Google Maps"; heating starts ~1 min later. Stop on the page ends it for this route.

### T5 — N Sound on IONIQ 5 (`try`: TRY_UNTESTED=1)
1. Drive › N Sound → pick a profile, start; try a few profiles, accelerate and brake, both regen paddles.
2. Expected: the virtual sound follows speed/pedals; the 2026-12-27 decode gives real accelerator (0x036 B5) and brake
   (0x066 B3). Record: profile, whether the sound rises with the pedal and stops on regen/idle.
3. If silent/wrong: note what you hear; check `logs/<ts>/n-sound*` and the `N Sound` page status line.

### T6 — CAN TX test page (`try`: TRY_UNTESTED=1, parked only)
1. Tools › CAN TX test → Prepare (status should say PARKED).
2. Send a few Inster frames and watch the cluster: nav `0x115` (near right 350 m), cluster test `0x4E8` (42.5 km),
   STOP ALL. Expected: frames are translated to 3D-High wire IDs (0x4CC, 0x4E8, 0x640 …) and the cluster shows them.
3. Also one "refused" check: a non-allowlisted ID must be refused with rc 3.

### T7 — Climate page: cabin PTC heater and A/C compressor (`dash`)
1. Parked, READY, climate ON, `CAN_RECORD=1`.
2. Steps (~30–45 s each): A/C **OFF** → A/C **ON** AUTO 22 °C → temperature **MAX** / front **defrost** → climate **OFF**.
   Cold cabin helps the PTC come on (winter morning).
3. Expected today: "Climate X kW" total (0x092) and A/C rpm (0x147 B5|B6<<8) work; **cabin PTC kW** shows `--`
   (the Inster 0x5F5/0x5F6 frames do not exist on E-GMP). This test gives the data to decode the PTC from 0x1B2/0x147.
4. Record the step times; keep the CAN recording.

### T8 — Wireless Android Auto stability (`AA_LINK_DIAG=1`)
1. Drive 20–30 min with music over wireless AA; when the audio stutters, write down the time (h:m).
2. Compare in `logs/<ts>/android-auto.wireless-*/log.txt`: the `LINK` lines (now via `wl sta_info`: signal, rate,
   retries — `iw` prints nothing on this car) and `native.log` `slow ping answer N ms` lines.
3. Expected: LINK numbers show whether stalls are RF/coexistence (rate drops / retries) or phone-side (clean link).

### T9 — SSH on the AA hotspot
1. Stick has `ndg-private.conf` with `SSH_PUBKEY=...`; settings `AA_AP_SSH=1`.
2. While wireless AA is connected: connect a laptop to `opticAA` (PSK in `.ndg_aa_psk`) and
   `ssh -i <key> root@10.10.0.1`. Expected: `S5b SSH UP on 10.10.0.1:22` in the wireless log.

### T10 — USB_LOGGING=0
1. NDG Settings › USB logging OFF → re-plug → after the session `logs/` on the stick has no new folder (settings
   still saved; marker `/tmp/.ndg_nolog_pref`). Turn back ON.

### T11 — Profile page (`try`, TRY_UNTESTED=1)
1. Drive › Profile: read the DAW / speed-limit state; "Apply now" logs the intended USM writes only (they are gated
   off pending maintainer approval). Record the log lines; nothing should change in the car.

### T12 — CarPlay (`try`, only with an iPhone)
1. Phone › CarPlay → CP_WIRELESS_AUTO=1, plug in/reconnect an iPhone. Expected: CarPlay over the same projection
   hotspot; not tried on ECO 3.0 yet. Record whether it connects and whether AA still works afterwards.

### T13 — EV model (`try`)
Blocked: there is no IONIQ 5 (74 kWh) battery/charging-curve variant yet. Skip until data lands in
`modules/ev-model/cars.json`. If tried anyway (AA_EV_MODEL=1 + Try it anyway): record whether Google Maps range/ETA
changes (it should refuse safely without a matching variant).

### T14 — Power widget (`try`)
ECO 3.0 (IONIQ 5/6, EV6) has a different Compass split-screen widget file — not adapted yet. Note only if the
Compass slot is free in some car configuration.

## Writing results

Add `research/ioniq5-260128/VALIDATION-<date>-<topic>.md` with:
- build (`ndg-build.conf` NDG_VER), firmware, date/time (UTC), weather/cabin/battery temps (`BT_MIN`/`BT_MAX`),
- steps done, what was seen (numbers from the logs: `HEATW` kW, timings, frame hex), verdict (worked / failed / partial),
- the log file names (keep `logs/<ts>/` and the CAN recording; do not commit `ndg-private.conf` or keys).

Known issues tracker: see `PORTED-FROM-OTHER-FORKS.md` ("Next") and the PRs #1–#9 for what was already validated on
2026-12-27 (preconditioning 5.6 kW, MG1/MG2 motor power, climate total 0x092, A/C rpm 0x147, wireless AA).
