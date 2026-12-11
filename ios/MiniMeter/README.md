# MiniMeter

Diagnostics, live data and fault handling for a MINI R56, over a Bluetooth LE OBD adapter (ELM327 / STN based, e.g. vLinker MC+).

| Folder | Content |
|---|---|
| `../MiniMeterCore` | Diagnostic engine: ECU file interpreter, ELM327 CAN / ISO-TP layer, BMW-FAST over D-CAN, CoreBluetooth transport, vehicle scan, simulator. Builds and is tested with plain `swift build`. |
| `Sources/MiniMeterUI` | SwiftUI screens and `DiagnosticSession` (adapter, ECU sets, fault scan, tools, trace). |
| `App` | Xcode project `MiniMeter.xcodeproj`, app entry point, icon, Info.plist. |
| `../ElmBleSim` | Mac tool that fakes a BLE adapter plus recorded ECUs, to try the app without a car. |

## Build and install (needs Xcode)

1. Open `App/MiniMeter.xcodeproj`, pick your iPhone, Run. (The iOS simulator has no Bluetooth.)
2. Allow Bluetooth when asked.
3. Copy your ECU folder (`*.prg`, `*.grp`) to the phone (Finder > iPhone > Files > MiniMeter, or the Files app).
4. Adapter tab > Add ECU folder (give it a nickname, e.g. "Mini R56"), then Scan and connect.

From the command line: `xcodebuild -project App/MiniMeter.xcodeproj -scheme MiniMeter -destination 'id=<device>' -allowProvisioningUpdates build`, then `xcrun devicectl device install app`.

## Checking the engine on a Mac

```
cd ../MiniMeterCore
swift build --build-system native && .build/debug/MiniMeterCheck
```
Replays instruction-level test ECUs and recorded telegrams and compares with output from an independent reference interpreter; runs a simulated adapter plus ECUs through the whole stack. Tests that need your licensed ECU files are skipped when they are not there.

See `../TODO.md` for the plan and `../NOTICE.md` for licence and attribution.
