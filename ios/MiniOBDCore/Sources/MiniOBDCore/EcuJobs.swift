import Foundation

/// Runs jobs of a specific ECU: opens its description file (the remembered variant, or found through its group file).
public final class EcuJobRunner {
    private let engine: DiagEngine

    public init(engine: DiagEngine) { self.engine = engine }

    /// Group files tried when no variant is known yet (R56 addresses).
    public static let defaultGroups: [UInt8: String] = [0x12: "D_MOTOR.grp", 0x60: "D_KOMBI.grp", 0x72: "D_KBM.grp",
                                                         0x29: "D_DSC.grp", 0x40: "D_CAS.grp", 0x78: "D_KLIMA.grp"]

    /// Selects the ECU: `variant` (e.g. "mvd1722") when known, else the group file of the address.
    public func open(address: UInt8, variant: String?) throws {
        DiagEngine.clearSharedData()
        engine.requestInitialisation()
        if let v = variant, !v.isEmpty {
            try engine.resolveSgbdFile(v + ".prg")
            return
        }
        guard let group = Self.defaultGroups[address] else { throw DiagFailure("No ECU file known for address \(String(format: "0x%02X", address))") }
        engine.clearGroupMapping()
        try engine.resolveSgbdFile(group)
        guard engine.sgbdFileName.lowercased().hasSuffix(".prg") else { throw DiagFailure("The ECU was not identified") }
    }

    /// Runs one job and returns its result sets (set 0 is the system set).
    public func run(_ job: String, args: String = "", binary: [UInt8]? = nil) throws -> [ResultSet] {
        // setting one kind of argument replaces the other
        if let binary { engine.argBinary = binary } else { engine.argString = args }
        engine.resultsRequests = ""
        try engine.executeJob(job)
        return engine.resultSets ?? []
    }

    public func jobExists(_ job: String) -> Bool {
        (try? engine.openCurrentFile()) != nil && engine.isJobExisting(job)
    }
}

extension Array where Element == ResultSet {
    /// Flattens result sets (without the system set) to display rows: name, value text, unit.
    public func rows(skipping hidden: (String) -> Bool = { $0.hasPrefix("_TEL") || $0 == "JOB_STATUS" }) -> [(name: String, value: String)] {
        var out: [(String, String)] = []
        for set in dropFirst() {
            for key in set.keys.sorted() where !hidden(key) && !key.hasSuffix("_EINH") && !key.hasSuffix("_INFO") {
                guard let r = set[key] else { continue }
                var text: String
                switch r.value {
                case .int(let i): text = "\(i)"
                case .double(let d): text = String(format: "%g", d)
                case .string(let t): text = t
                case .bytes(let b): text = b.map { String(format: "%02X", $0) }.joined(separator: " ")
                }
                let unitKey = key.hasSuffix("_WERT") ? String(key.dropLast(5)) + "_EINH" : key + "_EINH"
                if let unit = set[unitKey]?.value.asString, !unit.isEmpty, unit != "-" { text += " " + unit }
                let name = key.hasSuffix("_WERT") ? String(key.dropLast(5)) : key
                out.append((name, text))
            }
        }
        return out
    }
}
