# Ports from other NDG forks — IONIQ 5 (260128, E-GMP / 3D-High)

Everything below is merged into `optikas/ndg:develop`. The fork survey that found these items lives in the PR
descriptions and in the history of this file; the short version is here so the next person (or agent) knows where
each change came from and what it rests on.

## Merged in this fork

| Item | Source | PR / merge | What was ported and how it was adapted | Evidence on our side |
|---|---|---|---|---|
| Preconditioning: two Start buttons — NDG `0x227/0x558` sequence and SCOURGE-style `0x0C7/0x4ED` sequence | own work (protocol facts from `hkg_SCOURGE` `packages/battery`, AGPL — reimplemented, not copied) | PR #1 (merged `aa26051`) | `PRECOND_SEQ` setting, two buttons in `NdgPrecond.qml`, request file 5th field `seq`, `tx3g()` direct-wire sender + `pt_scourge()` in `ndg_cantx.c`; same PC lock, pid file and Maps-relay handoff | host tests only (4 new dry-run checks); **not yet run on a car** |
| 3D-High pedals for N Sound: accelerator `0x036 B5`, brake `0x066 B3` | `beckershoff/ndg` `e6e94ba` | PR #2 (merged `1880970`) | applied on top of develop (0x200/0x394 stay Inster-only via the `NEED(fam == ...)` macros; accel scaled to the Inster fast-feed range) | source + host tests; drove data from beckershoff's 20261218 IONIQ 5 recording |
| `PCST` from heater power / `0x2AD` indicator instead of `0x25D d5>>6`; raw `PCMODE` key | `beckershoff/ndg` `886c0da` (adapted) | PR #2, follow-up PR #3 (merged `8cd9682`) | `0x25D d5>>6` is 2 the whole time on an IONIQ 5 → PCST no longer uses it there; the "armed" bit is kept for the EV6 only (`car_ev6()`); new raw key `PCMODE` (d5>>6) so the SCOURGE mode-enable burst still has the real mode; `FIELDS.md` updated | host tests (`test_canrx.sh` 22/0); beckershoff's two IONIQ 5 recordings |
| `USB_LOGGING` switch — RAM-only logging (zero log files written to the stick) | `UltraHQ/ndg-i30crdi` `d71ed5e` (adapted) | PR #2 (merged `1880970`) | adapted to the current `payload.sh` (`_usblog`/`LOGBASE`, 5 s sync loop off, CAN recording off, syslog capture off), `_common.sh`, `settings-apply.sh` marker `/tmp/.ndg_nolog_pref`; new NDG Settings card `NdgSet_Logging.qml` (slot 9) | host syntax + `assemble` QML lint; not tried on a car |
| `COLLAB.md` without the upstream owner string | own fix | PR #2 | `tooling/public/check_public.py` forbids the owner name in every repo file except the README links; the first version failed the check | `NO_OCR=1 python3 -I tooling/public/check_public.py` → OK |

## Surveyed but not ported (and why)

| Item | Source | Why not here |
|---|---|---|
| HUD distance in Maps steps, no `0x63E` for turns ≥ 1 km, HUD reroute frame | `beckershoff/ndg` `cfa0df0`, `3123616` | upstream reimplemented the 3D-High HUD path differently (`AA_TBT_HUD_LIST`, Oldcustard's shape); a straight cherry-pick conflicts — revisit with beckershoff against the new code |
| AA wireless DLT capture / link logging / `live_can.py` | `beckershoff/ndg` `dd8415a`, `4aae48b`, `652c58f` | debugging aids, not needed for the current work |
| Payload plug-lock race fix + already-up guard | `beckershoff/ndg` `e1c3be`, `3016d6f` | upstream develop already has its own `NDG_PLUGLOCK` |
| Startup-confirm retry / longer fallback window | `UltraHQ/ndg-i30crdi` `26b51a6` | upstream `startup-confirm/arm.sh` was rewritten (QML overlay only) — patch does not apply |
| N Sound MP3 sample renders | `beckershoff/ndg` `fa48954` | binaries; this repo does not commit media |
| Faster AA startup overlap, USB Wi-Fi driver selection (EV6) | `arvkmr/ndg` | EV6-specific and large; only a candidate for later |
| i30 CRDi build, OBD/UDS, N-Mode, OSD | `UltraHQ/ndg-i30crdi` | different car; only `USB_LOGGING` (above) was portable |

## Field validation elsewhere that informs our runs

`marcelkantor/ndg` (`feat/ioniq5-eu-260820-ev`, IONIQ 5 EU RWD **260820** — different firmware, same NDG code paths) recorded on a car:
manual DC preconditioning with NDG's own translated sequence (`0x227 status 2 / connector 2` → `0x0C7 40 03`) heated the
battery **4.0–4.8 kW ~66 s after the start**, with the car's "battery conditioning mode" ON; the automatic Maps→charger
relay also heated (connector 3, 4.5 kW, off 0.44 s after the route cancel). Earlier negative runs there were conditions
and timing, not the sequence. So on a 260128 car: turn the conditioning mode ON, battery cold (min cell temp below
~21 °C), SoC above 20 %, wait at least 90 s before judging.

## Next

1. Cold-battery car run on 260128: both preconditioning buttons (NDG and SCOURGE), logs `PRECOND_*.log` →
   `research/ioniq5-260128/VALIDATION-<date>-precond.md`.
2. N Sound with the new pedal/brake decoding.
3. `USB_LOGGING=0` check (no files under `logs/` after a plug, settings still saved).
