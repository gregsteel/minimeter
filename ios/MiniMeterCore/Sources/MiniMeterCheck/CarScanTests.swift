import Foundation
@testable import MiniMeterCore

/// Whole-vehicle scan against the answers of a real 2011 MINI R56 (Golden/r56_car.sim), using the licensed R56 ECU files.
func runCarScanTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Real-car scan: skipped (no ECU set at \(dir))")
        return true
    }
    print("Whole-vehicle scan against the real R56 recording:")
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
        let map = EcuMap.build(ecuDir: dir)
        let names = EcuMap.ecuNames(ecuDir: dir)
        _ = try adapter.interfaceConnect()
        let scanner = VehicleScanner(engine: engine, interface: adapter, ecuDir: dir, map: map, names: names)
        let results = scanner.scan(progress: { _, _ in }, shouldStop: { false })

        check("18 ECUs answered", results.count == 18, "\(results.count): \(results.map { String(format: "%02X", $0.address) })")
        let expected: [UInt8: String] = [0x00: "speg56", 0x01: "acsm60", 0x02: "szl_56", 0x12: "mvd1722", 0x29: "dsc_56", 0x30: "eps_56",
                                         0x37: "amphh2", 0x40: "cas", 0x60: "komb56", 0x62: "champ2rg", 0x63: "champ2r", 0x67: "zbe_56",
                                         0x72: "frm_70", 0x73: "cidr_70", 0x78: "ihka56", 0xA0: "champ2rs"]
        for (addr, variant) in expected.sorted(by: { $0.key < $1.key }) {
            let got = results.first { $0.address == addr }?.variant.lowercased()
            check(String(format: "0x%02X resolves to %@", addr, variant), got == variant, "got \(String(describing: got))")
        }
        let unresolved = results.filter { $0.variant.isEmpty }.map { $0.address }.sorted()
        check("0x92 and 0x9B stay unresolved (no matching group)", unresolved == [0x92, 0x9B], "\(unresolved)")

        func codes(_ a: UInt8) -> [Int64] { results.first { $0.address == a }?.faults.map { $0.code } ?? [] }
        check("FRM fault 43200", codes(0x72) == [43200], "\(codes(0x72))")
        check("CID screen fault 42098", codes(0x73) == [42098], "\(codes(0x73))")
        check("head unit has two faults", codes(0x63).count == 2, "\(codes(0x63))")
        check("engine fault memory empty", codes(0x12).isEmpty)
        check("engine info memory 11610 / 11352", results.first { $0.address == 0x12 }?.infoFaults.map { $0.code } == [11610, 11352])

        let snap = ScanSnapshot(vehicle: "Mini R56", results: results)
        check("snapshot: 4 present/stored faults, 2 history entries", snap.findings.filter { !$0.inInfoMemory }.count == 4 && snap.findings.filter { $0.inInfoMemory }.count >= 2,
              "\(snap.findings.count)")

        // quick scan with what the full scan learned finds the same ECUs much faster
        let known = results.compactMap { $0.known }
        let t0 = Date()
        let quick = scanner.scan(known: known, progress: { _, _ in }, shouldStop: { false })
        check("quick scan finds the 16 known ECUs", quick.count == 16, "\(quick.count)")
        check("quick scan reads the same faults", quick.reduce(0) { $0 + $1.faults.count } == results.reduce(0) { $0 + $1.faults.count })
        _ = t0
        try engine.closeAll()
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
