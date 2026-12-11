import Foundation
@testable import MiniMeterCore

/// Model of the engine ECU's service (CBS) memory: read with `22 10 01`, written with `2E 10 01 ...`.
final class ServiceMemoryEcu {
    struct Record { var id: UInt8; var remaining: Int; var unit: UInt8; var count: UInt8; var avail: UInt8
                    var wayK: UInt8 = 0xFF; var month: UInt8 = 0; var year: UInt8 = 0; var months: UInt8 = 0xFF }
    var records: [Record] = []
    var writes: [[UInt8]] = []
    var rejectWrites = false

    func respond(_ target: UInt8, _ p: [UInt8]) -> [SimEcuAnswer]? {
        guard target == 0x12, p.count >= 3, p[1] == 0x10, p[2] == 0x01 else { return nil }
        func ans(_ b: [UInt8]) -> [SimEcuAnswer] { [SimEcuAnswer(source: 0x12, payload: b)] }
        switch p[0] {
        case 0x22:
            var out: [UInt8] = [0x62, 0x10, 0x01]
            for r in records {
                out += [r.id, UInt8(r.remaining >> 8 & 0xFF), UInt8(r.remaining & 0xFF), r.unit, r.count, r.avail, r.wayK,
                        r.month, r.year, r.months, 0, 0]
            }
            return ans(out)
        case 0x2E:
            writes.append(p)
            if rejectWrites { return ans([0x7F, 0x2E, 0x31]) }
            // 2E 10 01 <n> <id> <avail> <count> ...
            if p.count >= 7, let i = records.firstIndex(where: { $0.id == p[4] }) {
                if p[5] != 0xFF { records[i].avail = p[5] }
                if p[6] == 31 { records[i].count = min(records[i].count + 1, 30) } else if p[6] != 0xFF { records[i].count = p[6] }
                if p[5] == 100 { records[i].remaining = records[i].unit == 1 ? 1500 : records[i].remaining }
            }
            return ans([0x6E, 0x10, 0x01])
        default: return nil
        }
    }
}

