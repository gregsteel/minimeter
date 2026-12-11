# MINI R56 diagnostics — knowledge base for building an iOS app

Everything verified on the user's car and laptop (Oct 2026), written as a build reference for a native iOS diagnostic/logging app that talks to the car through a **Vgate vLinker MC+** over Bluetooth LE.
Status tags: **[verified]** = observed on the car; **[inferred]** = consistent with the protocol but not executed; **[TODO]** = must be measured before relying on it.

---

## 1. Target vehicle

| Item | Value |
|---|---|
| Car | 2011 MINI Cooper S **R56**, RHD Australia, VIN `WMWSV32050T049103`, ~177,300 km |
| Engine | **N18** 1.6 turbo, Valvetronic + double VANOS |
| DME | **Bosch MEVD17.2.2**, EDIABAS variant `MVD1722`, diag address **0x12**, BMW part 7620985, date 03.03.2011 **[verified]** |
| Diagnostic bus | **D-CAN, 500 kbit/s, 11-bit IDs** (OBD pins 6/14) **[verified]** |
| Diag protocol | **KWP2000 over BMW "extended addressing" on CAN** (EDIABAS concept BMW-FAST / D-CAN, `0x10F`) **[verified]** |
| Other ECUs that answered | DSC_56 (0x29), EPS_56, KOMB56 (cluster 0x60), CAS (0x40), **FRM_70 (0x72)**, IHKA56, MRS airbag, CIDR_70 (screen), CHAMP2R head unit, SPEG56, AMPHH2 amp **[verified addresses: DME 0x12, FRM 0x72]** |

Known faults on this car (good test fixtures): DME info-memory `0x2D5A` (11610) "VANOS intake control fault, camshaft stuck" and `0x2C58` (11352) "boost control shut-off"; FRM fault `0xA8C0` (43200) "rear fog right / US brake-force display right defective" (currently present).

---

## 2. The adapter: Vgate vLinker MC+

| Item | Value |
|---|---|
| Chip | **STN1151 v4.3.2** (`STI`), identifies as `ELM327 v2.2` (`ATZ`/`ATI`), `AT@1` = "OBDII to RS232 Interpreter", `AT#1` and `STIX` unsupported (`?`) **[verified]** |
| Radios | Dual-mode. **"vLinker MC-Android"** = Bluetooth Classic SPP (address C4:57:46:DD:88:9E, PIN 1234). **"vLinker MC-IOS"** = **Bluetooth LE** — this is the one an iPhone uses **[verified names]** |
| iOS constraint | iOS cannot open Classic SPP without MFi → **the app must use CoreBluetooth (BLE)** to "vLinker MC-IOS" |
| BLE GATT layout | **[TODO]** Discover with *nRF Connect* (iOS) or `CBPeripheral.discoverServices(nil)`. Expect one vendor service with a **notify** characteristic (adapter→phone) and a **write / write-without-response** characteristic (phone→adapter); the byte stream is identical to the serial ELM/STN stream. Do not hard-code UUIDs until confirmed. |
| Exclusivity | One client at a time (laptop COM5 *or* phone). OBDocker/BimmerLink must be disconnected **[verified]** |
| Power behaviour | Powered from OBD pin 16 (permanent +12 V). Sleeps when the bus is quiet; **resets on engine crank** (voltage dip) → app must auto-reconnect **[verified]** |
| `ATRV` | Battery voltage (12.3–14.2 V seen) **[verified]** |

---

## 3. Two ways to talk to the car

### 3a. Generic OBD-II (works out of the box) **[verified]**
`ATZ`, `ATE0`, `ATSP0` (auto → protocol **6** = ISO 15765-4 CAN 11/500), then standard PIDs:

| Request | Reply seen | Meaning |
|---|---|---|
| `0100` | `41 00 BE 3F A8 13` | supported PIDs (from ECU `7E8`) |
| `010C` | `41 0C 0A DA` | rpm = 0x0ADA/4 = 694 |
| `0105` | `41 05 66` | coolant = 0x66−40 = 62 °C |
| `03` / `07` | `43 00` / `47 00` | no stored / pending generic DTCs |

Generic OBD does **not** expose the BMW-specific data (cam positions, info memory, VANOS routines, other modules).

### 3b. BMW/MINI-specific diagnostics (what BimmerLink/INPA do) **[verified via EdiabasLib]**

