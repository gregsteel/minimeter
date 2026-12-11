import Foundation
@testable import MiniMeterCore

/// The simulated R56 (R56Car): scan, clear, live data scenarios and service reset, all through the real stack.
/// Same flow as the dashboard (live readings, then a quick scan) over a link with Bluetooth-like delay.
func runDelayedLinkTest(dir: String, file: SimFileResponder, check: (String, Bool, String) -> Void) {
    do {
        let car = R56Car(recording: file, scenario: .drive)
        car.elapsedOverride = 12
        car.addFault(address: 0x12, code: 0x2D5A, status: 0x4C)
        let sim = ElmSimulator()
        sim.responder = { t, p in car.respond(t, p) }
        let link = LatencyTransport(sim, latencyMs: 25)
        let adapter = ElmAdapter(transport: link)
        let engine = DiagEngine(ecuPath: dir)
        engine.interface = adapter
        try engine.resolveSgbdFile("MVD1722.prg")
        let reader = FixedLiveReader(engine: engine, signals: MiniSignals.all)
        try reader.define()
        for _ in 0..<3 { _ = try reader.read() }
        let scanner = VehicleScanner(engine: engine, interface: adapter, ecuDir: dir, map: EcuMap.build(ecuDir: dir), names: EcuMap.ecuNames(ecuDir: dir))
        let known = [KnownEcu(address: 0x12, name: "DME", group: "D_MOTOR.grp", variant: "mvd1722"),
                     KnownEcu(address: 0x72, name: "FRM", group: "D_KBM.grp", variant: "frm_70")]
        // the dashboard stops its live readings by aborting the running job; the scan that follows must still work
        engine.abortJobFunc = { true }
        do { _ = try reader.read(); check("delayed link: aborted live read throws", false, "") } catch {}
        engine.abortJobFunc = nil
        let results = scanner.scan(known: known, progress: { _, _ in }, shouldStop: { false })
        let codes = results.first { $0.address == 0x12 }?.faults.map { $0.code }
        check("delayed link: quick scan after an aborted live read finds 2D5A", results.count == 2 && codes == [0x2D5A],
              "\(results.count) ECUs, faults \(String(describing: codes)); last writes: \(link.writes.suffix(8))")
        try engine.closeAll()
    } catch { check("delayed link: no exception", false, "\(error)") }
}

