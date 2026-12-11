import Foundation

/// Interface that talks to nobody: it only records which ECU address a job tries to reach.
final class ProbeInterface: AdapterLink {
    let interfaceName = "PROBE"
    let interfaceType = "PROBE"
    let bmwFastProtocol = true
    weak var engine: DiagEngine?
    var commRepeats: UInt32 = 0
    var commParameter: [UInt32] = []
    var commAnswerLen: [Int16] = []
    var connected = true
    var targets: [UInt8] = []

    func interfaceConnect() throws -> Bool { true }
    func interfaceDisconnect() throws -> Bool { true }
    func interfaceReset() throws -> Bool { true }

    func transmitData(_ send: [UInt8]) throws -> [UInt8]? {
        if send.count >= 4 { targets.append(send[1]) }
        try engine?.setError(.EDIABAS_IFH_0009)
        return nil
    }
}

public enum EcuMap {
    /// ECU diagnostic address -> group SGBD files (e.g. 0x12 -> ["D_MOTOR.grp"]), found by running every group's
    /// identification job against a recording-only interface. Takes a few seconds for a full SGBD set.
    public static func build(ecuDir: String, progress: ((Int, Int) -> Void)? = nil) -> [UInt8: [String]] {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: ecuDir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".grp") }
            .sorted()
        let probe = ProbeInterface()
        let ed = DiagEngine(ecuPath: ecuDir)
        ed.interface = probe
        var map: [UInt8: [String]] = [:]
        for (i, f) in files.enumerated() {
            progress?(i, files.count)
            probe.targets = []
            ed.clearGroupMapping()
            _ = try? ed.resolveSgbdFile(f)
            if let t = probe.targets.first, t != 0xFF { map[t, default: []].append(f) }
        }
        try? ed.closeAll()
        progress?(files.count, files.count)
        return map
    }

    /// Address -> abbreviation(s) from the GROBNAME table of the vehicle level SGBDs in the set (e.g. 0x12 -> "DME/DDE").
    public static func ecuNames(ecuDir: String) -> [UInt8: String] {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: ecuDir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".prg") }
            .sorted()
        let ed = DiagEngine(ecuPath: ecuDir)
        ed.noInitForVJobs = true
        var names: [UInt8: String] = [:]
        for f in files {
            guard let list = try? readGrobname(ed, f) else { continue }
            for (a, n) in list where names[a] == nil { names[a] = n }
        }
        return names
    }

    private static func readGrobname(_ ed: DiagEngine, _ file: String) throws -> [(UInt8, String)]? {
        try ed.resolveSgbdFile(file)
        try ed.executeJob("_TABLES")
        guard let lines = try ed.tableLines("GROBNAME"), lines.count > 1 else { return nil }
        let adr = lines[0].firstIndex { $0.uppercased() == "ADR" } ?? 0
        let name = lines[0].firstIndex { $0.uppercased() == "GROBNAME" } ?? 1
        return lines.dropFirst().compactMap { row in
            guard row.count > max(adr, name) else { return nil }
            let v = ediStringToValue(row[adr])
            return v >= 0 && v <= 0xFF ? (UInt8(v), row[name]) : nil
        }
    }
}

public struct EcuScanResult: Identifiable, Sendable, Codable {
    public var id: UInt8 { address }
    public let address: UInt8
    public let name: String
    public var group: String
    public var variant: String
    public var faults: [Fault]
    /// History of past faults ("info memory", job IS_LESEN) where the ECU has one; survives workshop clears.
    public var infoFaults: [Fault] = []
    public var error: String?
    public var addressText: String { String(format: "0x%02X", address) }

    /// Engine control units: their fault memory is evidence, so it is never cleared as part of "clear all".
    public var isEngineEcu: Bool { address == 0x12 || address == 0x13 }
}

/// An ECU found by an earlier scan: lets a quick scan skip the search and the group identification.
public struct KnownEcu: Codable, Hashable, Sendable {
    public var address: UInt8
    public var name: String
    public var group: String
    public var variant: String
    public init(address: UInt8, name: String, group: String, variant: String) {
        self.address = address; self.name = name; self.group = group; self.variant = variant
    }
}