func runServiceTests() -> Bool {
    let dir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    guard FileManager.default.fileExists(atPath: dir + "/MVD1722.prg") else {
        print("Service: skipped (no ECU set at \(dir))")
        return true
    }
    print("Service (CBS read / reset, MVD1722):")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        let model = ServiceMemoryEcu()
        model.records = [
            .init(id: 0x01, remaining: 320, unit: 1, count: 3, avail: 21, wayK: 20, months: 24),           // oil: 3200 km left
            .init(id: 0x02, remaining: 0x0640, unit: 1, count: 1, avail: 80),                              // front pads: 16000 km
            .init(id: 0x06, remaining: 0xFFF6, unit: 1, count: 0, avail: 0),                               // rear pads: overdue by 100 km
            .init(id: 0x20, remaining: 40, unit: 2, count: 255, avail: 255, month: 11, year: 26),           // inspection: 40 days, 11/2026
            .init(id: 0x08, remaining: 70, unit: 0, count: 255, avail: 255),                               // battery 70 %
        ]
        let sim = ElmSimulator()
        sim.responder = { t, p in model.respond(t, p) }
        let engine = DiagEngine(ecuPath: dir)
        engine.interface = ElmAdapter(transport: sim)
        let reader = ServiceReader(engine: engine)
        let items = try reader.read(address: 0x12, ecuName: "Engine", variant: "MVD1722")
        check("five items", items.count == 5, "\(items.map { $0.key })")
        let oil = items.first { $0.key == "Oel" }
        check("oil 3200 km left", oil?.remainingKm == 3200, "\(String(describing: oil))")
        check("oil availability 21 %, 3 services", oil?.availability == 21 && oil?.serviceCount == 3)
        check("oil interval 20000 km / 24 months", oil?.intervalKm == 20000 && oil?.intervalMonths == 24)
        check("front pads 16000 km", items.first { $0.key == "Br_v" }?.remainingKm == 16000)
        check("rear pads overdue", items.first { $0.key == "Br_h" }?.remainingKm == -100 && items.first { $0.key == "Br_h" }?.urgency == 2)
        let tuv = items.first { $0.key == "TUV" }
        check("inspection 40 days, due 11/2026", tuv?.remainingDays == 40 && tuv?.dueText == "11/2026", "\(String(describing: tuv))")
        check("not-reported availability is nil", tuv?.availability == nil && tuv?.serviceCount == nil)
        check("battery in percent", items.first { $0.key == "Batt" }?.remainingPercent == 70)
        check("urgency colours", oil?.urgency == 0 || oil?.urgency == 1)

        let (before, after) = try reader.reset(oil!, variant: "MVD1722")
        check("reset read before", before.remainingKm == 3200)
        check("reset sent one write", model.writes.count == 1, "\(model.writes)")
        check("reset write is for oil", model.writes.first.map { $0.prefix(5).map { $0 } } == [0x2E, 0x10, 0x01, 0x01, 0x01], "\(model.writes)")
        check("availability back to 100 %", after?.availability == 100, "\(String(describing: after))")
        check("service count +1", after?.serviceCount == 4, "\(String(describing: after?.serviceCount))")
        check("remaining restored", after?.remainingKm == 15000, "\(String(describing: after?.remainingKm))")

        // an item the ECU does not report is not written
        let bogus = ServiceItem(address: 0x12, ecuName: "Engine", code: 0x03, key: "Brfl", title: "Brake fluid", remainingKm: nil,
                                remainingDays: nil, remainingPercent: nil, availability: nil, serviceCount: nil, dueMonth: nil,
                                dueYear: nil, intervalKm: nil, intervalMonths: nil)
        let writesBefore = model.writes.count
        var refused = false
        do { _ = try reader.reset(bogus, variant: "MVD1722") } catch { refused = true }
        check("unknown item refused without writing", refused && model.writes.count == writesBefore)

        // a rejected write is an error, not a silent success
        model.rejectWrites = true
        var failed = false
        do { _ = try reader.reset(items.first { $0.key == "Br_v" }!, variant: "MVD1722") } catch { failed = true }
        check("rejected write reported", failed)
        try engine.closeAll()

        // the real answers of the 2011 R56 (engine ECU holds oil, the cluster holds brake fluid and vehicle check)
        func bytes(_ s: String) -> [UInt8] { s.split(separator: " ").compactMap { UInt8($0, radix: 16) } }
        let real: [UInt8: [UInt8]] = [
            0x12: bytes("62 10 01 01 0D F9 01 09 62 25 0A 1C 18 00 00"),
            0x60: bytes("62 10 01 03 80 00 F1 E7 62 00 FA DC 18 00 FF 11 05 82 F1 ED 5E 0F FA DB 0C 00 FF"),
        ]
        let sim2 = ElmSimulator()
        sim2.responder = { t, p in p == [0x22, 0x10, 0x01] ? real[t].map { [SimEcuAnswer(source: t, payload: $0)] } : nil }
        let engine2 = DiagEngine(ecuPath: dir)
        engine2.interface = ElmAdapter(transport: sim2)
        let reader2 = ServiceReader(engine: engine2)
        let dme = try reader2.read(address: 0x12, ecuName: "Engine", variant: "MVD1722")
        let kombi = try reader2.read(address: 0x60, ecuName: "Instrument cluster", variant: "KOMB56")
        let oilReal = dme.first { $0.key == "Oel" }
        check("real DME: oil 35770 km, 98 %, 9 services, due 10/2028", oilReal?.remainingKm == 35770 && oilReal?.availability == 98 &&
              oilReal?.serviceCount == 9 && oilReal?.dueText == "10/2028", "\(String(describing: oilReal))")
        check("real DME: oil interval 37000 km / 24 months", oilReal?.intervalKm == 37000 && oilReal?.intervalMonths == 24)
        let fluid = kombi.first { $0.key == "Brfl" }
        check("real cluster: brake fluid has no distance, 98 %, due 10/2028", fluid?.remainingKm == nil && fluid?.availability == 98 &&
              fluid?.dueText == "10/2028" && fluid?.urgency == 0, "\(String(describing: fluid))")
        let check11 = kombi.first { $0.key == "Sic" }
        check("real cluster: vehicle check 14100 km, 94 %, 13 services", check11?.remainingKm == 14100 && check11?.availability == 94 &&
              check11?.serviceCount == 13, "\(String(describing: check11))")
        check("real cluster: vehicle check every 15000 km / 12 months", check11?.intervalKm == 15000 && check11?.intervalMonths == 12)
        try engine2.closeAll()
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}
