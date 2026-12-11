import Foundation
@testable import MiniMeterCore

/// Identification of the ECUs answered in the real R56 recording.
func runIdentityTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Identification: skipped (no ECU set at \(dir))")
        return true
    }
    print("ECU identification against the real R56 recording:")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        let file = try SimFileResponder(contentsOf: kitRoot.appendingPathComponent("Tests/MiniMeterCoreTests/Golden/r56_car.sim"))
        let sim = ElmSimulator()
        sim.responder = { t, p in file.answer(target: t, payload: p) }
        let engine = DiagEngine(ecuPath: dir)
        let adapter = ElmAdapter(transport: sim)
        engine.interface = adapter
        _ = try adapter.interfaceConnect()
        let known = [KnownEcu(address: 0x12, name: "DME", group: "D_MOTOR", variant: "MVD1722"),
                     KnownEcu(address: 0x60, name: "KOMBI", group: "D_KOMBI", variant: "KOMB56"),
                     KnownEcu(address: 0x72, name: "FRM", group: "D_KBM", variant: "FRM_70")]
        let ids = IdentityReader(engine: engine).readAll(known)
        check("three ECUs identified", ids.count == 3)
        let dme = ids.first { $0.address == 0x12 }
        check("DME part number 7620985", dme?.value("Part number") == "7620985", "\(String(describing: dme?.fields))")
        check("DME supplier Bosch, date 03.03.2011", dme?.value("Supplier") == "Bosch" && dme?.value("Date") == "03.03.2011")
        check("placeholder software numbers hidden", dme?.value("Software (OS)") == nil)
        check("no errors", ids.allSatisfy { $0.error == nil }, "\(ids.map { $0.error ?? "-" })")
        check("report mentions the part number", IdentityReport.text(ids, vehicle: "MINI R56").contains("7620985"))
        try engine.closeAll()
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