extension EcuScanResult {
    /// Only ECUs whose SGBD could be determined are worth remembering.
    public var known: KnownEcu? {
        variant.isEmpty ? nil : KnownEcu(address: address, name: name, group: group, variant: variant)
    }
}

/// Finds the ECUs that answer on the bus and reads their fault memories.
public final class VehicleScanner {
    private let engine: DiagEngine
    private let iface: ElmAdapter
    private let ecuDir: String
    private let map: [UInt8: [String]]
    private let names: [UInt8: String]

    public init(engine: DiagEngine, interface: ElmAdapter, ecuDir: String, map: [UInt8: [String]], names: [UInt8: String]) {
        self.engine = engine
        self.iface = interface
        self.ecuDir = ecuDir
        self.map = map
        self.names = names
    }

    /// Group files of an address, best candidates first: D_<abbreviation> matches, then other D_ names, numbered D_ names, G_ / H_.
    static func rankedGroups(address: UInt8, groups: [String], name: String) -> [String] {
        let tokens = name.uppercased().split(separator: "/").map(String.init)
        func rank(_ g: String) -> Int {
            let base = g.uppercased().replacingOccurrences(of: ".GRP", with: "")
            if tokens.contains(where: { base == "D_" + $0 }) { return 0 }
            if base.hasPrefix("D_") {
                let rest = base.dropFirst(2)
                return rest.allSatisfy({ $0.isHexDigit }) && rest.count == 4 ? 3 : 1
            }
            if base.hasPrefix("G_") { return 4 }
            return 5
        }
        return groups.sorted { (rank($0), $0) < (rank($1), $1) }
    }

    /// Addresses worth probing: the vehicle's ECU list when known, otherwise every address a group file talks to.
    public func candidateAddresses() -> [UInt8] {
        let known = names.keys.filter { map[$0] != nil }
        return (known.isEmpty ? Array(map.keys) : Array(known)).sorted()
    }

    /// Probes all candidate addresses and reads the fault memory of each ECU that answers.
    /// With `known` (from an earlier scan) only those ECUs are probed and their SGBD variant is opened directly.
    public func scan(known: [KnownEcu]? = nil, progress: @escaping (Double, String) -> Void, shouldStop: @escaping () -> Bool) -> [EcuScanResult] {
        // an aborted job (for example the live readings that were just stopped) leaves the adapter's cancel flag set,
        // which would make every probe fail at once
        _ = try? iface.transmitCancel(false)
        let knownByAddress = Dictionary((known ?? []).map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })
        let addresses = knownByAddress.isEmpty ? candidateAddresses() : knownByAddress.keys.sorted()
        var present: [UInt8] = []
        for (i, a) in addresses.enumerated() {
            if shouldStop() { return [] }
            progress(0.5 * Double(i) / Double(max(addresses.count, 1)), String(format: "Looking for ECUs… 0x%02X %@", a, names[a] ?? ""))
            if iface.probeEcu(address: a) { present.append(a) }
        }

