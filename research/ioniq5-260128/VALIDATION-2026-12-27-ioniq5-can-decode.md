# Validation 2026-12-27 — IONIQ 5 (260128, E-GMP / 3D-High) CAN decode baseline

Car: IONIQ 5 AWD EU (77.4 kWh label), firmware `NE_E.EUR.S5W_L.001.001.260128`, NDG `develop` builds
`v2026.12.18-1xx`. Source: `CAN_RECORD=1` recordings (`recordings/can/<ts>/can_all.log`) with
`DEBUG_TOOLS=1`; offline checks with `tooling` / `scripts/ndg_canlog_stats.py`.

## Buses

- Both buses are live on this car: **can0 ~10 fps** (121 IDs, slow), **can1 ~90 fps** (222 IDs, fast, 11-bit IDs),
  **can2 — nothing**.
- Family detection: 3D-High marker IDs (2FC, 257, 1B2, 147, …) → fam=2, so the `NEED(fam == 2)` decode block is
  reached. «Fast CAN data not detected» on the hub is **expected**: the Inster's fast `can1` frames (`can1:5F6`,
  `can1:202`, …) do not exist on an E-GMP car. Climate/battery frames (092/147/1B2/257/2FC) are on can1.

## Verified working on this car

| Signal | Frame | Formula / value | Notes |
|---|---|---|---|
| Whole-climate power `DATCW` | `0x092` (can1) | `((B5 & 0x3F) * 16 + (B4 >> 4)) * 20` W | 0 W climate off, 560–900 W steady winter, ~3980 W peak (compressor max), 20 W steps |
| 12 V DC-DC `LDCW` | `0x257` (can0+can1) | `B3 * 10` W | 0–490 W, on-change frames |
| SoC / battery temps | `0x2FC` (can1) | SoC `B7 * 0.5` (reject >200), `BT_MIN = B2` signed °C, `BT_MAX = B3` °C | winter BT_MIN 5–6 °C; BT_MAX 6→13 °C in 7 min of heating |
| Motor power MG1 | `0x253` (can0 + can1, same value) | 10-bit signed kW: `v = B5 + (B6 & 3) * 256`, `>511 → −1024`, `0x1FF` = invalid | range −64…+103 kW (regen negative); by size = rear 155 kW motor |
| Motor power MG2 | `0x2D8` (can0 only) | same formula | range −26…+40 kW; by size = front 70 kW motor |
| Speed | `0x1AC` (km/h) and `0x1AB` `CLU_DisSpdVal` = `(B6 + ((B7&3)<<2)) * 0.5` km/h | — | 3D-High only for 0x1AB |

- `MG1KW` / `MG2KW` keys are set in the 0x253 / 0x2D8 cases (after `s10`); `KW` stays the sum; the Battery
  page's Drive header appends `MG1 x kW  MG2 y kW`. Front/rear labelling is not on the bus — by motor size only.
- **Motor RPM is not broadcast** (a scan of all ID/16-bit fields vs speed finds only speed signals; vendor
  3D-High DB has none). Estimate from speed (~76 rpm per km/h on 19" wheels) and say it is estimated.
- **EV model**: `AA_EV_CAP_WH=77400` with usable `capacity_wh` 73000, nominal 77400, SoH 98.3 % (`0x057`);
  winter consumption seen 22.9 kWh/100 km. Maps range/ETA follows the 77.4 kWh profile.

## Wrong formula for this car / still undecoded

- **`0x147` (can1, 20 ms, I-can DATC)**: 3D-High `ACW = ((B4 & 3) * 256 + B3) * 20` always yields 0
  (B3 = 0; B4 0x80/0x40 is a flag). The frame really carries **`B5 | B6 << 8`** (16-bit LE) which behaves like
  **A/C compressor rpm**: ramps 572 → 782 → … when climate turns on, r = 0.85 vs `0x092`, 0–2678 in a drive
  (same magnitude as the Inster `AC_RPM` 800–2190 rpm). Use it as `AC_RPM` (`src 3DH:147`) rather than a kW formula.
- **`0x1B2` cabin PTC heater**: vendor formula `((B0 >> 6) + B1 * 4) * 10` W → 0 (B0 = 0x23, B1 = 0); frames are
  on-change and sparse; B4/B6/B7 drift slowly (temps/setpoints). No PTC kW source found on the bus; the PTC
  probably never ran in winter drives (heat pump did the heating).
- **Climate page shows 0 kW for A/C and PTC** because it reads Inster frames (`0x5F5` / `0x5F6`: ACW, AC_RPM,
  PTCW) that E-GMP never sends. On 3D-High it should use `DATCW` (0x092 kW) and `AC_RPM` (0x147 rpm); PTC
  stays «--» until a source exists.
- `0x382` (BATW/BT_CHILLW) and `0x135` are absent from every capture; 2D-family climate frames
  (`0x56A/56B/427/57E/56F`) are never broadcast on E-GMP.

## Preconditioning/battery-thermal frames

- `0x25D` (HEATW = B2·100 W, `PCMODE` = B5>>6) and `0x2AD` (`PCIND` = (B1>>4)&3; 00 off, 01 idle, 05 preparing,
  10 heating, 15 active) are broadcast **on change** on can1 — a preconditioning run produced 83 and 17 frames
  (`PCMODE` 1→2, HEATW 0→5700 W, PCIND 00→10→15→00→01). A parked capture without conditioning has none.
  See `VALIDATION-2026-12-27-precond.md` for the preconditioning protocol results.

## Next (not done)

- Climate page on 3D-High: switch to `DATCW` (0x092) + `AC_RPM` (0x147) instead of Inster frames; PTC «--».
- PTC power needs a controlled recording (A/C off → on → defrost → off, `CAN_RECORD=1`) before any formula.
- Front/rear labelling of MG1/MG2 needs a Sport/AWD capture.
