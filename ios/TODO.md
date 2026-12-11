# MiniMeter plan

MiniMeter is a diagnostics, live-data and (later) coding app for one car: a 2011 MINI Cooper S **R56** (N18 engine, DME `MVD1722` at 0x12, D-CAN). It talks to the car through a Bluetooth LE adapter (vLinker MC+, STN1151). The design is Mini-first: screens are built for this car and then generalised, not the other way round.

## Where it stands (2026-10-10)

Working on the real car through the real adapter: connect, adapter init, ISO-TP, group resolution, fault read, info-memory read, whole-vehicle scan (about 18 ECUs found), quick scan, auto-reconnect after a link drop, named ECU sets, German-to-English translation, timestamped trace file (`Documents/trace-latest.txt`).

Verified against telegrams captured on the car (tests in `MiniMeterCheck`, `R56Tests.swift`, recording `Golden/r56_doc.sim`; they need the licensed R56 ECU files, so they skip when those are missing): engine info memory 11610 / 11352, body-module fault 43200, live block (687 rpm, intake cam -25.61, exhaust cam +5.18, coolant 98.25, intake air 30, torque -6). The same telegrams give identical output in an independent reference interpreter.

## The Mini screens (build order: dashboard, faults, service, coding)

### 1. Dashboard (driving)
Large, glanceable, landscape friendly, screen stays awake. Signals come from the engine ECU's own measurement table (`MESSWERTETAB` in `MVD1722`), decoded by the ECU file, so no hand-made formulas:
- oil temperature (0x4402), coolant (0x4300), intake air (0x4200), ambient (0x4204)
- boost / manifold pressure (0x4205, 0x4202), ambient pressure (0x4201), mass air flow (0x4203)
- engine speed, torque, battery voltage (live block `22 40 00`), VANOS intake/exhaust angles and Valvetronic angle
- vehicle speed (from the cluster or DSC), fuel use since service (0x4403)

Work items:
- [x] Find the job and argument form that reads arbitrary table signals in one request (`STATUS_MESSWERTBLOCK_LESEN` / the `ARG` column of the table) and what block size the ECU accepts, so the refresh rate is as high as the adapter allows. The dynamic block (`2C F0 02 ...`) is refused by this ECU (negative reply `7F 2C 31`), so live data uses the fixed status jobs `STATUS_MESSWERTE` (`22 40 00`) and `STATUS_MESSWERTE_VVT` (`22 40 0B`). Missing there: boost, oil temperature, ambient pressure. Open: find another job or an ECU-accepted block that gives them (try fewer signals / single ids on the car).
- [x] Polling loop with adaptive rate (2-5 Hz target), pause when the app is backgrounded or the adapter drops, resume on reconnect.
- [ ] Gauges / tiles: configurable, with warning colours (oil, coolant, intake air, boost vs expected), min/max/peak hold.
- [x] Recording to CSV with a share sheet; trip summary (max boost, max oil temp, time warm). (Trip summary not done.)
- [x] Engine-warm indicator from oil + coolant.

### 2. Diagnostics (workshop view)
- [x] ECU list with identification (part number, hardware / software versions, supplier, date) for every ECU found; copy/share as a report. Done: Diagnostics > Control unit identification, with share.
- [x] Per-ECU status readouts: engine adaptations (cam edge adaptation, VANOS / Valvetronic blocks), battery state, mileage, oil level/quality where available. Done for the engine: Dashboard > Engine page (cam / Valvetronic angles and targets, rail, oil pressure, wastegate, lambda and trim, per-cylinder roughness, misfires, knock, spark) with deviation warnings. Battery state / mileage / oil level not done.
- [ ] Guided tests with clear prompts: VANOS health test (idle, throttle blips, 2,500 rpm hold; flag slow or hunting response), VANOS flush routine.
- [x] Service (CBS): read all service items with remaining km/time; reset an item after a service (read first, confirm, log old and new values). Instrument-cluster service options. Done: Service tab reads engine ECU and cluster, reset with confirmation, read-back and change log. The cluster-side jobs are untested on the real car.
- [ ] Component / actuator tests and adaptation resets that are safe to expose, each with read-before-write, confirmation and a change log.
- [ ] Raw job runner stays as an "Advanced" area (jobs, arguments, results, English reading of names and descriptions).

### 3. Faults: scan, analysis, clearing
Today: whole-vehicle scan, per-ECU detail, English text, info memory, clear one ECU or all except the engine ECU.
- [x] Analysis: group faults by system, say what a fault means in plain English (present now / stored / history), show freeze-frame details (`FS_LESEN_DETAIL`), highlight faults that explain each other (for example a bus fault in one ECU and missing-signal faults in others).
- [x] History: keep each scan, compare with the previous one (new, gone, unchanged), export a report.
- [x] Clearing: confirmation with the codes listed, optional "save a report first", engine-ECU evidence rule (never part of "clear all"), re-scan afterwards to verify.
- [ ] Faster scan: probing now uses an adapter-side timeout (expected well under a minute for a full scan; the quick scan visits only the ECUs found last time). Next: probe in parallel where the bus allows, persist the ECU map per ECU set on disk.

