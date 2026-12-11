import Foundation

/// Which part of the car an ECU belongs to (for grouping faults).
public enum CarSystem: String, Codable, CaseIterable, Sendable {
    case engine = "Engine and exhaust"
    case transmission = "Transmission"
    case chassis = "Brakes, steering and suspension"
    case safety = "Airbags and safety"
    case body = "Body, lights and comfort"
    case climate = "Climate"
    case infotainment = "Infotainment and displays"
    case network = "Gateway and network"
    case other = "Other"

    /// R56 diagnostic addresses.
    public static func of(address: UInt8) -> CarSystem {
        switch address {
        case 0x12, 0x13, 0x17, 0x1B, 0x1E: return .engine
        case 0x18, 0x19: return .transmission
        case 0x20, 0x29, 0x30, 0x22, 0x23, 0x2A: return .chassis
        case 0x01, 0x05...0x0A: return .safety
        case 0x00, 0x10: return .network
        case 0x40, 0x41, 0x42, 0x43, 0x44, 0x46, 0x56, 0x60, 0x65, 0x66, 0x67, 0x6D, 0x70, 0x71, 0x72: return .body
        case 0x78, 0x38: return .climate
        case 0x34, 0x35, 0x36, 0x37, 0x3B, 0x3C, 0x3F, 0x47, 0x62, 0x63, 0x73, 0x92, 0x9B, 0xA0: return .infotainment
        default: return .other
        }
    }
}

public enum FaultSeverity: Int, Comparable, Codable, Sendable {
    case history = 0      // only in the info memory
    case stored = 1       // stored, not present now
    case present = 2      // present now
    case warning = 3      // present now and lights a warning lamp

    public static func < (a: FaultSeverity, b: FaultSeverity) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .history: return "History"
        case .stored: return "Stored"
        case .present: return "Present"
        case .warning: return "Present, warning lamp"
        }
    }
}

/// One fault of one ECU, classified and ready to show, compare or put in a report.
public struct FaultFinding: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(ecuAddress)-\(code)-\(inInfoMemory ? "i" : "f")" }
    public let ecuAddress: UInt8
    public let ecuName: String
    public let variant: String
    public let code: Int64
    public let location: String
    public let symptom: String
    public let severity: FaultSeverity
    public let inInfoMemory: Bool

    public var system: CarSystem { CarSystem.of(address: ecuAddress) }
    public var codeText: String { String(format: "0x%04X", code) }

    public init(ecu: EcuScanResult, fault: Fault, inInfoMemory: Bool) {
        ecuAddress = ecu.address
        ecuName = ecu.name
        variant = ecu.variant
        code = fault.code
        location = fault.location
        symptom = fault.symptom
        self.inInfoMemory = inInfoMemory
        if inInfoMemory {
            severity = .history
        } else {
            let present = ((fault.presenceCode ?? 0x21) & 0x02) != 0
            let lamp = ((fault.warningCode ?? 0x30) & 0x01) != 0
            severity = present ? (lamp ? .warning : .present) : .stored
        }
    }
}

public struct ScanSnapshot: Codable, Sendable, Identifiable {
    public var id: Date { date }
    public let date: Date
    public let vehicle: String
    public let ecuCount: Int
    public let findings: [FaultFinding]

    public init(date: Date = Date(), vehicle: String, results: [EcuScanResult]) {
        self.date = date
        self.vehicle = vehicle
        ecuCount = results.count
        var list: [FaultFinding] = []
        for r in results {
            list += r.faults.map { FaultFinding(ecu: r, fault: $0, inInfoMemory: false) }
            list += r.infoFaults.map { FaultFinding(ecu: r, fault: $0, inInfoMemory: true) }
        }
        findings = list.sorted { ($0.severity, $1.ecuAddress) > ($1.severity, $0.ecuAddress) }
    }

    /// Faults grouped by car system, most serious system first.
    public var bySystem: [(system: CarSystem, findings: [FaultFinding])] {
        let grouped = Dictionary(grouping: findings, by: { $0.system })
        return grouped.map { ($0.key, $0.value) }
            .sorted { ($0.1.map { $0.severity }.max() ?? .history, $1.0.rawValue) > ($1.1.map { $0.severity }.max() ?? .history, $0.0.rawValue) }
    }

    public var presentCount: Int { findings.filter { $0.severity >= .present }.count }
}

public struct ScanDiff: Sendable {
    public let new: [FaultFinding]
    public let gone: [FaultFinding]
    public let unchanged: [FaultFinding]
    public var isEmpty: Bool { new.isEmpty && gone.isEmpty }

