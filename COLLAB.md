# Collaborating on `optikas/ndg`

This fork is a shared working copy of the upstream NDG project (its repository and downloads are linked in `README.md`) for two
Hyundai IONIQ 5 (EU, 77.4 kWh, firmware `NE_E.EUR.S5W_L.001.001.260128`, legacy updater) cars:
the fork owner's car and a second car (RWD). Everything upstream ships stays valid here; this
file adds the rules for working together on this fork — both for humans and for their coding
agents.

Read `AGENTS.md`, `CONTRIBUTING.md` and `README.md` in this repo first: they are the upstream
rules and they still apply here.

## 1. Ground rules

- **Never push to `main` or `develop` directly.** Work on a branch, merge with a pull request.
  `main` mirrors upstream's `main`; `develop` is the shared integration branch of this fork
  (it tracks upstream `develop` plus our merged work).
- **One topic per branch / pull request.** Small, reviewable PRs. Do not mix a functional change
  with formatting, docs or an unrelated fix.
- **No binaries, no secrets, no proprietary data in git:** never commit `tooling/bin/`, `out/`,
  `dist/`, `tooling/evidence/` unless upstream already tracks the file; never commit tokens,
  SSH keys, firmware files, vendor binaries or personal data (logs, recordings, destinations,
  VINs, phone names).
- **AI assistance must be disclosed** in every PR and issue (upstream requirement): which tool,
  what it was used for, which parts it influenced, how the result was reviewed and validated.
- **Licence:** this repo is GPL-3.0. `hkg_SCOURGE` (nickles-lee) is AGPL-3.0: never copy their
  code, tests or scripts into this repo. Protocol facts (CAN IDs, payload bytes, timings,
  thresholds observed on a car) can be reimplemented independently — say where the facts came
  from in the PR.
- **Do not force-push `develop` or `main`, and do not rewrite or squash other people's commits.**
  Rebasing your own feature branch is fine.
- **Keep upstream branches untouched:** `feat/auto-apply-profile`, `feat/dual-projection-fast-start`,
  `fix/tbt-cluster-flicker`, `develop`, `main` belong to upstream — do not push to them.
- **Firmware gate:** NDG's in-process patches (Android Auto native helper, etc.) are pinned to
  260128 / 260319 landmarks and refuse on any other build. Do not loosen a landmark check to
  "make it work" on a different firmware — add a new validated fingerprint instead and say so.

## 2. Branch and PR flow

- Branch names: `feat/<topic>`, `fix/<topic>`, `test/<topic>`, `docs/<topic>`,
  `research/<topic>` — e.g. `feat/n-sound-i5-accel`, `fix/hud-distance`, `research/precond-260128`.
- Push the branch to this fork (`origin`), open a PR **into this fork's `develop`**.
  Use the PR template in `.github/pull_request_template.md` (what / why / evidence / untested /
  car-test plan / AI disclosure).
- If a change touches upstream scope (features, compatibility claims, recovery/uninstallation),
  open a second PR from this fork to the upstream `main` branch — or say in the PR why it stays here.
- Keep `develop` up to date with upstream:
  ```sh
  git fetch upstream
  git checkout develop && git pull --ff-only origin develop
  git merge upstream/develop            # or rebase your feature branch on it
  ```
- After a PR is merged, delete the branch; if a test build came out of it, note its version
  string (`ndg-build.conf`: `NDG_VER = git describe`) in the PR and in the validation report.

## 3. Build and test on the host (no car needed)

- Requirements: x86-64 Linux with docker (images: `debian:jessie` for the glibc-2.19 `.so`
  builds, `alpine:3.20` for dropbear/BusyBox/tcpdump, `rust:1-bookworm` for `iap2bt`),
  `gcc`, `libc6-dev`, `busybox`, `python3`. A throwaway Debian LXC works; do not install this on
  a hypervisor host.
- Build everything:
  ```sh
  sh third_party/build-all.sh
  for b in $(python3 -I tooling/builds/ndgbuild.py list); do
      python3 -I tooling/builds/ndgbuild.py assemble "$b" "out/$b"
  done
  python3 -I tooling/builds/ndgbuild.py zips dist
  ```
  `assemble` runs the QML lint, script syntax, module-trace and personal-data checks and prints
  `OK` or the failing check. Do not ship a build without `OK`.
- Tests that must pass before a PR:
  ```sh
  bash tooling/modules/can-tx/test_cantx.sh      # ~254 checks, ~5 min, dry-run
  NO_OCR=1 python3 -I tooling/public/check_public.py
  ```
  plus any module test for the files you touched (`tooling/modules/*/test*.sh`).
  Note: dry-run fixtures must stay fresh (`touch` them in a background loop during long runs),
  otherwise the 2 s CAN freshness interlock refuses with rc 4 — that is a fixture issue, not a
  code issue.
- `build_cantx.sh` rewrites the expected `CANService` sha256 in `tooling/modules/can-tx/...` and
  `precond/_precond.sh`; commit those two small files together with the source change.
- Evidence order (upstream `AGENTS.md`): car result > previously proven artifact > artifact
  inspection/emulation > source analysis > hypothesis. Say which one your claim rests on.

## 4. Car testing protocol (IONIQ 5 EU 260128, ERIS + NDG stick)

The car is rooted with ERIS (legacy updater path). NDG is RAM-only: the NDG stick's `payload.sh`
is what ERIS runs; unplug / reboot = stock again.

