import Foundation
@testable import MiniMeterCore

/// Model of the engine ECU's dynamic measurement block (define with `2C F0 02 ...`, read with `21 F0`).
/// Raw values are keyed by the 16 bit measurement id of the ECU file's table.
final class MeasurementBlockEcu {
    var raw: [Int: Int] = [:]                 // id -> raw value
    private var layout: [(id: Int, size: Int)] = []

    func respond(_ target: UInt8, _ p: [UInt8]) -> [SimEcuAnswer]? {
        guard target == 0x12, p.count >= 2, p[1] == 0xF0 else { return nil }
        func ans(_ b: [UInt8]) -> [SimEcuAnswer] { [SimEcuAnswer(source: 0x12, payload: b)] }
        switch p[0] {
        case 0x2C:
            if p.count >= 3 && p[2] == 0x04 { layout = []; return ans([0x6C, 0xF0]) }
            if p.count >= 3 && p[2] == 0x02 {
                // records of 6 bytes: position, size, id hi, id lo, 2 more (the last one is cut short)
                layout = []
                var i = 3
                while i + 3 < p.count {
                    layout.append((id: Int(p[i + 2]) << 8 | Int(p[i + 3]), size: Int(p[i + 1])))
                    i += 6
                }
                return ans([0x6C, 0xF0])
            }
            return nil
        case 0x21:
            var out: [UInt8] = [0x61, 0xF0]
            for item in layout {
                let v = raw[item.id] ?? 0
                for k in stride(from: item.size - 1, through: 0, by: -1) { out.append(UInt8((v >> (8 * k)) & 0xFF)) }
            }
            return ans(out)
        default: return nil
        }
    }
}

nonisolated(unsafe) var debugEngine: DiagEngine?

func runLiveTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Live data: skipped (no ECU set at \(dir))")
        return true
    }
    print("Live data (dynamic measurement block, MVD1722):")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        let model = MeasurementBlockEcu()
        // raw = (value - add) / mul, per the table: oil 1.0*raw-60, rpm 0.25*raw, boost 0.078125*raw, battery 0.015*raw, speed 1.25*raw
        model.raw[0x4402] = 90 + 60            // oil 90 °C
        model.raw[0x4807] = 2748               // 687 rpm
        model.raw[0x4205] = 12800 * 2          // 2000 hPa manifold
        model.raw[0x4201] = 25600              // 1000 hPa ambient (0.0390625 * 25600)
        model.raw[0x460A] = 942                // 14.13 V
        model.raw[0x580D] = 80                 // 100 km/h
        model.raw[0x4300] = (98 + 48) * 4 / 3  // coolant ~98 °C
        let sim = ElmSimulator()
        sim.responder = { t, p in model.respond(t, p) }
        let engine = DiagEngine(ecuPath: dir)
        debugEngine = engine
        engine.interface = ElmAdapter(transport: sim)
        try engine.resolveSgbdFile("MVD1722.prg")

        let reader = LiveReader(engine: engine, signals: [ExtendedSignals.oil, ExtendedSignals.rpm, ExtendedSignals.manifold,
                                                          ExtendedSignals.ambientPressure, ExtendedSignals.battery,
                                                          ExtendedSignals.speed, ExtendedSignals.coolant])
        let t0 = Date()
        try reader.define()
        if ProcessInfo.processInfo.environment["LIVE_DEBUG"] != nil { print("after define:", format(engine.resultSets ?? [])); print("canFrames:", sim.canFramesSeen) }
        let s1 = try reader.read()
        let firstTime = Date().timeIntervalSince(t0)
        check("oil temperature 90", s1.values["ITOEL"] == 90, "\(String(describing: s1.values["ITOEL"]))")
        check("engine speed 687", s1.values["INMOT"] == 687, "\(String(describing: s1.values["INMOT"]))")
        check("manifold pressure 2000 hPa", abs((s1.values["IPLAD"] ?? 0) - 2000) < 0.01, "\(String(describing: s1.values["IPLAD"]))")
        check("ambient pressure 1000 hPa", abs((s1.values["IPUMG"] ?? 0) - 1000) < 0.01, "\(String(describing: s1.values["IPUMG"]))")
        check("battery 14.1 V", abs((s1.values["IUBAT"] ?? 0) - 14.13) < 0.01, "\(String(describing: s1.values["IUBAT"]))")
        check("speed 100 km/h", s1.values["IVKM2"] == 100, "\(String(describing: s1.values["IVKM2"]))")
        check("coolant about 98", abs((s1.values["ITKUM"] ?? 0) - 98) < 1, "\(String(describing: s1.values["ITKUM"]))")
        check("boost gauge 1.0 bar", abs(ExtendedSignals.boostBar(manifoldHPa: s1.values["IPLAD"]!, ambientHPa: s1.values["IPUMG"]!) - 1.0) < 0.001)

        // the block is defined once; later reads are a single short request
        model.raw[0x4807] = 4 * 3000
        let t1 = Date()
        let s2 = try reader.read()
        check("second read sees new value (3000 rpm)", s2.values["INMOT"] == 3000, "\(String(describing: s2.values["INMOT"]))")
        let requests = sim.canFramesSeen.count
        _ = try reader.read()
        let frames = Array(sim.canFramesSeen.dropFirst(requests))
        // one 2-byte request (21 F0) and, because the reply is multi-frame, one flow-control frame
        check("repeated read is one short request", frames.first.map { Array($0.prefix(4)) } == [0x12, 0x02, 0x21, 0xF0] && frames.count <= 2, "\(frames)")
        // every signal the app reads must exist in the ECU file's measurement table
        let table = try engine.tableLines("MESSWERTETAB") ?? []
        let args = Set(table.dropFirst().compactMap { $0.first?.uppercased() })
        let missing = (ExtendedSignals.all + ExtendedEngineSignals.all).filter { !args.contains($0.id.uppercased()) }.map { $0.id }
        check("all dashboard and engine signals exist in the ECU file", missing.isEmpty, "\(missing)")
        check("engine screen fits one block", ExtendedEngineSignals.all.count <= LiveReader.maxSignals, "\(ExtendedEngineSignals.all.count)")
        let nameOf = Dictionary(table.dropFirst().compactMap { r -> (String, String)? in r.count > 4 ? (r[0].uppercased(), r[4]) : nil }, uniquingKeysWith: { a, _ in a })
        let unitMismatch = ExtendedEngineSignals.all.filter { s in
            guard let u = nameOf[s.id.uppercased()] else { return false }
            let map = ["Grad C": "°C", "Grad KW": "°KW", "Grad": "°", "-": ""]
            return (map[u] ?? u) != s.unit && !(u == "(Umdr./sec)^2" && s.unit == "")
        }.map { "\($0.id): \(nameOf[$0.id.uppercased()] ?? "") vs \($0.unit)" }
        check("engine signal units match the ECU file", unitMismatch.isEmpty, "\(unitMismatch)")
        check("warning levels", ExtendedSignals.oil.level(for: 150) == .alarm && ExtendedSignals.oil.level(for: 135) == .warning && ExtendedSignals.oil.level(for: 95) == .normal)
        _ = (firstTime, t1)
        try engine.closeAll()
    } catch {
        check("no exception", false, "\(error)")
        if ProcessInfo.processInfo.environment["LIVE_DEBUG"] != nil { print(format(debugEngine?.resultSets ?? [])) }
    }
    return ok
}

