# ElmBleSim

Mac command line tool that pretends to be a BLE ELM327 adapter (service FFE0 / characteristic FFE1) with simulated ECUs behind it, so the app can be tried without a car or adapter.

```
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # if Xcode is not selected
swift build
.build/debug/ElmBleSim ../MiniMeterCore/Tests/MiniMeterCoreTests/Golden/r56_doc.sim     # telegrams captured on a MINI R56
.build/debug/ElmBleSim                                                           # built-in test ECU 0x12
```

* Options: `--name OBDII` changes the advertised name (macOS shows the Mac's own name anyway).
* First run: macOS asks the terminal app for Bluetooth access.
* In the app: Adapter tab > Scan > tap the Mac under "Likely adapters".
* `.sim` files are recordings of request/response telegrams. Only exact request matches are replayed; anything else gets no answer, which the app shows as "no response from control unit". The terminal prints every request, so you can see what an ECU file asks for. The simulator restores its recording each time a client connects.
* `Golden/r56_doc.sim` has the engine ECU (0x12) and body module (0x72) of the R56: use it with the R56 ECU set and open `MVD1722` / `FRM_70` directly (it has no full identification for group resolution).

## Simulated MINI R56

```
.build/debug/ElmBleSim --car ../MiniMeterCore/Tests/MiniMeterCoreTests/Golden/r56_car.sim --scenario drive --speed 5
```

The whole car, modelled from what a real 2011 R56 answered:

* identification of all 18 control units comes from the recording; their fault and history memories are modelled (clearing the fault memory works, the history stays);
* the engine ECU's two live blocks (`22 40 00` and `22 40 0B`) follow a scenario: `ignition` (engine stopped, as captured), `idle`, `cold` (warm-up from 18 C), `drive` (town cycle with gears), `vvt-fault` (Valvetronic lags its target, limp-home flag);
* service data (oil in the engine ECU, brake fluid and vehicle check in the cluster) can be read and reset; the engine ECU first answers "response pending" like the real one.

`--speed 5` runs the clock five times faster. While it runs, type commands in the terminal: `scenario cold`, `fault 12 205A` (add a fault that is present now; add `stored` or `lamp` for the other kinds), `fault 72 A8C0 remove`, `faults`, `speed 10`, `log on`, `help`.

With `--coding <path to the daten folder>` the car also answers coding reads (cluster, engine ECU, FRM, key module, DSC, EPS, airbag unit, head unit) with made-up data built from the coding files, so the read-only Coding screen can be tried. Writing is not simulated.