**Addressing on D-CAN**
- Tester sends on CAN ID **0x6F1**; **data byte 0 = target ECU address** (0x12 DME, 0x72 FRM…), followed by an ISO-TP PCI byte and the KWP payload.
- ECU answers on CAN ID **0x600 + ECU address** (DME → **0x612**), **data byte 0 = 0xF1** (tester), then ISO-TP.
- ISO-TP with the address byte eats one byte per frame: single frame carries ≤6 payload bytes; first frame 5; consecutive frames 6.

**Example — DME identification (`1A 80`)**, raw CAN as seen through the vLinker **[verified]**:
```
→ 6F1: 12 02 1A 80 00 00 00 00        (SF, len 2: 1A 80)
← 612: F1 10 3C 5A 80 00 00 07        (FF, total 0x3C = 60 bytes, starts 5A 80 …)
→ 6F1: 12 30 03 00 00 00 00 00        (Flow Control: CTS, block size 3, STmin 0)
← 612: F1 21 62 09 85 00 15 00        (CF 1)
← 612: F1 22 02 44 4D 20 11 03        (CF 2)
← 612: F1 23 03 08 FF FF FF FF        (CF 3)
→ 6F1: 12 30 03 00 …                   (FC again after every 3 CFs)
← 612: F1 24 … F1 25 … F1 26 …  → 6F1 FC → ← F1 27 … F1 28 … F1 29 … → FC → ← F1 2A …
```