/// The two fixed status blocks of the engine ECU, with the bytes captured from the real car.
func runFixedLiveTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Fixed live blocks: skipped (no ECU set at \(dir))")
        return true
    }
    print("Live data (fixed status blocks, MVD1722):")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    func bytes(_ s: String) -> [UInt8] { s.split(separator: " ").compactMap { UInt8($0, radix: 16) } }
    do {
        var requests: [[UInt8]] = []
        let block0 = bytes("62 40 00 FF FF FF FF 10 02 FF FF 00 00 0A BC 0A F0 F3 32 02 97 68 C3 00 C9 01 19 00 3C FF F4 96 00 93 B2 00 A1 02 1F 01 40 02 62")
        let block0B = bytes("62 40 0B 00 E1 00 E2 00 19 00 8E 00 00 00 08 FF FF")
        let sim = ElmSimulator()
        sim.responder = { t, p in
            guard t == 0x12 else { return nil }
            requests.append(p)
            if p == [0x22, 0x40, 0x00] { return [SimEcuAnswer(source: 0x12, payload: block0)] }
            if p == [0x22, 0x40, 0x0B] { return [SimEcuAnswer(source: 0x12, payload: block0B)] }
            return nil
        }
        let engine = DiagEngine(ecuPath: dir)
        engine.interface = ElmAdapter(transport: sim)
        try engine.resolveSgbdFile("MVD1722.prg")

        let dash = FixedLiveReader(engine: engine, signals: MiniSignals.all)
        try dash.define()
        let s = try dash.read()
        func near(_ id: String, _ v: Double, _ tol: Double = 0.01) -> Bool { abs((s.values[id] ?? .nan) - v) <= tol }
        check("engine speed 687", near("STAT_NMOT_W_MW", 687))
        check("intake cam -25.6", near("STAT_CAM_IN", -25.609, 0.01))
        check("exhaust cam +5.18", near("STAT_CAM_EX", 5.18, 0.01))
        check("coolant 98.25", near("STAT_TCO_MES", 98.25))
        check("coolant outlet 85.5", near("STAT_TCO_2_MES", 85.5))
        check("intake air 30", near("STAT_TIA", 30))
        check("battery 14.13", near("STAT_VB", 14.13))
        check("torque -6", near("STAT_TQI_AV", -6))
        check("speed 0", near("STAT_VFZG_MW", 0))
        check("dashboard needs one request per sample", requests.count == 1 && requests[0] == [0x22, 0x40, 0x00], "\(requests)")

        requests = []
        let engineView = FixedLiveReader(engine: engine, signals: EngineSignals.all)
        try engineView.define()
        let e = try engineView.read()
        check("engine page reads both blocks", requests == [[0x22, 0x40, 0x00], [0x22, 0x40, 0x0B]], "\(requests)")
        check("Valvetronic actual 22.6, target 22.5", abs((e.values["STAT_ISTW_VVT"] ?? 0) - 22.6) < 0.01 && abs((e.values["STAT_SOLLW_VVT"] ?? 0) - 22.5) < 0.01,
              "\(String(describing: e.values["STAT_ISTW_VVT"])) \(String(describing: e.values["STAT_SOLLW_VVT"]))")
        check("Valvetronic limp-home 0", e.values["STAT_NOTL_VVT"] == 0)
        check("knock sensor 1 about 0.79 V", abs((e.values["STAT_NL_0"] ?? 0) - 0.786) < 0.01)
        check("signal list unique", Set(MiniSignals.all.map { $0.id }).count == MiniSignals.all.count)
        try engine.closeAll()
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