### 4. Coding and personalisation (last, read-only first)
Everything that changes how the car behaves (lighting, comfort, cluster, locking, mirrors, windows and so on).
- [ ] The coding data files are now in `SGBD/R56_v74/daten` (`<module>.Cxx`, matching the coding index each module reports: KOMB56.C05, MVD1722.C15, FRM3_R56.C35, CAS3.C09, DSC_56.C0C, ...) with the option/value names in `SWTFSW10.dat` / `SWTPSW10.dat` / `SWTASW10.dat`. They are a self-describing binary table format; DONE: container parser, option/value names, module -> file mapping by coding index, read via `C_CI_LESEN` + `C_C_LESEN` (`22 <block>`), decoded read-only screen with automatic backup (Diagnostics > Coding). Unverified on the real car: block read format, the meaning of masks/ranges. Writing is built and tested against the simulated car only: Setup > Allow coding changes (off by default), cluster and engine ECU only, pick values, review (diff), type WRITE, battery check, backup, module checksum job, `C_C_AUFTRAG` write + read-back, change log, undo. NOT yet tried on the real car. FRM, key module, airbag unit and DSC stay read-only. Next: compare decoded values with the real car, then try one harmless change on the cluster.
- [ ] Writing: always back up the existing coding first, show a diff, ask for confirmation, verify after writing, offer restore. A bad write can leave a module unusable, so this stays behind explicit safeguards and ships only after the read-only part has been checked against the car.

## Capability checklist (what a full-featured Mini tool does)
Fault read/clear and history; live data and logging; service reset; adaptations and learned values; actuator and component tests; special routines (VANOS flush and similar); vehicle and ECU identification; battery and charging state; coding and personalisation. The items above are ordered so each ships usable on its own.

## Per-vehicle pages
Screens are assembled from page definitions (which job on which ECU, which result, how to show it, which cars it fits) so other vehicles can be added without code changes. The Mini pages are the first set. Page definitions carry applicability rules (series, ECU variant from identification, build date) and a read-only / writes flag; anything that writes follows the safety model above.

## Adapter and protocol
- [x] vLinker MC+ works end to end.
- [ ] Record the BLE service/characteristic layout it exposes (first lines of the trace) and confirm the generic fallback picked the right pair.
- [ ] Optional faster link: let the STN chip do ISO-TP (`ATCEA`, `ATCRA`, `ATCAF1`, flow-control commands) instead of the host-side flow control. Multi-frame behaviour on this firmware is unconfirmed: test on the real adapter, keep the current mode as fallback.
- [ ] Find out why the link timed out right after the first real scan (adapter sleeping when the ignition went off?).
- [ ] Other adapters: ENET/WiFi for newer cars, other BLE profiles (listed but untested). Older K-line ECUs cannot be reached with an ELM-type adapter; the app reports that clearly.
- [ ] Result formatting for numbers/units where a page needs it.

## App and UX
- [ ] Home screen = the Mini screens; adapter and ECU-set management move to settings.
- [ ] Reconnect to the last adapter on launch; resume cleanly after the app was suspended.
- [ ] Share button for the trace file; settings for units and language; accessibility; iPad layout; icon design pass (placeholder today).
- [ ] ECU files: the R56 set is about 100 MB. Produce a leaner per-vehicle subset from a scan (the variants actually used plus the files they depend on) and offer it as an export, so the phone needs less and choosing the right set is automatic. (Source of the full sets: https://drive.google.com/drive/folders/1JOlnLL8s8bE41mK132dD3yg37tQbdF3c)
- [ ] XCTest target (`MiniMeterCoreTests`) runs under Xcode: check it passes there.

## Housekeeping
- Licence: GPLv3, derived engine; see `NOTICE.md`. Distribution (TestFlight / App Store) is postponed until the licence situation with the original author is settled. Do not upload before that.
- Keep ECU data out of git (`/SGBD/` is ignored).
- Before any contribution upstream: split into reviewable commits, short design document, accurate build instructions.

## Tools in this folder
- `MiniMeterCore/` engine package + `MiniMeterCheck` command line checks (modes: run, simrun, tables, ecumap, scan).
- `ElmBleSim/` Mac BLE adapter simulator replaying `.sim` recordings (`Golden/obd.sim`, `obd_faults.sim` for an E60 car, `r56_doc.sim` captured on the R56).
- `MiniMeter/` SwiftUI library plus `App/MiniMeter.xcodeproj`.
