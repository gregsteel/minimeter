import Foundation
@testable import MiniMeterCore

func runAnalysisTests() -> Bool {
    print("Fault analysis, history and report:")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    func fault(_ code: Int64, _ text: String, presence: Int, warning: Int, symptom: String = "") -> Fault {
        Fault(code: code, location: text, symptom: symptom, presence: "", warning: "", ready: "", hex: [], presenceCode: presence, warningCode: warning)
    }
    func ecu(_ addr: UInt8, _ name: String, faults: [Fault] = [], info: [Fault] = []) -> EcuScanResult {
        var r = EcuScanResult(address: addr, name: name, group: "", variant: name.lowercased(), faults: faults, error: nil)
        r.infoFaults = info
        return r
    }

    let results = [
        ecu(0x12, "DME", faults: [fault(1, "Boost control", presence: 0x23, warning: 0x31)],
            info: [fault(11610, "VANOS intake", presence: 0x20, warning: 0x31)]),
        ecu(0x72, "FRM", faults: [fault(43200, "Rear fog light", presence: 0x21, warning: 0x30)]),
        ecu(0x73, "CID", faults: [fault(42098, "Videoverbindung: LVDS-Lock fehlt", presence: 0x21, warning: 0x30)]),
        ecu(0x62, "HU", faults: [fault(7, "Kommunikation mit CID gestört", presence: 0x23, warning: 0x30)]),
        ecu(0x29, "DSC"),
    ]
    let snap = ScanSnapshot(date: Date(timeIntervalSince1970: 1_700_000_000), vehicle: "Mini R56", results: results)

    func sev(_ code: Int64, _ info: Bool = false) -> FaultSeverity? { snap.findings.first { $0.code == code && $0.inInfoMemory == info }?.severity }
    check("present + lamp = warning", sev(1) == .warning)
    check("stored only", sev(43200) == .stored)
    check("present without lamp", sev(7) == .present)
    check("info memory = history", sev(11610, true) == .history)
    check("most serious first", snap.findings.first?.code == 1, "\(snap.findings.map { $0.code })")
    check("grouped by system", Set(snap.bySystem.map { $0.system }) == [.engine, .body, .infotainment], "\(snap.bySystem.map { $0.system })")
    check("engine group first", snap.bySystem.first?.system == .engine)
    check("present count", snap.presentCount == 2, "\(snap.presentCount)")

    let insights = FaultInsights.analyse(snap)
    check("communication hint across ECUs", insights.contains { $0.title.hasPrefix("Communication faults in 2") }, insights.map { $0.title }.joined(separator: " | "))
    check("warning lamp hint", insights.contains { $0.title.contains("warning lamp") })
    check("history hint", insights.contains { $0.title.contains("Intermittent") })

    // compare with a later scan: boost fault gone, a new one in the DSC
    let later = ScanSnapshot(date: Date(timeIntervalSince1970: 1_700_100_000), vehicle: "Mini R56", results: [
        ecu(0x12, "DME", info: [fault(11610, "VANOS intake", presence: 0x20, warning: 0x31)]),
        ecu(0x72, "FRM", faults: [fault(43200, "Rear fog light", presence: 0x21, warning: 0x30)]),
        ecu(0x29, "DSC", faults: [fault(9, "Wheel speed sensor", presence: 0x23, warning: 0x31)]),
    ])
    let diff = ScanDiff(from: snap, to: later)
    check("diff: new", diff.new.map { $0.code } == [9], "\(diff.new.map { $0.code })")
    check("diff: gone", Set(diff.gone.map { $0.code }) == [1, 42098, 7], "\(diff.gone.map { $0.code })")
    check("diff: unchanged", Set(diff.unchanged.map { $0.code }) == [43200, 11610], "\(diff.unchanged.map { $0.code })")

    let report = ScanReport.text(later, diff: diff)
    check("report mentions car, fault and change", report.contains("Mini R56") && report.contains("Wheel speed sensor") && report.contains("1 new"), report)

    // history on disk
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scanhist-\(UUID().uuidString)")
    let history = ScanHistory(directory: dir)
    history.save(snap)
    history.save(later)
    let loaded = history.all()
    check("history keeps both scans in order", loaded.count == 2 && loaded.last?.findings.count == later.findings.count && loaded.first?.vehicle == "Mini R56")
    check("history round trip keeps severity", loaded.first?.findings.first?.severity == .warning)
    try? FileManager.default.removeItem(at: dir)
    return ok
}