func runR56CarTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Simulated R56: skipped (no ECU set at \(dir))")
        return true
    }
    print("Simulated R56 car:")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        let file = try SimFileResponder(contentsOf: kitRoot.appendingPathComponent("Tests/MiniMeterCoreTests/Golden/r56_car.sim"))
        let car = R56Car(recording: file, scenario: .ignitionOn)
        let sim = ElmSimulator()
        sim.responder = { t, p in car.respond(t, p) }
        let engine = DiagEngine(ecuPath: dir)
        let adapter = ElmAdapter(transport: sim)
        engine.interface = adapter
        _ = try adapter.interfaceConnect()

        // whole-vehicle scan, then clear one ECU
        let scanner = VehicleScanner(engine: engine, interface: adapter, ecuDir: dir, map: EcuMap.build(ecuDir: dir), names: EcuMap.ecuNames(ecuDir: dir))
        let results = scanner.scan(progress: { _, _ in }, shouldStop: { false })
        check("scan finds the 18 ECUs", results.count == 18, "\(results.count)")
        let frm = results.first { $0.address == 0x72 }!
        check("FRM fault 43200 present", frm.faults.map { $0.code } == [43200])
        check("engine ECU history 11610 / 11352", results.first { $0.address == 0x12 }?.infoFaults.map { $0.code } == [11610, 11352])
        let cleared = scanner.clear(frm)
        let again = scanner.reread(frm)
        check("clear accepted and the re-read comes from the same ECU (0x72), fault gone", cleared && again.faults.isEmpty && again.variant == "frm_70", "\(again.faults.count)")
        // regression: after clearing, the re-read must go to the ECU itself
        check("re-read after clear sees an injected fault again", { car.addFault(address: 0x72, code: 43200); defer { car.removeFault(address: 0x72, code: 43200) }; return scanner.reread(frm).faults.map { $0.code } == [43200] }())
        car.addFault(address: 0x72, code: 43200)
        let back = scanner.reread(frm)
        check("a fault can be injected", back.faults.map { $0.code } == [43200], "\(back.faults.map { $0.code }) \(String(describing: back.error))")

        // a fault added on the engine ECU is reported with its presence state
        car.addFault(address: 0x12, code: 0x205A)
        let dmeAgain = scanner.reread(results.first { $0.address == 0x12 }!)
        check("injected engine fault 205A is read", dmeAgain.faults.map { $0.code } == [0x205A], "\(dmeAgain.faults) \(String(describing: dmeAgain.error))")
        if let f = dmeAgain.faults.first { print("   205A: presence \(String(describing: f.presenceCode)) (\(f.presence)) lamp \(String(describing: f.warningCode)) text: \(f.location)") }
        car.removeFault(address: 0x12, code: 0x205A)

        // live readings first, then a quick scan on the same link (what the dashboard does)
        do {
            try engine.resolveSgbdFile("MVD1722.prg")
            let lr = FixedLiveReader(engine: engine, signals: MiniSignals.all)
            try lr.define()
            car.scenario = .drive; car.elapsedOverride = 12
            _ = try lr.read(); _ = try lr.read()
            car.addFault(address: 0x12, code: 0x2D5A, status: 0x4C)
            let sc2 = VehicleScanner(engine: engine, interface: adapter, ecuDir: dir, map: EcuMap.build(ecuDir: dir), names: EcuMap.ecuNames(ecuDir: dir))
            let after = sc2.scan(known: results.compactMap { $0.known }, progress: { _, _ in }, shouldStop: { false })
            check("quick scan right after live readings finds the ECUs and the fault", after.count == 16 && after.first { $0.address == 0x12 }?.faults.map { $0.code } == [0x2D5A],
                  "\(after.count) ECUs, \(String(describing: after.first { $0.address == 0x12 }?.faults.map { $0.code }))")
            car.removeFault(address: 0x12, code: 0x2D5A)
            car.scenario = .ignitionOn
        } catch { check("live then scan: no exception", false, "\(error)") }

        // a fault that is already there when a full and a quick scan start (as when typed into the simulator beforehand)
        car.addFault(address: 0x12, code: 0x2D5A, status: 0x4C)
        let full = scanner.scan(progress: { _, _ in }, shouldStop: { false })
        let dmeFull = full.first { $0.address == 0x12 }
        check("full scan lists 2D5A on the engine ECU as present", dmeFull?.faults.map { $0.code } == [0x2D5A] && dmeFull?.faults.first?.isPresent == true,
              "\(String(describing: dmeFull?.faults)) err=\(String(describing: dmeFull?.error))")
        let quick = scanner.scan(known: full.compactMap { $0.known }, progress: { _, _ in }, shouldStop: { false })
        check("quick scan too", quick.first { $0.address == 0x12 }?.faults.map { $0.code } == [0x2D5A])
        car.removeFault(address: 0x12, code: 0x2D5A)

        // live data: engine stopped, as captured on the real car
        let dash = FixedLiveReader(engine: engine, signals: MiniSignals.all)
        let page = FixedLiveReader(engine: engine, signals: EngineSignals.all)
        try engine.resolveSgbdFile("MVD1722.prg")
        try dash.define(); try page.define()
        car.elapsedOverride = 5
        var s = try dash.read()
        check("ignition on: engine stopped, coolant 78 C, battery 12.6 V", s.values["STAT_NMOT_W_MW"] == 0 && abs(s.values["STAT_TCO_MES"]! - 78) < 0.5 &&
              abs(s.values["STAT_VB"]! - 12.62) < 0.1, "\(s.values)")
        var e = try page.read()
        check("stopped: Valvetronic at 174 degrees", abs(e.values["STAT_ISTW_VVT"]! - 174) < 0.1 && abs(e.values["STAT_SOLLW_VVT"]! - 173.4) < 0.1)

        // town driving
        car.scenario = .drive
        car.elapsedOverride = 0
        s = try dash.read()
        check("drive, t=0: warm idle about 700 rpm, 0 km/h", abs(s.values["STAT_NMOT_W_MW"]! - 700) < 40 && s.values["STAT_VFZG_MW"]! < 1, "\(s.values)")
        check("warm idle: intake cam about -25.6", abs(s.values["STAT_CAM_IN"]! + 25.6) < 1, "\(String(describing: s.values["STAT_CAM_IN"]))")
        car.elapsedOverride = 40
        s = try dash.read()
        check("drive, t=40: about 60 km/h in 4th, 2000-2800 rpm", abs(s.values["STAT_VFZG_MW"]! - 60) < 5 && (2000...2800).contains(s.values["STAT_NMOT_W_MW"]!), "\(s.values)")
        check("drive: battery charging, coolant warm", s.values["STAT_VB"]! > 13.8 && s.values["STAT_TCO_MES"]! > 85)
        e = try page.read()
        check("drive: Valvetronic follows its target", abs(e.values["STAT_ISTW_VVT"]! - e.values["STAT_SOLLW_VVT"]!) < 12 && e.values["STAT_NOTL_VVT"] == 0)
        check("drive: four knock sensors read", (0...3).allSatisfy { (e.values["STAT_NL_\($0)"] ?? 0) > 0 })

        // cold start
        car.scenario = .coldStart
        car.elapsedOverride = 0
        s = try dash.read()
        check("cold start: coolant about 18 C, cam near -2", abs(s.values["STAT_TCO_MES"]! - 18) < 1.5 && abs(s.values["STAT_CAM_IN"]! + 2) < 1.5, "\(s.values)")
        car.elapsedOverride = 900
        s = try dash.read()
        check("after 15 minutes the engine is warm", s.values["STAT_TCO_MES"]! > 85, "\(String(describing: s.values["STAT_TCO_MES"]))")

        // Valvetronic fault
        car.scenario = .valvetronicFault
        for t in stride(from: 38.0, through: 42.0, by: 0.5) {
            car.elapsedOverride = t
            e = try page.read()
        }
        check("vvt-fault: actual angle lags target and limp-home is set", e.values["STAT_SOLLW_VVT"]! - e.values["STAT_ISTW_VVT"]! > 8 && e.values["STAT_NOTL_VVT"] == 1,
              "\(String(describing: e.values["STAT_SOLLW_VVT"])) \(String(describing: e.values["STAT_ISTW_VVT"]))")

        // service data
        let reader = ServiceReader(engine: engine)
        let dme = try reader.read(address: 0x12, ecuName: "Engine", variant: "MVD1722")
        let kombi = try reader.read(address: 0x60, ecuName: "Instrument cluster", variant: "KOMB56")
        check("service: oil 35770 km, brake fluid 98 %, vehicle check 14100 km",
              dme.first?.remainingKm == 35770 && kombi.first { $0.key == "Brfl" }?.availability == 98 && kombi.first { $0.key == "Sic" }?.remainingKm == 14100)
        let result = try reader.reset(dme[0], variant: "MVD1722")
        check("service reset: 98 % to 100 %, 9 to 10 services", result.before.availability == 98 && result.after?.availability == 100 && result.after?.serviceCount == 10,
              "\(String(describing: result.after))")
        check("service reset: oil interval restarts at 37000 km", result.after?.remainingKm == 37000, "\(String(describing: result.after?.remainingKm))")
        let record = car.serviceRecord(address: 0x12, id: 1)
        check("service reset leaves the due date alone", record?[7] == 0x0A && record?[8] == 0x1C)
        try engine.closeAll()
        runDelayedLinkTest(dir: dir, file: file, check: { check($0, $1, $2) })
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
