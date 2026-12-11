import Foundation

// MARK: model

public struct CodingBlock: Hashable, Sendable {
    public let number: Int
    public let size: Int
    public let title: String
}

/// One value an option can take: the keyword that names it and the bytes it stands for.
public struct CodingChoice: Hashable, Sendable {
    public let pswID: UInt16
    public let value: [UInt8]
}

/// One setting of a module: where it sits in the coding data and which values it can have.
public struct CodingOption: Identifiable, Hashable, Sendable {
    public var id: String { "\(fsw)-\(block)-\(offset)-\(mask)" }
    public let fsw: UInt16
    public let block: Int
    public let offset: Int
    public let size: Int
    public let mask: UInt8
    /// ASCII code of the display unit in the file: 'h' hexadecimal number, 'a' text.
    public let unit: UInt8
    public var choices: [CodingChoice]
    /// A free number instead of a list of choices.
    public let direct: Bool
}

public struct CodingFile: Sendable {
    public let fileName: String
    public let index: Int
    public let blocks: [CodingBlock]
    public let options: [CodingOption]

    public init(contentsOf url: URL) throws {
        let data = try [UInt8](Data(contentsOf: url))
        let records = try CodingContainer.parse(data)
        fileName = url.lastPathComponent
        var idx = 0
        var blocks: [CodingBlock] = []
        var options: [CodingOption] = []
        for r in records {
            switch r.table {
            case "SGID_CODIERINDEX":
                idx = Int(r["WERT"]?.number ?? 0)
            case "CODIERDATENBLOCK":
                blocks.append(CodingBlock(number: Int(r["BLOCKNR"]?.number ?? 0), size: Int(r["BYTEADR"]?.number ?? 0), title: r["BEZEICHNUNG"]?.text ?? ""))
            case "PARZUWEISUNG_FSW", "PARZUWEISUNG_DIR":
                let direct = r.table == "PARZUWEISUNG_DIR"
                let unit = direct ? UInt8(truncatingIfNeeded: r["EINHEIT"]?.number ?? 0) : UInt8(truncatingIfNeeded: r["EINHEIT"]?.numbers.first ?? 0)
                options.append(CodingOption(fsw: UInt16(truncatingIfNeeded: r["FSW"]?.number ?? 0), block: Int(r["BLOCKNR"]?.number ?? 0),
                                            offset: Int(r["WORTADR"]?.number ?? 0), size: Int(r["BYTEADR"]?.number ?? 1),
                                            mask: UInt8(truncatingIfNeeded: r["MASKE"]?.numbers.first ?? 0xFF), unit: unit, choices: [], direct: direct))
            case "PARZUWEISUNG_PSW1":
                guard !options.isEmpty, !options[options.count - 1].direct else { continue }
                options[options.count - 1].choices.append(CodingChoice(pswID: UInt16(truncatingIfNeeded: r["PSW"]?.number ?? 0),
                                                                         value: (r["DATUM"]?.numbers ?? []).map { UInt8(truncatingIfNeeded: $0) }))
            default: break
            }
        }
        index = idx
        self.blocks = blocks
        self.options = options
    }
}

// MARK: keyword names

/// The names behind the numbers in a coding file (option names and value names).
public final class CodingKeywords: @unchecked Sendable {
    private var fsw: [UInt16: String] = [:]
    private var psw: [UInt16: String] = [:]

    public init(directory: URL) {
        func load(_ file: String) -> [UInt16: String] {
            guard let data = try? [UInt8](Data(contentsOf: directory.appendingPathComponent(file))),
                  let records = try? CodingContainer.parse(data) else { return [:] }
            var out: [UInt16: String] = [:]
            for r in records where r.table == "SWT_EINTRAG" {
                if let id = r["KEYID"]?.number, let word = r["KEYWORD"]?.text { out[UInt16(truncatingIfNeeded: id)] = word }
            }
            return out
        }
        fsw = load("SWTFSW10.dat")
        psw = load("SWTPSW10.dat")
    }

    public func option(_ id: UInt16) -> String { fsw[id] ?? "FSW_\(id)" }
    public func value(_ id: UInt16) -> String { psw[id] ?? "PSW_\(id)" }
    public var isEmpty: Bool { fsw.isEmpty }
}

// MARK: finding the file for a module

public final class CodingLibrary: @unchecked Sendable {
    public let directory: URL
    public let keywords: CodingKeywords
    private var cache: [String: CodingFile] = [:]
    private let lock = NSLock()

    public init(directory: URL) {
        self.directory = directory
        keywords = CodingKeywords(directory: directory)
    }