**STN/ELM set-up that works (EdiabasLib's sequence)** **[verified]**
```
ATD  ATE0  ATSH6F1  ATCF600  ATCM700  ATPBC001  ATSPB  ATAT0  ATSTFF  ATAL  ATH1  ATS0  ATL0  ATCSM0  ATCTM5  ATJE
```
- `ATPBC001` + `ATSPB` = user protocol B: 11-bit, variable DLC, no auto-formatting, 500 kbit. Then send raw 8-byte frames as hex (`12021A8000000000`).
- Reply lines look like `612F1103C5A80000007` (ID + 8 data bytes, no spaces). First frame arrives ≈**95 ms** after the request.
- The host must build ISO-TP itself: after a First Frame, interrupt the ELM (send any char → `STOPPED`), send the Flow Control frame, read the next CFs, repeat.
- Timing seen: a 60-byte IDENT completes in ≈1.1 s; a 43-byte live-data block in ≈0.3–0.5 s.

**Simpler alternative to test on iOS [TODO]**: let the STN do ISO-TP:
```
ATSP6 ATH1 ATSH6F1 ATCEA12 ATCRA612 ATCAF1   (then optionally ATFCSH6F1, ATFCSD1230 0000, ATFCSM1)
1A80   → 612 F1 10 3C 5A 80 00 00 07   [verified first frame only]
```
Multi-frame reassembly with `ATCEA` + custom flow control needs confirming on this STN firmware.

---

## 4. KWP2000 telegram format (EDIABAS / BMW-FAST view)
Every request/response as logged by EDIABAS: **`[0x80|len] [target] [source] [payload…] [checksum]`**
- `len` = payload byte count (0x80|0x02 = `82`; long frames e.g. `BC` = 60 bytes).
- Checksum = **sum of all preceding bytes mod 256** (e.g. `82 12 F1 1A 80` → `1F`) **[verified]**.
- On D-CAN only `[target]` + payload actually go on the wire (header/checksum are EDIABAS framing).

### Captured telegrams (DME 0x12 unless noted) **[verified]** — raw file: `C:\EDIABAS\EdiabasLibTest\telegrams_captured.txt`

| EDIABAS job | Request payload | Response payload (example) |
|---|---|---|
| `IDENT` | `1A 80` | `5A 80 00 00 07 62 09 85 00 15 00 02 44 4D 20 11 03 03 08 FF… 00 00 07 60 27 54 70 04 00 68 30 30 38 39 58 31 …` (part no 7620985, date 2011-03-03, supplier Bosch) |
| `FS_LESEN` (fault memory) | `18 02 FF FF` | `58 00` (0 faults) |
| `FS_LESEN` on **FRM 0x72** | `18 02 FF FF` | `58 01 A8 C0 24` → 1 DTC `0xA8C0` (43200), status `0x24` |
| `IS_LESEN` (info/shadow memory) | `22 20 00` | `62 20 00 02 2D 5A 80 2C 58 00` → count 2: `2D5A` status 80, `2C58` status 00 |
| `FS_LESEN_DETAIL 11610` | `17 2D 5A` | `57 00` (no main-memory record for an info-memory code) |
| `STATUS_MESSWERTE` (live data) | `22 40 00` | 40 data bytes, decoded below |
| `STATUS_NOCKENWELLE_ADAPTION` | `22 40 06` | 52 data bytes (cam edge adaptations + mount offsets) **[TODO decode]** |
| `STATUS_MESSWERTE_VVT` (Valvetronic) | `22 40 0B` | `00 E1 00 E2 00 19 00 8E 00 00 00 08 FF FF` (target/actual eccentric shaft angle etc.) **[TODO decode]** |
| `STATUS_VANOSSPUELEN` | `33 42` | `73 42 00 0A AA 00 00 01 00` (routine status) |
| `START_VANOSSPUELEN` | `31 42 …` **[inferred]** (args: mode 1, cycles 10, hold 2.0 s, rpm 600–800, vmax 0, interrupt 5 s, offsets ±5.6°) | ran successfully via EDIABAS; status 8 = completed, no fault |
| `STOP_VANOSSPUELEN` | `32 42` **[inferred]** | |
| Clear faults (`FS_LOESCHEN`) | `14 FF FF` **[inferred, never used on DME]** | |

### Live data block `22 40 00` — byte map (offsets into the 40 bytes after `62 40 00`)
Sample: `FF FF FF FF 10 02 FF FF 00 00 0A BC 0A F0 F3 32 02 97 68 C3 00 C9 01 19 00 3C FF F4 96 00 93 B2 00 A1 02 1F 01 40 02 62`

| Offset | Bytes | Signal | Formula | Sample → value | Status |
|---|---|---|---|---|---|
| 10–11 | `0A BC` | Engine speed `STAT_NMOT_W_MW` | u16 × 0.25 rpm | 687 rpm | **[verified]** |
| 12–13 | `0A F0` | Idle target speed? | u16 × 0.25 | 700 rpm | [inferred] |
| 14–15 | `F3 32` | **Intake cam** `STAT_CAM_IN` | s16 / 128 °CrS | −25.61° | **[verified]** |
| 16–17 | `02 97` | **Exhaust cam** `STAT_CAM_EX` | s16 / 128 °CrS | +5.18° | **[verified]** |
| 18 | `68` | Intake air temp `STAT_TIA` | u8 × 0.75 − 48 °C | 30.0 °C | **[verified]** |
| 19 | `C3` | Coolant `STAT_TCO_MES` | u8 × 0.75 − 48 °C | 98.25 °C | **[verified]** |
| 26–27 | `FF F4` | Torque `STAT_TQI_AV`? | s16 × 0.5 Nm | −6 Nm | [inferred] |
| 28 | `96` | Battery `STAT_VB` | u8 × 0.0942 V | 14.13 V | **[verified]** |
| 8–9 | `00 00` | Vehicle speed `STAT_VFZG_MW`? | ? | 0 | [TODO] |
| others | | throttle `STAT_TPS_AV_1`, MAF, ignition angle, lambda, cylinder roughness `STAT_NL_0..3` | | | [TODO] — capture several samples at different loads alongside EDIABAS results and regress |

---

## 5. What the app should do (feature map vs. proof)

| Feature | How | Proven here |
|---|---|---|
| Connect + auto-reconnect | CoreBluetooth to "vLinker MC-IOS"; re-init after crank/sleep | adapter reset behaviour seen |
| Read/clear generic DTCs | Mode 03/07/04 | read ✓ |
| **Read DME fault memory + info memory** | `18 02 FF FF`, `22 20 00` | ✓ |
| Read other modules' faults | same service to each address (FRM 0x72 …); address list from §1 | FRM ✓ |
| Fault text | map code → text (DME texts are in the EDIABAS PRG tables; build your own JSON table for the codes you care about) | e.g. 2D5A/2C58/A8C0 |
| Freeze frame | `FS_LESEN_DETAIL` (`17 hi lo`) for main-memory DTCs | info-memory entries have none |
| Live dashboard | poll `22 40 00` at 2–5 Hz | ✓ ~0.3–0.5 s per block |
| **VANOS health test** | log cam_in/cam_ex vs rpm during guided idle → blips → 2,500 rpm hold → idle; flag slow/hunting response | ✓ (see §6) |
| VANOS flush routine | `31 42 …` / `33 42` / `32 42`, rpm window must bracket idle (600–800) | ✓ via EDIABAS |
| Cam adaptation readout | `22 40 06` | ✓ raw |
| Trip logger with fault trigger | 1 Hz live block + fault poll every 15 s; on new code grab detail + last N seconds | ✓ (laptop version) |
| CBS / service resets, coding | KOMB/FRM jobs; coding needs NCS data — **out of scope for BLE v1** (write operations over Bluetooth risk bricking FRM3) | not attempted |

---

## 6. Reference behaviour of a healthy VANOS on this car (for the app's test logic) **[verified]**
- Warm idle (~700 rpm, 85–100 °C): intake ≈ **−25.5° ±0.5**, exhaust ≈ **+2…+9°** (slow ±3° drift).
- Cold idle: intake moves smoothly from ≈ −2° toward −25° as coolant rises.
- Throttle blip to 3,000 rpm: intake swings −25 → ≈ −45° (load) → **+14°** (overrun) → back to −25.5° within **≈0.5 s** each transition, repeatable to ±0.5°.
- Highway cruise (90–110 km/h, 2,200–2,900 rpm): intake ≈ −35…−55°, exhaust +25…+55°; on lift-off both jump toward ≈0° within ~1 s (torque goes negative). That is normal, not a fault.
- DME VANOS flush: 10 cycles, intake −21↔−35°, exhaust +2↔+16°, result status 8 (OK).
- Engine-off park position: intake +14.3°, exhaust +2.0°.
- Learned mount offsets: intake −5.12°, exhaust +0.35° (intake notably off-nominal).
- Valvetronic (Valvetronic ≠ throttle): throttle stays ~6–25 % while load changes — **use torque/MAF, not throttle, to detect lift-off**.

---

## 7. Practical lessons / gotchas
1. **Car must be awake** (ignition ON). With ignition off: `ATRV` works, everything else `NO DATA`.
2. Adapter resets on crank → expect the BLE link to drop when the user starts the engine.
3. One client only — warn the user to close other OBD apps.
4. Long BMW replies need flow control after every 3 CFs (ECU sends BS=3 behaviour via tester FC `30 03 00`); handle `STOPPED` responses when interrupting the STN.
5. EDIABAS job parameters for fault numbers are decimal (11610 = 0x2D5A).
6. Info memory (`22 20 00`) keeps history after workshop clears — great for intermittent faults.
7. Never clear DME faults automatically; the user wants evidence kept.
8. Laptop/phone battery: logging continuously ≈ drains a Surface in ~2 h; design the iOS logger to be lightweight and survive backgrounding (CoreBluetooth background mode `bluetooth-central`).

---

## 8. Suggested iOS architecture
- **Transport**: `CBCentralManager` → peripheral "vLinker MC-IOS" → notify + write characteristics → line-oriented ELM/STN shell (`\r` terminated, `>` prompt).
- **Link layer**: STN init (§3b) → raw CAN frame I/O → ISO-TP with BMW address byte (segmentation, FC, timeouts, `STOPPED` handling).
- **KWP layer**: request/response by ECU address, negative-response (`7F sid nrc`, incl. `78` response-pending) handling.
- **Decoders**: per-job Swift structs (DTC lists, live block per §4, cam adaptation, VVT) + JSON fault-text tables.
- **Features**: dashboard, fault scan (all modules), VANOS test wizard (beep/haptic prompts like the laptop test), trip logger with fault trigger, CSV export / share sheet.
- **Ground truth for development**: keep the laptop path (EDIABAS + cable or EdiabasLib + vLinker bridge) to produce expected values; compare app decodes against EDIABAS results.
- **Licensing**: BMW SGBD/PRG files and fault texts are BMW property — don't ship them; write your own decoders/texts. EdiabasLib is open source — check its licence before reusing code.

---

## 9. Laptop reference setup (for generating ground truth)
- Cable: original EDIABAS 7.3.0, K+DCAN on COM3.
- vLinker: EdiabasLib (binaries_20260607) `C:\EDIABAS\EdiabasLibTest\Api32.dll` with `ObdComPort=ELM327WIFI:127.0.0.1:35000` + `elmbridge.ps1` bridging TCP 35000 ↔ COM5 (EdiabasLib's Bluetooth mode on Windows only supports its own firmware; its WiFi-ELM mode works with the stock STN through the bridge).
- Byte-level traffic log: run the bridge with `-Verbose` → `C:\EDIABAS\EdiabasLibTest\Trace\bridge.log`.
- EDIABAS telegram trace: set `IfhTrace=1` in `EdiabasLib.config` → `Trace\ifh.trc` lines `(Send)` / `(Resp)`.
- See `CLAUDE.md` in this folder for the day-to-day runbook.