- Stick: FAT32, NDG build contents at the stick root (`payload.sh`, `bin/`, `modules/`,
  `homescreen-pages/`, `ndg-settings.conf` …). Keep `logs/` and `ndg-settings.conf` across
  re-copies.
- Settings for test runs (NDG Settings page or `ndg-settings.conf`):
  `TRY_UNTESTED=1`, `TRY_3D_CAN=1`, `DEBUG_TOOLS=1` (needed for CAN recording), and
  `CAN_RECORD=1` only while recording (it writes all frames to the stick).
- Battery preconditioning test (both `precond` sequences):
  - EV settings → **Battery conditioning mode ON** (the BMS refuses otherwise);
  - battery cold enough: `BT_MIN` (min cell temp) below ~21 °C; SoC above 20 %; car in READY;
  - start the timer from the Preconditioning page and **wait at least 90 s** before judging —
    the heater comes on ~60–70 s after the start frame on IONIQ 5;
  - watch `PCST` (0 idle, 1 armed, 2 heating) and `BT_HEATER`/`HEATW` (W) on the page; the
    cluster conditioning icon and `0x2AD` indicator are the second confirmation;
  - predicted from the 260820 car (marcelkantor, v12/v13): manual DC (connector 2) for the full
    15 min heated 4.0–4.8 kW; automatic Maps→charger route also heated (connector 3).
    A negative result within <90 s, with the conditioning mode off, or with SoC/temp gates
    triggered is not evidence of a broken sequence.
- After a test always copy out of the stick: `logs/<time>/` (`PRECOND_*.log`, `CANTX_*.log`,
  `session.log`) and, if recorded, `recordings/can/<time>/`. Keep them out of git.
  `LOG_RAW=1` logs keep raw identifiers (MACs, phone/network names, destinations) — never share
  those publicly; `LOG_RAW=0` logs are scrubbed while written.
- Safety: no CAN transmission while driving except the paths the code already allows while
  moving (preconditioning timer, turn-by-turn relay); do not add new transmissions without an
  explicit owner approval in the PR; never test while parked on a slope or in gear other than P
  for hand tests.
- Report every car run as `research/ioniq5-260128/VALIDATION-<date>-<topic>.md`: car and firmware,
  build version (`NDG_VER`), what was tested, observed result with evidence (log lines, CAN
  frames, kW), and what remains unverified.

## 5. Shared work list

- **Validated on the car (IONIQ 5 260128, 2026-12-27 drive):** preconditioning with one Start button (NDG
  `0x227/0x558` translated; battery heater 5.6–5.7 kW about 67 s after the start, standing and driving; the
  mode-enable burst is `PRECOND_ARM=1` "Arm first: Force", default respects the car's own battery-conditioning
  setting) — PR #8, PR #9; the navigation route-state no longer cancels the manual timer (PR #8); `MG1KW`/`MG2KW`
  motor power split (0x253/0x2D8); total climate power 0x092 and A/C compressor rpm 0x147; wireless AA with the
  hotspot link diagnostics and SSH on the AA hotspot. Background: `research/ioniq5-260128/PORTED-FROM-OTHER-FORKS.md`;
  PRs #1–#9 merged into `develop`.
- **What to test next:** `research/ioniq5-260128/TEST-PLAN.md` — step-by-step tests T1–T14 (preconditioning, nav
  regression, Force arm, Maps relay, N Sound, CAN TX test page, climate PTC recording, AA stability, SSH, USB_LOGGING,
  profile, CarPlay, EV model, power widget) with expected results and how to write them up
  (`research/ioniq5-260128/VALIDATION-<date>-<topic>.md`). Pick a test, run it, open a PR with the report + any fix.
- **Known gaps / wanted:** cabin PTC heater kW decode (needs the T7 controlled recording; 0x1B2/0x147); EV model data
  for the IONIQ 5 74 kWh; HUD distance fixes against `AA_TBT_HUD_LIST`; faster AA startup (`arvkmr`); ECO 3.0 power
  widget. On E-GMP these are `try` (need `TRY_UNTESTED=1`): N Sound, CarPlay, CAN TX test page, profile, power widget.
- Pick a task: open an issue (or comment on an existing one), say which branch you take, keep it to one PR.

## 6. Instructions for an agent joining this fork

1. Read `AGENTS.md`, `CONTRIBUTING.md`, this file. Clone:
   ```sh
   git clone https://github.com/optikas/ndg.git && cd ndg
   git remote add upstream <upstream-repository-url>
   git fetch upstream && git checkout develop && git pull --ff-only origin develop
   ```
2. Create your branch from `develop` (`feat/…`). Do not touch `main`, upstream branches, or
   other people's branches.
3. Before editing, inspect the whole flow you are about to change (README, module README,
   `tooling/PATCHES.md` / `FIELDS.md` / `tooling/docs/`); state in the PR which evidence type
   your claim rests on (source inspection, host test, artifact, emulation, car test).
4. Build and test on the host (section 3). Paste the test tail into the PR
   (`N passed, 0 failed`) and the `ndgbuild.py assemble` result.
5. Open a PR into this fork's `develop` using the PR template; fill the AI disclosure.
6. If a car run is needed: ask the car owner for a stick build (`ndg-build.conf` version string)
   and for the log copy; write a `research/ioniq5-260128/VALIDATION-*.md` from the logs you got.
   Do not claim car validation you did not receive.
7. Never commit logs, recordings, tokens, keys or binaries. Never copy AGPL code from SCOURGE.
8. When done: PR merged → delete branch; unresolved questions go into the PR or a follow-up
   issue, not into code comments as TODOs.