    /// Prefix of the coding file names for the SGBD variants of the R56.
    static let prefixes: [String: [String]] = [
        "komb56": ["KOMB56"], "mvd1722": ["MVD1722"], "mevd1722": ["MVD1722"], "frm_70": ["FRM3_R56", "FRM2_R56"], "cas": ["CAS3"],
        "cas3": ["CAS3"], "dsc_56": ["DSC_56"], "eps_56": ["EPS_R56"], "ihka56": ["IHKA_R56", "IHKA_R60"], "ihks56": ["IHKS_R56", "IHKS_R60"],
        "ihs_56": ["IHS_R56", "IHS_R60"], "acsm60": ["MRS6"], "champ2r": ["CHAMP2"], "champ2rg": ["CHAMP2"], "champ2rs": ["CHAMP2"],
        "cidr_70": ["CID_R56"], "cid_90": ["CID_R56"], "amphh2": ["AMPHH2"], "amph56": ["AMPH56"], "szl_56": ["SZL_R56"], "pgs_56": ["PGS56"],
        "pdc_87": ["PDC_E87"], "cvm_57": ["CVM_R57"], "speg56": ["SPEG"], "zbe_56": ["ZBE_R56"],
    ]

    /// Whether coding files are known for this SGBD variant.
    public static func supports(variant: String) -> Bool { prefixes[variant.lowercased()] != nil }

    /// The coding file of an SGBD variant (for example "komb56") at the coding index the module reports.
    public func file(variant: String, index: Int) -> CodingFile? {
        let suffix = String(format: ".C%02X", index)
        var names = (Self.prefixes[variant.lowercased()] ?? []).map { $0 + suffix }
        if names.isEmpty, let all = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            // not a known module: use the only file with that index whose name resembles the variant
            let stem = variant.lowercased().filter { $0.isLetter || $0.isNumber }
            names = all.filter { $0.uppercased().hasSuffix(suffix.uppercased()) }
                .filter { name in
                    let base = name.lowercased().filter { $0.isLetter || $0.isNumber }
                    return base.hasPrefix(String(stem.prefix(4))) || stem.hasPrefix(String(base.prefix(4)))
                }
        }
        for n in names {
            let url = directory.appendingPathComponent(n)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            lock.lock(); defer { lock.unlock() }
            if let c = cache[n] { return c }
            if let f = try? CodingFile(contentsOf: url) { cache[n] = f; return f }
        }
        return nil
    }
}

// MARK: reading the values

public struct CodingRow: Identifiable, Hashable, Sendable {
    public let id: String
    public let group: String
    /// Keyword of the option as in the file.
    public let name: String
    /// What the coding currently says: the name of the matching choice, or the number.
    public let value: String
    /// Names of the other values the option can have.
    public let alternatives: [String]
    public let raw: [UInt8]
    /// The value matched one of the listed choices.
    public let recognised: Bool
    public let option: CodingOption
}

public enum CodingDecoder {
    static func shift(_ mask: UInt8) -> Int { mask == 0 ? 0 : mask.trailingZeroBitCount }

    /// Value of an option in the block data as the bytes the file's choices are written in.
    public static func rawValue(_ o: CodingOption, in block: [UInt8]) -> [UInt8]? {
        guard o.offset >= 0, o.offset + max(o.size, 1) <= block.count else { return nil }
        if o.size <= 1 { return [(block[o.offset] & o.mask) >> UInt8(shift(o.mask))] }
        return Array(block[o.offset..<(o.offset + o.size)])
    }

    public static func rows(file: CodingFile, keywords: CodingKeywords, blocks: [Int: [UInt8]]) -> [CodingRow] {
        let titles = Dictionary(file.blocks.map { ($0.number, $0.title) }, uniquingKeysWith: { a, _ in a })
        var rows: [CodingRow] = []
        for o in file.options {
            guard let data = blocks[o.block], let raw = rawValue(o, in: data) else { continue }
            let match = o.choices.first { $0.value == raw }
            let name = keywords.option(o.fsw)
            let value: String
            if let m = match, !keywords.value(m.pswID).lowercased().hasPrefix("wert_") {
                value = keywords.value(m.pswID)
            } else {
                value = display(raw, unit: o.unit)
            }
            rows.append(CodingRow(id: o.id, group: titles[o.block] ?? String(format: "%04X", o.block), name: name, value: value,
                                  alternatives: o.choices.map { keywords.value($0.pswID) }, raw: raw,
                                  recognised: match != nil, option: o))
        }
        return rows
    }

