# Licence and attribution

This project is licensed under the **GNU General Public License v3** (see `license.md` in the repository root).

The diagnostic engine in `MiniMeterCore` (job interpreter, ECU file reader, bus protocol handling) is a Swift
implementation derived from **EdiabasLib**, Copyright (c) Ulrich Holeschak and contributors, GPLv3.
The GPL requires that this notice and the licence text stay with any copy or modification of the code, so please
keep this file when the code is moved or published.

ECU description files (`*.prg`, `*.grp`) and coding data are the property of their manufacturer. They are **not** part
of this repository. Public builds do not contain them. Private test builds bundle a copy for personal use, and the app
otherwise reads the files you provide.
