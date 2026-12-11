import Foundation

/// What an ECU says about itself (job IDENT).
public struct EcuIdentity: Identifiable, Sendable, Codable, Hashable {
    public var id: UInt8 { address }
    public let address: UInt8
    public let name: String
    public let variant: String
    /// Label/value pairs in display order.
    public var fields: [Field]
    public var error: String?

    public struct Field: Sendable, Codable, Hashable {
        public let label: String
        public let value: String
    }

    public var addressText: String { String(format: "0x%02X", address) }
    public func value(_ label: String) -> String? { fields.first { $0.label == label }?.value }

    public var text: String {
        var out = "\(name) (\(addressText), \(variant))\n"
        if let e = error { out += "  \(e)\n" }
        for f in fields { out += "  \(f.label): \(f.value)\n" }
        return out
    }
}

public enum IdentityData {
    static let labels: [(key: String, label: String)] = [
        ("ID_BMW_NR", "Part number"), ("ID_HW_NR", "Hardware"), ("ID_SW_NR", "Software"),
        ("ID_SW_NR_FSV", "Software (flash)"), ("ID_SW_NR_OSV", "Software (OS)"), ("ID_SW_NR_MCV", "Software (MC)"),
        ("ID_DATUM", "Date"), ("ID_PROG_DATUM", "Programming date"), ("ID_LIEF_TEXT", "Supplier"),
        ("ID_COD_INDEX", "Coding index"), ("ID_DIAG_INDEX", "Diagnostic index"), ("ID_VAR_INDEX", "Variant index"),
    ]

    /// Builds the display fields from the result sets of IDENT. Unset placeholders (255.255.255) are left out.
    public static func fields(_ sets: [ResultSet]) -> [EcuIdentity.Field] {
        guard let set = sets.dropFirst().first(where: { $0["JOB_STATUS"] != nil || !$0.isEmpty }) else { return [] }
        var out: [EcuIdentity.Field] = []
        for (key, label) in labels {
            guard let r = set[key] else { continue }
            let text: String
            switch r.value {
            case .int(let i): text = "\(i)"
            case .double(let d): text = String(format: "%g", d)
            case .string(let s): text = s
            case .bytes(let b): text = b.map { String(format: "%02X", $0) }.joined(separator: " ")
            }
            let t = text.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t == "255.255.255" || t == "0" && key == "ID_PROG_DATUM" { continue }
            out.append(.init(label: label, value: t))
        }
        return out
    }
}

public final class IdentityReader {
    private let runner: EcuJobRunner
    public init(engine: DiagEngine) { runner = EcuJobRunner(engine: engine) }

    public func read(_ ecu: KnownEcu, shouldStop: () -> Bool = { false }) -> EcuIdentity {
        var result = EcuIdentity(address: ecu.address, name: ecu.name, variant: ecu.variant, fields: [], error: nil)
        do {
            try runner.open(address: ecu.address, variant: ecu.variant)
            result.fields = IdentityData.fields(try runner.run("IDENT"))
            if result.fields.isEmpty { result.error = "The ECU gave no identification." }
        } catch {
            result.error = (error as? DiagFailure)?.description ?? "\(error)"
        }
        return result
    }

    public func readAll(_ ecus: [KnownEcu], progress: (Int, Int) -> Void = { _, _ in }, shouldStop: () -> Bool = { false }) -> [EcuIdentity] {
        var out: [EcuIdentity] = []
        for (i, e) in ecus.enumerated() {
            if shouldStop() { break }
            progress(i, ecus.count)
            out.append(read(e))
        }
        return out.sorted { $0.address < $1.address }
    }
}

public enum IdentityReport {
    public static func text(_ ids: [EcuIdentity], vehicle: String, date: Date = Date()) -> String {
        var out = "\(vehicle) - control unit identification\n\(date.formatted(date: .abbreviated, time: .shortened))\n\n"
        for id in ids { out += id.text + "\n" }
        return out
    }
}