    static func display(_ raw: [UInt8], unit: UInt8) -> String {
        if unit == 0x61, raw.allSatisfy({ $0 == 0 || ($0 >= 0x20 && $0 < 0x7F) }) {
            return String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        if raw.count == 1 { return "\(raw[0])" }
        if raw.count <= 4 { return "\(raw.reduce(0) { $0 << 8 | Int($1) })" }
        return raw.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}

// MARK: reading from the car

/// Reads the coding data of a module with the standard jobs `C_CI_LESEN` and `C_C_LESEN`. Read-only.
public final class CodingReader {
    private let runner: EcuJobRunner
    public init(engine: DiagEngine) { runner = EcuJobRunner(engine: engine) }

    /// The coding index the module reports.
    public func codingIndex(address: UInt8, variant: String?) throws -> Int {
        try runner.open(address: address, variant: variant)
        let sets = try runner.run("C_CI_LESEN")
        guard let n = sets.dropFirst().compactMap({ $0["ID_COD_INDEX"]?.value.asInt }).first else { throw DiagFailure("The module did not report its coding index") }
        return Int(n)
    }

    /// Buffer for the job C_C_LESEN: header of 21 bytes, `count` placeholder bytes, end marker.
    static func readBuffer(block: Int, count: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 22 + count)
        b[0] = 1                       // data
        b[1] = 1                       // byte wide
        b[3] = 1                       // block addressing
        b[13] = UInt8(count & 0xFF); b[14] = UInt8(count >> 8)
        b[18] = UInt8(block & 0xFF); b[19] = UInt8((block >> 8) & 0xFF)
        b[b.count - 1] = 3
        return b
    }

    /// Reads one block (the module must be opened with `open` first).
    public func readBlock(_ block: CodingBlock) throws -> [UInt8] {
        let sets = try runner.run("C_C_LESEN", binary: Self.readBuffer(block: block.number, count: block.size))
        guard let set = sets.dropFirst().first, set["JOB_STATUS"]?.value.asString == "OKAY",
              case .bytes(let buffer)? = set["CODIER_DATEN"]?.value, buffer.count >= 21 + block.size else {
            let status = sets.dropFirst().first?["JOB_STATUS"]?.value.asString ?? "no answer"
            throw DiagFailure("Block \(String(format: "%04X", block.number)): \(status)")
        }
        return Array(buffer[21..<(21 + block.size)])
    }

    /// Reads the blocks that the file's options use. Blocks that cannot be read are listed in `failures`.
    public func read(address: UInt8, variant: String?, file: CodingFile) throws -> (blocks: [Int: [UInt8]], failures: [String]) {
        try runner.open(address: address, variant: variant)
        var out: [Int: [UInt8]] = [:]
        var failures: [String] = []
        let used = Set(file.options.map { $0.block })
        for b in file.blocks where used.contains(b.number) && b.size > 0 && b.size <= 252 {
            do { out[b.number] = try readBlock(b) } catch { failures.append((error as? DiagFailure)?.description ?? "\(error)") }
        }
        return (out, failures)
    }
}


/// A copy of a module's coding data as read from the car, kept so that any later change can be undone.
public struct CodingBackup: Codable, Sendable {
    public var module: String
    public var address: UInt8
    public var variant: String
    public var codingIndex: Int
    public var file: String
    public var date: Date
    /// Block number (hex) -> data (hex)
    public var blocks: [String: String]

    public init(module: String, address: UInt8, variant: String, codingIndex: Int, file: String, date: Date = Date(), blocks: [Int: [UInt8]]) {
        self.module = module; self.address = address; self.variant = variant; self.codingIndex = codingIndex; self.file = file; self.date = date
        self.blocks = Dictionary(uniqueKeysWithValues: blocks.map { (String(format: "%04X", $0.key), $0.value.map { String(format: "%02X", $0) }.joined()) })
    }

    public var blockData: [Int: [UInt8]] {
        var out: [Int: [UInt8]] = [:]
        for (k, v) in blocks {
            guard let n = Int(k, radix: 16) else { continue }
            var bytes: [UInt8] = []
            var i = v.startIndex
            while i < v.endIndex, let j = v.index(i, offsetBy: 2, limitedBy: v.endIndex), let b = UInt8(v[i..<j], radix: 16) { bytes.append(b); i = j }
            out[n] = bytes
        }
        return out
    }

    /// Writes the backup as JSON into `directory`; returns the file.
    public func save(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let url = directory.appendingPathComponent("\(variant)-C\(String(format: "%02X", codingIndex))-\(f.string(from: date)).json")
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try enc.encode(self).write(to: url)
        return url
    }
}
