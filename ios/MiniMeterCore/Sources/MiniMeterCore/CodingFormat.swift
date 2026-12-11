import Foundation

/// Reader for the coding data files (`<module>.C<index>`) and keyword lists (`SWT*.dat`): a small self-describing
/// table container. A file starts with a 15 byte header, then describes its tables as entries
/// `[kind u8][length u16][type u8][payload]` (type 3 = table name, 4 = field format, 5 = field names), then 5 bytes
/// of separator, then the records: `[length u8][table id u16][payload][trailer u8]`. Integers are little endian.
///
/// Field format letters: `B` byte, `W` 16 bit, `L` 32 bit, `S` text (zero terminated), `A` an operation element of
/// 6 bytes. `{x}` is a list with an 8 bit count, `(x)` a list with a 16 bit count.
public enum CodingField: Equatable, Sendable {
    case number(UInt32)
    case text(String)
    case numbers([UInt32])
    case texts([String])
    case raw([[UInt8]])

    public var number: UInt32? {
        switch self {
        case .number(let n): return n
        case .numbers(let l): return l.first
        default: return nil
        }
    }
    public var numbers: [UInt32] {
        switch self {
        case .number(let n): return [n]
        case .numbers(let l): return l
        default: return []
        }
    }
    public var text: String? { if case .text(let s) = self { return s } else { return nil } }
}

public struct CodingRecord: Sendable {
    public let table: String
    public let fields: [String: CodingField]
    public subscript(_ key: String) -> CodingField? { fields[key] }
}

public enum CodingFormatError: Error, CustomStringConvertible {
    case truncated(String)
    case unknownTable(UInt16)
    case badRecord(String)
    public var description: String {
        switch self {
        case .truncated(let w): return "Coding file is cut short (\(w))"
        case .unknownTable(let t): return "Coding file uses an undefined table \(t)"
        case .badRecord(let t): return "Coding file record of table \(t) does not match its format"
        }
    }
}

struct CodingTableDef {
    var name = ""
    var format: [(bracket: Character?, letter: Character)] = []
    var fieldNames: [String] = []
}

public enum CodingContainer {
    public static func parse(_ d: [UInt8]) throws -> [CodingRecord] {
        func u16(_ p: Int) -> Int { Int(d[p]) | Int(d[p + 1]) << 8 }
        var tables: [Int: CodingTableDef] = [:]
        var current = -1
        var p = 15
        while p + 4 <= d.count {
            let len = u16(p + 1)
            let type = d[p + 3]
            guard type >= 3 && type <= 5 else { break }
            guard p + 4 + len <= d.count else { throw CodingFormatError.truncated("schema") }
            let payload = Array(d[(p + 4)..<(p + 4 + len)])
            func zeroString(_ b: ArraySlice<UInt8>) -> String { String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
            switch type {
            case 3:
                guard payload.count >= 2 else { throw CodingFormatError.truncated("table name") }
                current = Int(payload[0]) | Int(payload[1]) << 8
                tables[current] = CodingTableDef(name: zeroString(payload[2...]))
            case 4:
                guard current >= 0 else { throw CodingFormatError.truncated("format") }
                tables[current]?.format = parseFormat(zeroString(payload[...]))
            default:
                guard current >= 0 else { throw CodingFormatError.truncated("field names") }
                tables[current]?.fieldNames = zeroString(payload[...]).split(separator: ",").map(String.init)
            }
            p += 4 + len
        }
        p += 5
        var records: [CodingRecord] = []
        while p < d.count {
            let len = Int(d[p])
            guard p + 3 + len + 1 <= d.count else { throw CodingFormatError.truncated("record") }
            let tid = u16(p + 1)
            guard let def = tables[tid] else { throw CodingFormatError.unknownTable(UInt16(tid)) }
            let payload = Array(d[(p + 3)..<(p + 3 + len)])
            guard let fields = decode(def, payload) else { throw CodingFormatError.badRecord(def.name) }
            records.append(CodingRecord(table: def.name, fields: fields))
            p += 3 + len + 1
        }
        return records
    }

    static func parseFormat(_ s: String) -> [(bracket: Character?, letter: Character)] {
        var out: [(Character?, Character)] = []
        let c = Array(s)
        var i = 0
        while i < c.count {
            if c[i] == "{" || c[i] == "(", i + 2 < c.count {
                out.append((c[i], c[i + 1]))
                i += 3
            } else {
                out.append((nil, c[i]))
                i += 1
            }
        }
        return out
    }

    private static func decode(_ def: CodingTableDef, _ d: [UInt8]) -> [String: CodingField]? {
        var p = 0
        var out: [String: CodingField] = [:]
        func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard p + n <= d.count else { return nil }
            defer { p += n }
            return d[p..<(p + n)]
        }
        func scalar(_ letter: Character) -> (UInt32?, String?, [UInt8]?)? {
            switch letter {
            case "B": return take(1).map { (UInt32($0.first!), nil, nil) }
            case "W": return take(2).map { s in (UInt32(s[s.startIndex]) | UInt32(s[s.startIndex + 1]) << 8, nil, nil) }
            case "L": return take(4).map { s in
                let b = Array(s)
                return (UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24, nil, nil)
            }
            case "A": return take(6).map { (nil, nil, Array($0)) }
            case "S":
                guard let end = d[p...].firstIndex(of: 0) else { return nil }
                let s = String(decoding: d[p..<end], as: UTF8.self)
                p = end + 1
                return (nil, s, nil)
            default: return nil
            }
        }
        for (index, item) in def.format.enumerated() {
            let name = index < def.fieldNames.count ? def.fieldNames[index] : "F\(index)"
            if let bracket = item.bracket {
                let count: Int
                if bracket == "{" { guard let b = take(1) else { return nil }; count = Int(b.first!) }
                else { guard let b = take(2) else { return nil }; count = Int(b[b.startIndex]) | Int(b[b.startIndex + 1]) << 8 }
                var nums: [UInt32] = [], texts: [String] = [], raws: [[UInt8]] = []
                for _ in 0..<count {
                    guard let v = scalar(item.letter) else { return nil }
                    if let n = v.0 { nums.append(n) } else if let t = v.1 { texts.append(t) } else if let r = v.2 { raws.append(r) }
                }
                out[name] = !texts.isEmpty ? .texts(texts) : (!raws.isEmpty ? .raw(raws) : .numbers(nums))
            } else {
                guard let v = scalar(item.letter) else { return nil }
                if let n = v.0 { out[name] = .number(n) } else if let t = v.1 { out[name] = .text(t) } else if let r = v.2 { out[name] = .raw([r]) }
            }
        }
        return p == d.count ? out : nil
    }
}
