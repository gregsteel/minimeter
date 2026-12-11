import Foundation
@testable import MiniMeterCore

/// Real R56 SGBDs against telegrams captured on a 2011 MINI Cooper S (docs/Mini_R56_iOS_App_Knowledge.md).
/// Expected values are what EDIABAS produced on the laptop; the same telegrams give identical output in the reference interpreter.
/// Needs the licensed SGBD set (not in the repo): EDIABAS_R56_DIR or <repo>/SGBD/R56_v74.
func runR56Tests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("R56 captured telegrams: skipped (no SGBD set at \(dir))")
        return true
    }
    print("R56 captured telegrams (MVD1722 / FRM_70):")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        let sim = ElmSimulator()
        let file = try SimFileResponder(contentsOf: kitRoot.appendingPathComponent("Tests/MiniMeterCoreTests/Golden/r56_doc.sim"))
        sim.responder = { t, p in file.answer(target: t, payload: p) }
        let ed = DiagEngine(ecuPath: dir)
        ed.interface = ElmAdapter(transport: sim)

        try ed.resolveSgbdFile("MVD1722.prg")
        try ed.executeJob("FS_LESEN")
        check("DME fault memory empty", FaultReader.parse(ed.resultSets ?? []).isEmpty && FaultReader.isOkay(ed.resultSets ?? []))

        try ed.executeJob("IS_LESEN")
        let info = FaultReader.parse(ed.resultSets ?? [])
        check("DME info memory: 11610 and 11352", info.map { $0.code } == [11610, 11352], "\(info.map { $0.code })")
        check("info memory text", info.first?.location.contains("VANOS") == true, info.first?.location ?? "")

        try ed.executeJob("STATUS_MESSWERTE")
        let live = (ed.resultSets ?? []).dropFirst().first ?? [:]
        func num(_ k: String) -> Double? { live[k]?.value.asDouble }
        check("live: engine speed 687 rpm", num("STAT_NMOT_W_MW") == 687, "\(String(describing: num("STAT_NMOT_W_MW")))")
        check("live: intake cam -25.61", abs((num("STAT_CAM_IN") ?? 0) + 25.609375) < 0.0001)
        check("live: exhaust cam 5.18", abs((num("STAT_CAM_EX") ?? 0) - 5.1796875) < 0.0001)
        check("live: coolant 98.25", num("STAT_TCO_MES") == 98.25)
        check("live: intake air 30", num("STAT_TIA") == 30)

        try ed.resolveSgbdFile("FRM_70.prg")
        try ed.executeJob("FS_LESEN")
        let frm = FaultReader.parse(ed.resultSets ?? [])
        check("FRM fault 43200 (rear fog light)", frm.map { $0.code } == [43200], "\(frm.map { $0.code })")
        // freeze-frame details of the engine's info-memory fault (the recording answers "no record" for it)
        let scanner = VehicleScanner(engine: ed, interface: ed.interface as! ElmAdapter, ecuDir: dir, map: [:], names: [:])
        var dme = EcuScanResult(address: 0x12, name: "DME", group: "D_MOTOR.grp", variant: "mvd1722", faults: [], error: nil)
        dme.infoFaults = []
        let rows = scanner.detail(dme, code: 11610)
        check("fault detail job runs on the engine ECU", rows != nil, "\(String(describing: rows))")
        try ed.closeAll()
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
