import SwiftUI
import MiniMeterCore

/// Reading of a module's coding. Nothing here writes to the car.
struct CodingHomeView: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        List {
            if session.codingLibrary == nil {
                Section {
                    Label("Coding files not found", systemImage: "folder.badge.questionmark")
                    Text("Choose the ECU set's top folder (the one that contains both `ecu` and `daten`) on the Setup tab.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if session.codingModules.isEmpty {
                Section {
                    Text("Run a full scan on the Faults tab first, so the control units are known.").foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(session.codingModules, id: \.address) { ecu in
                        NavigationLink {
                            CodingModuleView(ecu: ecu)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ecu.name)
                                Text(String(format: "0x%02X · %@", ecu.address, ecu.variant)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Control units")
                } footer: {
                    Text("Reading is safe. Each read saves a backup copy of the coding in the app's Documents folder (coding-backups).")
                }
            }
        }
        .navigationTitle("Coding")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { CodingLogView() } label: { Label("Changes", systemImage: "clock.arrow.circlepath") }
            }
        }
    }
}

struct CodingModuleView: View {
    @EnvironmentObject var session: DiagnosticSession
    let ecu: KnownEcu
    @State private var search = ""
    @State private var changedOnly = false

    private var result: DiagnosticSession.CodingResult? {
        session.codingResult.flatMap { $0.ecu.address == ecu.address ? $0 : nil }
    }

    private func filtered(_ rows: [CodingRow]) -> [CodingRow] {
        let q = search.lowercased()
        return rows.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.value.lowercased().contains(q) || $0.group.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if let r = result {
                Section {
                    LabeledContent("Coding data", value: r.fileName)
                    LabeledContent("Settings read", value: "\(r.rows.count)")
                    if let b = r.backup { LabeledContent("Backup saved", value: b.lastPathComponent).font(.footnote) }
                    ForEach(r.failures, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                }
                let rows = filtered(r.rows)
                if session.canWriteCoding {
                    Section {
                        Label("Changes are enabled for this module. Tap a setting to change it; nothing is written until you review and confirm.", systemImage: "pencil")
                            .font(.footnote)
                    }
                }
                ForEach(Dictionary(grouping: rows, by: { $0.group }).keys.sorted(), id: \.self) { group in
                    Section(group) {
                        ForEach(rows.filter { $0.group == group }) { row in
                            if session.canWriteCoding, !row.option.direct, !row.option.choices.isEmpty {
                                NavigationLink { CodingChoiceView(row: row) } label: { CodingRowView(row: row) }
                            } else {
                                CodingRowView(row: row)
                            }
                        }
                    }
                }
            } else if session.busy {
                HStack { ProgressView(); Text(session.codingStatus.isEmpty ? "Reading…" : session.codingStatus).padding(.leading, 8) }
            } else {
                Section {
                    Button { Task { await session.readCoding(ecu) } } label: { Label("Read coding", systemImage: "arrow.down.doc") }
                        .disabled(!session.isConnected)
                } footer: {
                    Text("Reads the coding data of \(ecu.name) and shows each setting by name. Nothing is changed.")
                }
            }
        }
        .navigationTitle(ecu.name)
        .searchable(text: $search, prompt: "Setting name or value")
        .safeAreaInset(edge: .bottom) {
            if !session.pendingCoding.isEmpty {
                NavigationLink { CodingReviewView() } label: {
                    Label("Review \(session.pendingCoding.count) change\(session.pendingCoding.count == 1 ? "" : "s")", systemImage: "list.bullet.clipboard")
                        .frame(maxWidth: .infinity).padding().background(Color.accentColor).foregroundStyle(.white)
                }
            }
        }
        .toolbar {
            if result != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await session.readCoding(ecu) } } label: { Label("Read again", systemImage: "arrow.clockwise") }
                        .disabled(session.busy || !session.isConnected)
                }
            }
        }
    }
}

struct CodingRowView: View {
    @EnvironmentObject var session: DiagnosticSession
    let row: CodingRow

    private var pending: CodingChange? { session.pendingCoding.first { $0.option.id == row.option.id } }

