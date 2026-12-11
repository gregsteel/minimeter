import Foundation

/// A wanted change of one option: `value` is written in the same bytes the file lists for its choices.
public struct CodingChange: Identifiable, Hashable, Sendable {
    public var id: String { option.id }
    public let option: CodingOption
    public let name: String
    public let oldText: String
    public let newText: String
    public let value: [UInt8]

    public init(option: CodingOption, name: String, oldText: String, newText: String, value: [UInt8]) {
        self.option = option; self.name = name; self.oldText = oldText; self.newText = newText; self.value = value
    }
}

/// What a plan does to one block of coding data.
public struct CodingBlockDiff: Hashable, Sendable {
    public let block: Int
    public let old: [UInt8]
    public let new: [UInt8]
    public var changedOffsets: [Int] { (0..<min(old.count, new.count)).filter { old[$0] != new[$0] } }
}

public enum CodingPolicy {
    /// Modules whose coding the app is allowed to change. The body module (FRM), key module (CAS), airbag unit and
    /// brake/steering modules stay read-only: a wrong value there can leave the car unusable or unsafe.
    public static let writable: Set<String> = ["komb56", "mvd1722"]

    public static func canWrite(variant: String) -> Bool { writable.contains(variant.lowercased()) }
}

public enum CodingEditor {
    /// Puts the values of `changes` into the blocks (bit fields keep their other bits).
    public static func apply(_ changes: [CodingChange], to blocks: [Int: [UInt8]]) -> [Int: [UInt8]] {
        var out = blocks
        for c in changes {
            let o = c.option
            guard var data = out[o.block], o.offset >= 0, o.offset + max(o.size, 1) <= data.count else { continue }
            if o.size <= 1, let v = c.value.first {
                let sh = UInt8(CodingDecoder.shift(o.mask))
                data[o.offset] = (data[o.offset] & ~o.mask) | ((v << sh) & o.mask)
            } else {
                for (i, v) in c.value.prefix(o.size).enumerated() { data[o.offset + i] = v }
            }
            out[o.block] = data
        }
        return out
    }

    public static func diffs(old: [Int: [UInt8]], new: [Int: [UInt8]]) -> [CodingBlockDiff] {
        new.keys.sorted().compactMap { k in
            guard let o = old[k], let n = new[k], o != n else { return nil }
            return CodingBlockDiff(block: k, old: o, new: n)
        }
    }

    /// The change that sets `option` to `choice`, described with the keyword names.
    public static func change(_ option: CodingOption, to choice: CodingChoice, current: [UInt8], keywords: CodingKeywords) -> CodingChange {
        let old = option.choices.first { $0.value == current }
        return CodingChange(option: option, name: keywords.option(option.fsw),
                            oldText: old.map { keywords.value($0.pswID) } ?? CodingDecoder.display(current, unit: option.unit),
                            newText: keywords.value(choice.pswID), value: choice.value)
    }
}

public struct CodingWriteReport: Sendable {
    public var writtenBlocks: [Int] = []
    /// Blocks that read back exactly as written.
    public var verifiedBlocks: [Int] = []
    public var problems: [String] = []
    public var ok: Bool { problems.isEmpty && writtenBlocks == verifiedBlocks && !writtenBlocks.isEmpty }
}

/// Writes coding data with the standard job `C_C_AUFTRAG` (write, then read back), after the module's own checksum
/// job where it has one. Every write is checked by reading the block again.
public final class CodingWriter {
    private let runner: EcuJobRunner
    private let reader: CodingReader
    public init(engine: DiagEngine) {
        runner = EcuJobRunner(engine: engine)
        reader = CodingReader(engine: engine)
    }

    /// Buffer for the write jobs: the read buffer with the new data in place.
    static func writeBuffer(block: Int, data: [UInt8]) -> [UInt8] {
        var b = CodingReader.readBuffer(block: block, count: data.count)
        b.replaceSubrange(21..<(21 + data.count), with: data)
        return b
    }

    /// New block data with the module's checksum filled in, when the module has a checksum job.
    func withChecksum(block: Int, data: [UInt8]) throws -> [UInt8] {
        guard runner.jobExists("C_CHECKSUMME") else { return data }
        let sets = try runner.run("C_CHECKSUMME", binary: Self.writeBuffer(block: block, data: data))
        guard let set = sets.dropFirst().first, set["JOB_STATUS"]?.value.asString == "OKAY", case .bytes(let out)? = set["OUT_BUFFER"]?.value,
              out.count >= 21 + data.count else { throw DiagFailure("The module's checksum job failed") }
        return Array(out[21..<(21 + data.count)])
    }

    /// Writes the planned blocks. `current` is what the user saw: if a block differs now, nothing is written.
    public func apply(address: UInt8, variant: String, file: CodingFile, current: [Int: [UInt8]], diffs: [CodingBlockDiff]) throws -> CodingWriteReport {
        guard CodingPolicy.canWrite(variant: variant) else { throw DiagFailure("Coding of this module is read-only in this app") }
        var report = CodingWriteReport()
        try runner.open(address: address, variant: variant)
        // nothing may have changed since the user looked
        for d in diffs {
            guard let b = file.blocks.first(where: { $0.number == d.block }) else { throw DiagFailure("Unknown block \(String(format: "%04X", d.block))") }
            let now = try reader.readBlock(b)
            guard now == d.old else { throw DiagFailure("The coding of block \(String(format: "%04X", d.block)) changed since it was read. Read it again.") }
        }
        for d in diffs {
            let data = try withChecksum(block: d.block, data: d.new)
            let sets = try runner.run("C_C_AUFTRAG", binary: Self.writeBuffer(block: d.block, data: data))
            guard let set = sets.dropFirst().first, set["JOB_STATUS"]?.value.asString == "OKAY" else {
                let status = sets.dropFirst().first?["JOB_STATUS"]?.value.asString ?? "no answer"
                report.problems.append("Block \(String(format: "%04X", d.block)) was not accepted (\(status))")
                break
            }
            report.writtenBlocks.append(d.block)
            let b = file.blocks.first { $0.number == d.block }!
            if (try? reader.readBlock(b)) == data { report.verifiedBlocks.append(d.block) }
            else { report.problems.append("Block \(String(format: "%04X", d.block)) does not read back as written") }
        }
        return report
    }

    /// Puts a backup's blocks back exactly as they were (no checksum recalculation: the backup has its own).
    public func restore(_ backup: CodingBackup, file: CodingFile) throws -> CodingWriteReport {
        guard CodingPolicy.canWrite(variant: backup.variant) else { throw DiagFailure("Coding of this module is read-only in this app") }
        var report = CodingWriteReport()
        try runner.open(address: backup.address, variant: backup.variant)
        for (number, data) in backup.blockData.sorted(by: { $0.key < $1.key }) {
            guard let b = file.blocks.first(where: { $0.number == number }) else { continue }
            if let now = try? reader.readBlock(b), now == data { continue }   // already as in the backup
            let sets = try runner.run("C_C_AUFTRAG", binary: Self.writeBuffer(block: number, data: data))
            guard sets.dropFirst().first?["JOB_STATUS"]?.value.asString == "OKAY" else {
                report.problems.append("Block \(String(format: "%04X", number)) was not accepted")
                break
            }
            report.writtenBlocks.append(number)
            if (try? reader.readBlock(b)) == data { report.verifiedBlocks.append(number) }
            else { report.problems.append("Block \(String(format: "%04X", number)) does not read back as saved") }
        }
        return report
    }
}
