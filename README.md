# Mini Meter

An iPhone app for diagnostics, live data and fault handling on a 2011 MINI Cooper S (R56), over a Bluetooth LE OBD adapter such as the vLinker MC+.

- **Dashboard:** live engine data, with VANOS and Valvetronic angles.
- **Faults:** whole-vehicle scan, fault analysis, history, clearing and verification.
- **Service:** condition based service (CBS) read and reset.
- **Diagnostics:** control unit identification and a tool for any ECU file.
- **Coding:** read, with gated and backed-up writes.

The app lives in [`ios/`](ios/). See [`ios/MiniMeter/README.md`](ios/MiniMeter/README.md) to build it and [`ios/TODO.md`](ios/TODO.md) for the plan.

## Origin

This repository started as a fork of **[EdiabasLib](https://github.com/uholeschak/ediabaslib)** by Ulrich Holeschak and contributors, a .NET replacement for the BMW EDIABAS toolset. Mini Meter's diagnostic engine (`ios/MiniMeterCore`: the ECU file interpreter, the job engine and the bus protocol handling) is a Swift implementation derived from that project, and it would not exist without it.

The repository has since changed a great deal and is now focused on the iOS app. The original .NET sources (`EdiabasLib`, `BmwDeepObd`, `Tools`, `docs`) are still here as inherited from upstream and are not maintained as part of Mini Meter. For the original project, its documentation, adapters and Android app, please go to the upstream repository.

## Licence

GNU General Public License v3, the same as upstream; see [`license.md`](license.md) and [`ios/NOTICE.md`](ios/NOTICE.md).

ECU description files and coding data belong to their manufacturer and are not part of this repository.
