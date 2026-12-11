import Foundation
@testable import MiniMeterCore

/// Coding files of the R56 (SGBD/R56_v74/daten): container format, option names, reading a module's coding.
func runCodingTests() -> Bool {
    let ecuDir = ProcessInfo.processInfo.environment["EDIABAS_R56_DIR"] ?? ecuSetDir("R56_v74", marker: "MVD1722.prg")
    let dataDir = URL(fileURLWithPath: ecuDir).deletingLastPathComponent().appendingPathComponent("daten")
    guard FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("KOMB56.C05").path) else {
        print("Coding: skipped (no coding files at \(dataDir.path))")
        return true
    }
    print("Coding files and reading coding:")
    var ok = true
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
        print("  \(cond ? "ok  " : "FAIL") \(name)\(cond ? "" : " " + detail())")
        if !cond { ok = false }
    }
    do {
        // every coding file and keyword list opens
        let names = try FileManager.default.contentsOfDirectory(atPath: dataDir.path).filter { $0.range(of: #"\.C[0-9A-F]{2}$"#, options: .regularExpression) != nil }
        var failed: [String] = []
        var optionCount = 0
        for n in names {
            do { optionCount += try CodingFile(contentsOf: dataDir.appendingPathComponent(n)).options.count } catch { failed.append("\(n): \(error)") }
        }
        check("all \(names.count) coding files parse (\(optionCount) options)", failed.isEmpty && names.count >= 100, "\(failed.prefix(3))")
        let library = CodingLibrary(directory: dataDir)
        check("keyword lists load", library.keywords.option(2389) == "GPS_UHR" && library.keywords.value(12) == "aktiv", "\(library.keywords.option(2389)) \(library.keywords.value(12))")

        // files match the coding index of each module of the car
        let expected: [(String, Int, String)] = [("komb56", 5, "KOMB56.C05"), ("mvd1722", 21, "MVD1722.C15"), ("frm_70", 53, "FRM3_R56.C35"),
                                                 ("cas", 9, "CAS3.C09"), ("dsc_56", 12, "DSC_56.C0C"), ("eps_56", 1, "EPS_R56.C01"),
                                                 ("acsm60", 69, "MRS6.C45"), ("champ2r", 22, "CHAMP2.C16")]
        for (variant, idx, file) in expected {
            let f = library.file(variant: variant, index: idx)
            check("\(variant) coding index \(idx) -> \(file)", f?.fileName == file && f?.index == idx, "\(String(describing: f?.fileName)) \(String(describing: f?.index))")
        }

        // a known file in detail
        guard let kombi = library.file(variant: "komb56", index: 5) else { check("KOMB56.C05 loads", false); return false }
        check("cluster: 13 blocks, block 3000 is 18 bytes 'Steuerung_Anzeige_1'", kombi.blocks.count == 13 && kombi.blocks.first == CodingBlock(number: 0x3000, size: 18, title: "Steuerung_Anzeige_1"))
        let gps = kombi.options.first { $0.fsw == 2389 }
        check("cluster option GPS_UHR: block 3000, byte 1, bit mask 01, values off/on", gps?.block == 0x3000 && gps?.offset == 1 && gps?.mask == 1 &&
              gps?.choices.map { library.keywords.value($0.pswID) } == ["nicht_aktiv", "aktiv"], "\(String(describing: gps))")

        // decoding bytes
        var block = [UInt8](repeating: 0, count: 18)
        block[1] = 0x01                            // GPS_UHR on
        let limit = kombi.options.first { library.keywords.option($0.fsw) == "WARNUNG_GESCHW_LIMIT" }
        if let l = limit { block[l.offset] = 120 }
        let rows = CodingDecoder.rows(file: kombi, keywords: library.keywords, blocks: [0x3000: block])
        check("decode: GPS_UHR reads 'aktiv', speed warning reads 120", rows.first { $0.name == "GPS_UHR" }?.value == "aktiv" && rows.first { $0.name == "WARNUNG_GESCHW_LIMIT" }?.value == "aktiv",
              "\(String(describing: rows.first { $0.name == "GPS_UHR" }?.value))")
        check("decode: mask bits are separate settings", rows.first { $0.name == "BC_DIGITAL_V" }?.value == "nicht_aktiv")

        // through the real stack with the simulated car
        let file = try SimFileResponder(contentsOf: kitRoot.appendingPathComponent("Tests/MiniMeterCoreTests/Golden/r56_car.sim"))
        let car = R56Car(recording: file, scenario: .ignitionOn)
        car.useCodingFiles(library)
        let sim = ElmSimulator()
        sim.responder = { t, p in car.respond(t, p) }
        let engine = DiagEngine(ecuPath: ecuDir)
        let adapter = ElmAdapter(transport: sim)
        engine.interface = adapter
        _ = try adapter.interfaceConnect()
        let reader = CodingReader(engine: engine)
        let index = try reader.codingIndex(address: 0x60, variant: "komb56")
        check("cluster coding index read from the car: 5", index == 5, "\(index)")
        let result = try reader.read(address: 0x60, variant: "komb56", file: kombi)
        check("all coding blocks of the cluster read", result.failures.isEmpty && result.blocks.count >= 10, "\(result.failures.prefix(2)) \(result.blocks.count)")
        let decoded = CodingDecoder.rows(file: kombi, keywords: library.keywords, blocks: result.blocks)
        check("cluster settings decoded (\(decoded.count))", decoded.count > 200 && decoded.allSatisfy { !$0.value.isEmpty })
        check("simulated cluster has GPS_UHR at its first listed value", decoded.first { $0.name == "GPS_UHR" }?.value == "nicht_aktiv")

        let dme = library.file(variant: "mvd1722", index: try reader.codingIndex(address: 0x12, variant: "mvd1722"))
        if let dme {
            let r = try reader.read(address: 0x12, variant: "mvd1722", file: dme)
            let rows = CodingDecoder.rows(file: dme, keywords: library.keywords, blocks: r.blocks)
            check("engine ECU coding read: \(rows.count) settings", r.failures.isEmpty && !rows.isEmpty, "\(r.failures.prefix(2))")
        } else { check("engine coding file found", false) }
        try engine.closeAll()
        try runCodingWriteTests(library: library, kombi: kombi, ecuDir: ecuDir, check: { check($0, $1, $2) })
    } catch {
        check("no exception", false, "\(error)")
    }
    return ok
}

/// Changing coding through the simulated car: plan, write, checksum, read back, restore, refusals.
func runCodingWriteTests(library: CodingLibrary, kombi: CodingFile, ecuDir: String, check checkDetailed: (String, Bool, String) -> Void) throws {
    func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") { checkDetailed(name, cond, cond ? "" : detail()) }
    let file = try SimFileResponder(contentsOf: kitRoot.appendingPathComponent("Tests/MiniMeterCoreTests/Golden/r56_car.sim"))
    let car = R56Car(recording: file, scenario: .ignitionOn)
    car.useCodingFiles(library)
    let sim = ElmSimulator()
    sim.responder = { t, p in car.respond(t, p) }
    let engine = DiagEngine(ecuPath: ecuDir)
    let adapter = ElmAdapter(transport: sim)
    engine.interface = adapter
    _ = try adapter.interfaceConnect()
    let reader = CodingReader(engine: engine)
    let writer = CodingWriter(engine: engine)

    let before = try reader.read(address: 0x60, variant: "komb56", file: kombi).blocks
    let rows = CodingDecoder.rows(file: kombi, keywords: library.keywords, blocks: before)
    guard let gps = rows.first(where: { $0.name == "GPS_UHR" }), let on = gps.option.choices.first(where: { library.keywords.value($0.pswID) == "aktiv" }) else {
        check("write test: GPS_UHR option found", false, ""); return
    }
    let change = CodingEditor.change(gps.option, to: on, current: gps.raw, keywords: library.keywords)
    check("change text: GPS_UHR nicht_aktiv -> aktiv", change.oldText == "nicht_aktiv" && change.newText == "aktiv", "\(change.oldText) -> \(change.newText)")
    let planned = CodingEditor.apply([change], to: before)
    let diffs = CodingEditor.diffs(old: before, new: planned)
    check("plan touches one block, one byte, only bit 0", diffs.count == 1 && diffs[0].changedOffsets == [1] && (diffs[0].old[1] ^ diffs[0].new[1]) == 0x01, "\(diffs.map { $0.changedOffsets })")

    // write
    let backup = CodingBackup(module: "Cluster", address: 0x60, variant: "komb56", codingIndex: 5, file: kombi.fileName, blocks: before)
    let report = try writer.apply(address: 0x60, variant: "komb56", file: kombi, current: before, diffs: diffs)
    check("write accepted and read back", report.ok, "\(report)")
    let after = car.codingBlock(address: 0x60, number: 0x3000) ?? []
    var xor: UInt8 = 0
    for b in after.dropFirst() { xor ^= b }
    check("module's checksum job filled byte 0 (XOR of the rest)", after.first == xor && after[1] & 1 == 1, "\(after)")
    check("every other byte unchanged", (2..<after.count).allSatisfy { after[$0] == before[0x3000]![$0] })
    let reread = CodingDecoder.rows(file: kombi, keywords: library.keywords, blocks: try reader.read(address: 0x60, variant: "komb56", file: kombi).blocks)
    check("the car now reports GPS_UHR aktiv", reread.first { $0.name == "GPS_UHR" }?.value == "aktiv")

    // coding changed behind our back: refuse
    var tampered = after; tampered[2] ^= 0x10
    car.setCodingBlock(address: 0x60, number: 0x3000, data: tampered)
    var refused = false
    do { _ = try writer.apply(address: 0x60, variant: "komb56", file: kombi, current: planned, diffs: [CodingBlockDiff(block: 0x3000, old: after, new: after)]) } catch { refused = true }
    check("a block that changed since it was read is not overwritten", refused && car.codingBlock(address: 0x60, number: 0x3000) == tampered)

    // restore the backup
    let restored = try writer.restore(backup, file: kombi)
    check("restore writes the saved block back", restored.ok && car.codingBlock(address: 0x60, number: 0x3000) == before[0x3000], "\(restored)")
    let again = try writer.restore(backup, file: kombi)
    check("restoring twice writes nothing", again.writtenBlocks.isEmpty && again.problems.isEmpty)

    // the backup survives a round trip through JSON
    let url = try backup.save(in: FileManager.default.temporaryDirectory.appendingPathComponent("coding-test"))
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    let loaded = try dec.decode(CodingBackup.self, from: Data(contentsOf: url))
    check("backup file round trip", loaded.blockData == before && loaded.codingIndex == 5)

    // a rejected write is reported, not hidden
    car.rejectCodingWrites = true
    let rejected = try writer.apply(address: 0x60, variant: "komb56", file: kombi, current: before, diffs: diffs)
    check("rejected write reported", !rejected.ok && !rejected.problems.isEmpty && car.codingBlock(address: 0x60, number: 0x3000) == before[0x3000], "\(rejected)")
    car.rejectCodingWrites = false

    // modules that stay read-only
    check("policy: cluster and engine ECU writable, FRM / key / airbag / DSC not", CodingPolicy.canWrite(variant: "komb56") && CodingPolicy.canWrite(variant: "mvd1722") &&
          !CodingPolicy.canWrite(variant: "frm_70") && !CodingPolicy.canWrite(variant: "cas") && !CodingPolicy.canWrite(variant: "acsm60") && !CodingPolicy.canWrite(variant: "dsc_56"))
    var frmRefused = false
    if let frm = library.file(variant: "frm_70", index: 53) {
        do { _ = try writer.apply(address: 0x72, variant: "frm_70", file: frm, current: [:], diffs: []) } catch { frmRefused = true }
    }
    check("writer refuses the FRM", frmRefused)
    try engine.closeAll()
}
