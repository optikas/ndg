# Validation 2026-12-27 — preconditioning on IONIQ 5 (260128, 3D-High)

Car: IONIQ 5 AWD EU, firmware `NE_E.EUR.S5W_L.001.001.260128`. Builds: NDG `develop` `v2026.12.18-1xx`
(before the AA-stall build 158). Logs on the test stick: `logs/<ts>/PRECOND_*.log`, `CANTX_*.log`,
`recordings/can/<ts>/can_all.log` (`0x25D`, `0x2AD`, `0x0C7`, `0x4ED`).

## The car's own setting is the gate

- With **EV settings → Battery conditioning OFF**, `0x25D d5>>6` (`PCMODE`) reads **1** and NDG's translated
  sequence (no mode-enable frame) never heats.
- The SCOURGE-style mode-enable burst (`0x0C7 F0 07 ×3 + E0 07 ×3`) flipped `PCMODE` **1 → 2 in ~0.4 s**
  even with the menu setting OFF; the following start burst (`40 03 ×3 + E0 07 ×3` + `0x4ED …10 A0 00` at 5 Hz)
  heated **5.7 kW after ~67 s** (`0x25D B2*100` = HEATW, `0x2AD` 0x10/0x15). The stop burst dropped it to 0 W
  at once.
- With **PCMODE = 2** the plain **NDG translated path also heats**: `0x227` → `0x0C7 FF 00 00 40 03 00 00 00`
  + dynamic `0x4ED` every ~5.1 s → heater on in ~67 s too (`FF` byte0 is not a blocker; the missing arming is).
- Heating profile: **~5.6–5.7 kW** continuous for ~9 min (`BT_MAX` 6 → 13 °C in ~7 min); on longer runs the BMS
  cycles by itself (~46–49 s on / ~107 s off). The stop burst did not always end it — heat came back ~75 s
  after one stop while PCMODE was still 2; re-check HEATW after stop and resend the stop if it resumes.
- Retry start bursts without a fresh enable burst failed 3× / 2× at BT_MIN 8 °C, while the next run at BT_MIN 7 °C
  heated → warm-battery threshold vs. enable-per-attempt still unresolved (test on a cold battery).

## Navigation cancels manual preconditioning (fixed)

- `0x0C7 FF 00 00 20 00 00 00 00` (status 1 = route active, no station) is a hard cancel. While AA/Maps guidance
  was active NDG's `nav-follow` sent it at start and re-asserted every 30 s: manual start bursts followed 6 s /
  12.7 s later never heated; the identical run without guidance heated in 67 s; starting navigation while
  heating switched the heater off within ~2 s.
- Fix (`ndg_cantx.c`): send/re-assert the route state only while `!pc_on && !ptimer_active()`. A manual timer
  keeps working with Google Maps preconditioning; the Maps relay pauses while the timer holds its pid file and
  takes over (no cancel) when the timer ends or Stop is tapped.

## Google Maps relay (validated) — Waze cannot trigger it

- **Maps**: route to a charger (phone sends destination name + charging-station field, e.g. `200 kW`) →
  `precond-relay: GO ... destination known '<name>' (charger by the phone's charging-station field (200 kW))`
  → `0x227` status 2 / conn 3 + `0x4ED` km/min every ~5 s → **HEATW 0 → 5700 W in ~68 s**
  (`0x2AD` 0x10 → 0x15, PCMODE 2); the relay CANCELs when the route is closed or restarted.
- **Waze**: AA navigation-status `0x8006/0x8007` arrives only on maneuver change (~1/min, identical while
  standing) and carries **no destination name and no charging-station field** → relay stays in
  `hold ... destination known (no name)` and never fires. Use Maps or the manual Start button. Cluster TBT from
  Waze is still fed (`0x115`, `0x123`, `0x49B`), just without a destination name.

## Decided UI for this fork

One **Start** button = NDG countdown path (`0x227/0x558`) on every car. On 3D-High the mode-enable burst is the
opt-in setting `PRECOND_ARM` (default **0** = respect the car's own EV setting; 1 = Force: enable burst, wait
PCMODE=2, 3 s settle, then `0x227`). `PRECOND_SEQ=1` (SCOURGE sequence) stays as a test / rollback setting.
The driver keeps the car's battery-conditioning setting ON.