    public init(from old: ScanSnapshot, to new: ScanSnapshot) {
        let oldIds = Set(old.findings.map { $0.id })
        let newIds = Set(new.findings.map { $0.id })
        self.new = new.findings.filter { !oldIds.contains($0.id) }
        self.gone = old.findings.filter { !newIds.contains($0.id) }
        self.unchanged = new.findings.filter { oldIds.contains($0.id) }
    }
}

/// Observations across ECUs that point to a common cause. Heuristics on the fault texts, phrased as hints.
public struct FaultInsight: Identifiable, Sendable {
    public var id: String { title }
    public let title: String
    public let detail: String
}

public enum FaultInsights {
    private static let commKeywords = ["kommunikation", "bus", "can-", "can ", "lin ", "lin-", "botschaft", "lvds", "most", "timeout", "signal", "verbindung"]
    private static let supplyKeywords = ["unterspannung", "spannungsversorgung", "versorgungsspannung", "überspannung", "klemme 30", "batterie"]

    static func matches(_ f: FaultFinding, _ words: [String]) -> Bool {
        let t = (f.location + " " + f.symptom).lowercased()
        return words.contains { t.contains($0) }
    }

    public static func analyse(_ snap: ScanSnapshot) -> [FaultInsight] {
        let current = snap.findings.filter { !$0.inInfoMemory }
        var out: [FaultInsight] = []

        let comm = current.filter { matches($0, commKeywords) }
        let commEcus = Set(comm.map { $0.ecuAddress })
        if commEcus.count >= 2 {
            out.append(FaultInsight(title: "Communication faults in \(commEcus.count) ECUs",
                                    detail: "Several modules report missing signals or bus problems (" + comm.map { $0.ecuName }.uniqued().joined(separator: ", ") +
                                    "). Check one cause first: a module that dropped off the bus, a bus wiring or connector fault, or low battery voltage, and clear and re-scan before chasing each code."))
        }

        let supply = current.filter { matches($0, supplyKeywords) }
        if !supply.isEmpty {
            out.append(FaultInsight(title: "Supply voltage related",
                                    detail: "\(supply.count) fault(s) mention voltage or battery. Low battery voltage during the scan causes false faults in many modules: check battery state and charge, then clear and re-scan."))
        }

        let lamps = current.filter { $0.severity == .warning }
        if !lamps.isEmpty {
            out.append(FaultInsight(title: "Faults that light a warning lamp",
                                    detail: lamps.map { "\($0.ecuName) \($0.codeText)" }.joined(separator: ", ") + "."))
        }

        let history = snap.findings.filter { $0.inInfoMemory }
        if !history.isEmpty {
            out.append(FaultInsight(title: "Intermittent faults in the history",
                                    detail: "\(history.count) past fault(s) are still in an info memory, even if the fault memory is empty. They can explain symptoms that come and go. Keep them for the workshop."))
        }
        return out
    }
}

extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

public enum ScanReport {
    /// Plain text report to keep or send to a workshop.
    public static func text(_ snap: ScanSnapshot, diff: ScanDiff? = nil) -> String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        var t = "Fault report - \(snap.vehicle)\n\(df.string(from: snap.date))\n\(snap.ecuCount) ECUs checked, \(snap.findings.count) entries\n"
        for (system, findings) in snap.bySystem {
            t += "\n\(system.rawValue)\n"
            for f in findings {
                t += "  \(f.ecuName) (\(String(format: "0x%02X", f.ecuAddress))) \(f.codeText)  [\(f.severity.label)]\n    \(f.location)\n"
                if !f.symptom.isEmpty { t += "    \(f.symptom)\n" }
            }
        }
        if snap.findings.isEmpty { t += "\nNo faults.\n" }
        let insights = FaultInsights.analyse(snap)
        if !insights.isEmpty {
            t += "\nObservations\n"
            for i in insights { t += "  - \(i.title): \(i.detail)\n" }
        }
        if let d = diff {
            t += "\nSince the previous scan: \(d.new.count) new, \(d.gone.count) gone, \(d.unchanged.count) unchanged\n"
            for f in d.new { t += "  new: \(f.ecuName) \(f.codeText) \(f.location)\n" }
            for f in d.gone { t += "  gone: \(f.ecuName) \(f.codeText) \(f.location)\n" }
        }
        return t
    }
}

/// Keeps past scans as JSON files (newest last).
public final class ScanHistory {
    private let dir: URL

    public init(directory: URL) {
        dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func save(_ snap: ScanSnapshot) {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.timeZone = TimeZone(identifier: "UTC")
        let url = dir.appendingPathComponent("scan-\(f.string(from: snap.date)).json")
        if let data = try? encoder.encode(snap) { try? data.write(to: url) }
    }

    public func all() -> [ScanSnapshot] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.compactMap { try? decoder.decode(ScanSnapshot.self, from: Data(contentsOf: $0)) }
    }

    public func latest() -> ScanSnapshot? { all().last }
}