        var results: [EcuScanResult] = []
        for (i, a) in present.enumerated() {
            if shouldStop() { break }
            let name = names[a] ?? String(format: "ECU 0x%02X", a)
            progress(0.5 + 0.5 * Double(i) / Double(max(present.count, 1)), "Reading \(name)…")
            results.append(readEcu(address: a, name: name, known: knownByAddress[a]))
        }
        progress(1, "Done")
        return results
    }

    private func openGroup(address: UInt8, name: String) -> (group: String, variant: String)? {
        DiagEngine.clearSharedData()
        engine.requestInitialisation()
        let groups = Self.rankedGroups(address: address, groups: map[address] ?? [], name: name)
        for g in groups.prefix(5) {
            do {
                engine.clearGroupMapping()
                try engine.resolveSgbdFile(g)
                if engine.sgbdFileName.lowercased().hasSuffix(".prg") {
                    let variant = ((engine.sgbdFileName as NSString).deletingPathExtension)
                    return (g, variant)
                }
            } catch {
                engine.log(.info, "scan: group \(g) failed: \(error)")
                continue
            }
        }
        return nil
    }

    /// Opens the remembered variant SGBD directly; false if it is not usable any more (then the group search takes over).
    private func openKnown(_ k: KnownEcu) -> Bool {
        DiagEngine.clearSharedData()
        engine.requestInitialisation()
        do {
            try engine.resolveSgbdFile(k.variant + ".prg")
            return true
        } catch { return false }
    }

    private func readEcu(address: UInt8, name: String, known: KnownEcu? = nil) -> EcuScanResult {
        var r = EcuScanResult(address: address, name: name, group: "", variant: "", faults: [], error: nil)
        let group: String
        let variant: String
        if let k = known, openKnown(k) {
            group = k.group
            variant = k.variant
        } else if let (g, v) = openGroup(address: address, name: name) {
            group = g
            variant = v
        } else {
            r.error = "No matching SGBD found"
            return r
        }
        r.group = group
        r.variant = variant
        do {
            engine.argString = ""
            engine.resultsRequests = ""
            try engine.executeJob("FS_LESEN")
            let sets = engine.resultSets ?? []
            r.faults = FaultReader.parse(sets)
            if !FaultReader.isOkay(sets) && r.faults.isEmpty { r.error = "The ECU did not report its fault memory" }
            if engine.isJobExisting("IS_LESEN") {
                engine.argString = ""
                if (try? engine.executeJob("IS_LESEN")) != nil {
                    r.infoFaults = FaultReader.parse(engine.resultSets ?? [])
                }
            }
        } catch let e as DiagException {
            r.error = e.code.text
        } catch {
            r.error = "\(error)"
        }
        return r
    }

    /// Conditions at the time a fault occurred (job FS_LESEN_DETAIL), as name/value rows. Nil if the ECU cannot be read.
    public func detail(_ ecu: EcuScanResult, code: Int64) -> [(name: String, value: String)]? {
        DiagEngine.clearSharedData()
        engine.requestInitialisation()
        guard (ecu.known.map { openKnown($0) } ?? false) || openGroup(address: ecu.address, name: ecu.name) != nil else { return nil }
        do {
            engine.argString = String(code)
            engine.resultsRequests = ""
            try engine.executeJob("FS_LESEN_DETAIL")
        } catch { return nil }
        var rows: [(String, String)] = []
        for set in (engine.resultSets ?? []).dropFirst() {
            for key in set.keys.sorted() where !key.hasPrefix("_TEL") && key != "JOB_STATUS" && !key.hasSuffix("_EINH") && !key.hasSuffix("_INFO") {
                guard let r = set[key] else { continue }
                var text: String
                switch r.value {
                case .int(let i): text = "\(i)"
                case .double(let d): text = String(format: "%g", d)
                case .string(let t): text = t
                case .bytes(let b): text = b.map { String(format: "%02X", $0) }.joined(separator: " ")
                }
                if let unit = set[key.replacingOccurrences(of: "_WERT", with: "_EINH")]?.value.asString, !unit.isEmpty, unit != "-" { text += " " + unit }
                rows.append((key.replacingOccurrences(of: "_WERT", with: ""), text))
            }
        }
        return rows
    }

    /// Clears the fault memory of one ECU found by `scan`.
    public func clear(_ ecu: EcuScanResult) -> Bool {
        do {
            DiagEngine.clearSharedData()
            engine.requestInitialisation()
            engine.clearGroupMapping()
            try engine.resolveSgbdFile(ecu.group)
            engine.argString = ""
            engine.resultsRequests = ""
            try engine.executeJob("FS_LOESCHEN")
            return FaultReader.isOkay(engine.resultSets ?? [])
        } catch { return false }
    }

    /// Re-reads one ECU (after clearing).
    public func reread(_ ecu: EcuScanResult) -> EcuScanResult {
        readEcu(address: ecu.address, name: ecu.name, known: ecu.known)
    }
}