    private static func readable(_ keyword: String) -> String {
        if let g = JobNameGlossary.english(keyword) { return g }
        let t = keyword.replacingOccurrences(of: "_", with: " ").lowercased()
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    fileprivate func value(_ v: String) -> String {
        switch v.lowercased() {
        case "aktiv": return "On"
        case "nicht_aktiv": return "Off"
        default: return v.hasPrefix("wert_") ? v : Self.readable(v)
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.readable(row.name)).font(.subheadline)
                Text(row.name).font(.caption2.monospaced()).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let p = pending {
                    Text("\(value(p.oldText)) → \(value(p.newText))").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                } else {
                    Text(value(row.value)).font(.subheadline.weight(.semibold)).foregroundStyle(row.recognised ? Color.primary : Color.orange)
                }
                if !row.alternatives.isEmpty {
                    Text(row.alternatives.map(value).joined(separator: " / ")).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}


/// Pick the new value of one setting.
struct CodingChoiceView: View {
    @EnvironmentObject var session: DiagnosticSession
    @Environment(\.dismiss) private var dismiss
    let row: CodingRow

    private func name(_ c: CodingChoice) -> String {
        let n = session.codingLibrary?.keywords.value(c.pswID) ?? "\(c.pswID)"
        switch n.lowercased() {
        case "aktiv": return "On"
        case "nicht_aktiv": return "Off"
        default: return n.hasPrefix("wert_") ? "Value " + c.value.map { String($0) }.joined(separator: ",") : n.replacingOccurrences(of: "_", with: " ")
        }
    }

    var body: some View {
        List {
            Section {
                Text(row.name).font(.footnote.monospaced())
                Text("Now: \(row.value)").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Change to") {
                ForEach(row.option.choices, id: \.self) { c in
                    Button {
                        session.stageCoding(row, c)
                        dismiss()
                    } label: {
                        HStack {
                            Text(name(c))
                            Spacer()
                            if c.value == row.raw { Text("current").font(.caption).foregroundStyle(.secondary) }
                            else if session.pendingCoding.contains(where: { $0.option.id == row.option.id && $0.value == c.value }) {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Change setting")
    }
}

/// The last step before anything is written: what changes, how, and the checks.
struct CodingReviewView: View {
    @EnvironmentObject var session: DiagnosticSession
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    private var result: DiagnosticSession.CodingResult? { session.codingResult }

    private var diffs: [CodingBlockDiff] {
        guard let r = result else { return [] }
        return CodingEditor.diffs(old: r.blocks, new: CodingEditor.apply(session.pendingCoding, to: r.blocks))
    }

    private func hex(_ b: [UInt8], marking: [Int]) -> String {
        b.enumerated().map { String(format: marking.contains($0.offset) ? "[%02X]" : "%02X", $0.element) }.joined(separator: " ")
    }

    var body: some View {
        List {
            Section("Changes") {
                ForEach(session.pendingCoding) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.name.replacingOccurrences(of: "_", with: " ").capitalized).font(.subheadline)
                        Text("\(c.oldText) → \(c.newText)").font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                    }
                    .swipeActions { Button("Remove", role: .destructive) { session.pendingCoding.removeAll { $0.id == c.id } } }
                }
            }
            Section("What is written") {
                ForEach(diffs, id: \.block) { d in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(format: "Block %04X", d.block)).font(.caption.weight(.semibold))
                        Text("was  " + hex(d.old, marking: d.changedOffsets)).font(.caption2.monospaced())
                        Text("new  " + hex(d.new, marking: d.changedOffsets)).font(.caption2.monospaced())
                    }
                }
                Text("The module's checksum byte is recalculated by the module's own job, so it can differ from the line above.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Before you continue") {
                Label("Ignition on, engine off, charger connected or battery above 12.5 V", systemImage: "bolt.car")
                Label("Keep the phone close to the adapter and do not close the app", systemImage: "iphone.radiowaves.left.and.right")
                Label("A copy of the current coding is saved first and \"Undo\" puts it back", systemImage: "arrow.uturn.backward")
            }.font(.footnote)

            if let report = session.codingWriteReport {
                Section("Result") {
                    if report.ok { Label("Written and read back correctly", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                    ForEach(report.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                    if session.codingWriteBackup != nil {
                        Button("Undo: put the previous coding back", role: .destructive) { Task { await session.restoreCoding() } }
                            .disabled(session.busy)
                    }
                }
            }

            if !session.pendingCoding.isEmpty {
                Section {
                    TextField("Type WRITE to confirm", text: $typed).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Write to the car", role: .destructive) {
                        Task { await session.writeCoding(); typed = "" }
                    }
                    .disabled(typed.uppercased() != "WRITE" || session.busy || !session.isConnected)
                    Button("Discard changes") { session.clearPendingCoding(); dismiss() }
                }
            }
            if session.busy { HStack { ProgressView(); Text(session.codingStatus).padding(.leading, 8) } }
        }
        .navigationTitle("Review changes")
    }
}

struct CodingLogView: View {
    @EnvironmentObject var session: DiagnosticSession
    var body: some View {
        List(session.codingLog) { e in
            VStack(alignment: .leading, spacing: 3) {
                Text(e.module).font(.headline)
                ForEach(e.changes, id: \.self) { Text($0).font(.subheadline) }
                Text(e.result).font(.footnote).foregroundStyle(e.result.hasPrefix("PROBLEM") || e.result.hasPrefix("not") ? Color.red : Color.green)
                Text(e.time.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Coding changes")
        .overlay { if session.codingLog.isEmpty { ContentUnavailableView("No changes yet", systemImage: "clock") } }
    }
}
