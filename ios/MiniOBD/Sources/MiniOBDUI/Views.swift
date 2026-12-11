import SwiftUI
import MiniOBDCore
import UniformTypeIdentifiers

public struct RootView: View {
    @StateObject private var session = DiagnosticSession()
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        TabView {
            NavigationStack { LiveHostView() }
                .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }
            NavigationStack { FaultsHomeView() }
                .tabItem { Label("Faults", systemImage: "exclamationmark.triangle") }
            NavigationStack { ServiceView() }
                .tabItem { Label("Service", systemImage: "oilcan") }
            NavigationStack { ToolView() }
                .tabItem { Label("Diagnostics", systemImage: "wrench.and.screwdriver") }
            NavigationStack { SetupView() }
                .tabItem { Label("Setup", systemImage: "gearshape") }
        }
        .onAppear { session.appBecameActive() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { session.appBecameActive() } else if phase == .background { session.appWentToBackground() }
        }
        .environmentObject(session)
        .environmentObject(session.translator)
        .background {
            #if canImport(Translation)
            if #available(iOS 18.0, macOS 15.0, *) { TranslationHost(store: session.translator) }
            #endif
        }
        .alert("Error", isPresented: Binding(get: { session.errorMessage != nil }, set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "")
        }
    }
}

// MARK: adapter

struct AdapterView: View {
    @EnvironmentObject var session: DiagnosticSession
    @EnvironmentObject var translator: TranslationStore
    @State private var pickingFolder = false
    @State private var nameDraft = ""
    @State private var naming: Naming = .none

    enum Naming: Equatable {
        case none
        case add(URL)
        case rename(UUID)

        var title: String {
            switch self {
            case .add: return "Name this ECU set"
            case .rename: return "Rename ECU set"
            case .none: return ""
            }
        }
    }

    private var adapters: [BleDevice] { session.devices.filter { $0.looksLikeAdapter } }
    private var others: [BleDevice] { session.devices.filter { !$0.looksLikeAdapter } }

    private func deviceRow(_ d: BleDevice) -> some View {
        Button {
            Task { await session.connect(d) }
        } label: {
            HStack {
                Text(d.name)
                Spacer()
                Text("\(d.rssi) dBm").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(session.isConnected)
    }

    var body: some View {
        List {
            Section("Status") {
                switch session.state {
                case .disconnected: Label("Not connected", systemImage: "circle")
                case .scanning: Label("Scanning…", systemImage: "magnifyingglass")
                case .connecting(let n): Label("Connecting to \(n)…", systemImage: "arrow.triangle.2.circlepath")
                case .reconnecting(let n):
                    Label("Connection to \(n) lost - reconnecting…", systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.orange)
                    Button("Stop trying", role: .destructive) { session.disconnect() }
                case .connected(let n):
                    Label("Connected: \(n)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Disconnect", role: .destructive) { session.disconnect() }
                }
            }

            if let name = session.lastAdapterName {
                Section {
                    Toggle("Connect automatically to \(name)", isOn: Binding(get: { session.autoConnect }, set: { session.autoConnect = $0 }))
                    Button("Forget this adapter", role: .destructive) { session.forgetAdapter() }
                } footer: {
                    Text("Only while the app is open: it connects when the adapter comes into range.")
                }
            }

            Section {
                Toggle("Allow coding changes", isOn: $session.codingWritesEnabled)
            } header: {
                Text("Advanced")
            } footer: {
                Text("Off by default. When on, the instrument cluster and engine ECU coding can be changed from Diagnostics > Coding, with a backup, a review step, a read-back check and an undo. Other modules stay read-only. A wrong coding value can make a module misbehave: only change settings you understand.")
            }

            Section("Display") {
                Toggle("Translate German to English", isOn: $translator.enabled)
            }

            Section {
                ForEach(session.profiles) { p in
                    Button {
                        session.activate(p)
                    } label: {
                        HStack {
                            Image(systemName: p.id == session.activeProfileID ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(p.id == session.activeProfileID ? Color.accentColor : .secondary)
                            VStack(alignment: .leading) {
                                Text(p.name).foregroundStyle(.primary)
                                if p.id == session.activeProfileID {
                                    Text("\(session.sgbdFiles.count) ECU files").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { session.deleteProfile(p.id) } label: { Label("Delete", systemImage: "trash") }
                        Button { nameDraft = p.name; naming = .rename(p.id) } label: { Label("Rename", systemImage: "pencil") }.tint(.orange)
                    }
                    .contextMenu {
                        Button { nameDraft = p.name; naming = .rename(p.id) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { session.deleteProfile(p.id) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                if session.profiles.isEmpty {
                    Text("Add a folder with your ECU description files (.prg / .grp). You can add several, one per vehicle, for example \"Mini R56\".")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button { pickingFolder = true } label: { Label("Add ECU folder", systemImage: "plus") }
            } header: {
                Text("ECU sets")
            } footer: {
                if !session.profiles.isEmpty { Text("Tap to switch. Swipe or long-press to rename or delete.") }
            }

            Section("Likely adapters") {
                if adapters.isEmpty {
                    Text(session.state == .scanning ? "Searching…" : "Tap Scan to search.")
                        .foregroundStyle(.secondary)
                }
                ForEach(adapters) { d in deviceRow(d) }
            }

            if !others.isEmpty {
                Section {
                    DisclosureGroup("Other Bluetooth devices (\(others.count))") {
                        ForEach(others) { d in deviceRow(d) }
                    }
                } footer: {
                    Text("Adapters that do not advertise a serial service appear here.")
                }
            }
        }
        .navigationTitle("Adapter and ECU files")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if session.state == .scanning {
                    Button("Stop") { session.stopScan() }
                } else {
                    Button("Scan") { Task { await session.startScan() } }
                        .disabled(session.isConnected)
                }
            }
        }
        .background {
            Color.clear.fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    nameDraft = url.lastPathComponent
                    // present the alert after the picker has fully gone away
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { naming = .add(url) }
                }
            }
        }
        .alert(naming.title, isPresented: Binding(get: { naming != .none }, set: { if !$0 { naming = .none } })) {
            TextField("Nickname", text: $nameDraft)
            Button("Save") {
                switch naming {
                case .add(let url): session.addProfile(url: url, name: nameDraft)
                case .rename(let id): session.renameProfile(id, to: nameDraft)
                case .none: break
                }
                naming = .none
            }
            Button("Cancel", role: .cancel) { naming = .none }
        } message: {
            Text("For example the vehicle this ECU set belongs to.")
        }
    }
}

// MARK: tool

struct ToolView: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var search = ""

    private var filtered: [String] {
        let q = search.lowercased()
        return q.isEmpty ? session.sgbdFiles : session.sgbdFiles.filter { $0.lowercased().contains(q) }
    }

    /// Recent tools that still exist in the chosen ECU folder.
    private var recent: [String] {
        session.recentSgbd.compactMap { r in session.sgbdFiles.first { $0.caseInsensitiveCompare(r) == .orderedSame } }
    }

    var body: some View {
        Group {
            if case .reconnecting(let n) = session.state {
                ProgressView("Reconnecting to \(n)…")
            } else if !session.isConnected {
                ConnectionPlaceholder()
            } else if session.ecuFolder == nil {
                ContentUnavailableView("No ECU set", systemImage: "folder.badge.questionmark",
                                       description: Text("Add or select an ECU set on the Adapter tab."))
            } else if let sgbd = session.selectedSgbd, !session.jobs.isEmpty {
                JobListView(sgbd: sgbd)
            } else {
                List {
                    if search.isEmpty {
                        Section("Whole vehicle") {
                            NavigationLink {
                                ScanView()
                            } label: {
                                Label("Scan all ECUs for faults", systemImage: "car.side.rear.and.collision.and.car.side.front")
                            }
                            NavigationLink {
                                IdentityView()
                            } label: {
                                Label("Control unit identification", systemImage: "number.square")
                            }
                            NavigationLink {
                                CodingHomeView()
                            } label: {
                                Label("Coding (read only)", systemImage: "slider.horizontal.3")
                            }
                        }
                    }
                    if search.isEmpty && !recent.isEmpty {
                        Section("Recently used") {
                            ForEach(recent, id: \.self) { name in
                                Button { Task { await session.selectSgbd(name) } } label: {
                                    Label(name, systemImage: "clock.arrow.circlepath")
                                }
                            }
                        }
                    }
                    Section(search.isEmpty ? "All ECUs" : "Results") {
                        ForEach(filtered, id: \.self) { name in
                            Button(name) { Task { await session.selectSgbd(name) } }
                        }
                    }
                }
                .overlay { if session.busy { ProgressView("Reading ECU file…") } }
                .searchable(text: $search, prompt: "ECU (e.g. d_motor)")
            }
        }
        .navigationTitle(session.selectedSgbd ?? (session.activeProfile?.name ?? "Tool"))
        .toolbar {
            if session.selectedSgbd != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Change ECU") { session.selectedSgbd = nil; session.jobs = [] }
                }
            }
        }
    }
}

struct JobListView: View {
    @EnvironmentObject var session: DiagnosticSession
    let sgbd: String
    @State private var search = ""

    private var filtered: [JobEntry] {
        let q = search.lowercased()
        return q.isEmpty ? session.jobs : session.jobs.filter {
            $0.name.lowercased().contains(q) || $0.comment.lowercased().contains(q)
                || (JobNameGlossary.english($0.name)?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        List {
            if session.canReadFaults {
                Section {
                    NavigationLink {
                        FaultView()
                    } label: {
                        Label("Fault memory", systemImage: "exclamationmark.triangle")
                    }
                }
            }
            Section("Jobs") {
                ForEach(filtered) { job in
                    NavigationLink {
                        JobRunView(job: job.name)
                    } label: {
                        JobRow(job: job)
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Job")
    }
}

struct JobRunView: View {
    @EnvironmentObject var session: DiagnosticSession
    let job: String
    @State private var args = ""
    @State private var results = ""
    @State private var info: [String] = []

    var body: some View {
        List {
            Section("Run") {
                TextField("Arguments (separated by ;)", text: $args)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField("Results filter (separated by ;)", text: $results)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                HStack {
                    Button {
                        Task { await session.run(job: job, args: args, results: results) }
                    } label: {
                        Label("Execute", systemImage: "play.fill")
                    }
                    .disabled(session.busy)
                    if session.busy {
                        Spacer()
                        ProgressView()
                        Button("Cancel", role: .cancel) { session.cancelJob() }
                    }
                }
                Toggle("Show system results", isOn: $session.showSystemResults)
            }

            ForEach(session.sections) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).font(.footnote).foregroundStyle(.secondary)
                            TText(row.text).textSelection(.enabled)
                        }
                    }
                }
            }

            if !info.isEmpty {
                Section("Description") {
                    ForEach(Array(info.enumerated()), id: \.offset) { _, line in
                        TText(line).font(.footnote)
                    }
                }
            }
        }
        .navigationTitle(job)
        .task { info = await session.jobInfo(job) }
    }
}

// MARK: log

struct LogView: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        ScrollView {
            Text(session.logText.isEmpty ? "No trace yet." : session.logText)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
        }
        .navigationTitle("Trace")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: session.logText)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Clear") { session.clearLog() }
            }
        }
    }
}

// MARK: faults

struct FaultView: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                Button {
                    Task { await session.readFaults() }
                } label: {
                    Label(session.faultsRead ? "Read again" : "Read fault memory", systemImage: "arrow.clockwise")
                }
                .disabled(session.busy)
                if session.busy { HStack { ProgressView(); Text(session.faultStatus).foregroundStyle(.secondary) } }
                else if !session.faultStatus.isEmpty { Text(session.faultStatus).foregroundStyle(.secondary) }
            }

            if session.faultsRead {
                if session.faults.isEmpty {
                    Section { Label("No faults stored", systemImage: "checkmark.circle").foregroundStyle(.green) }
                } else {
                    Section("\(session.faults.count) fault\(session.faults.count == 1 ? "" : "s")") {
                        ForEach(session.faults) { f in FaultRow(f: f) }
                    }
                }

                if !session.infoFaults.isEmpty {
                    Section {
                        ForEach(session.infoFaults) { f in FaultRow(f: f) }
                    } header: {
                        Text("Info memory (history)")
                    } footer: {
                        Text("Past and intermittent faults the ECU keeps even after the fault memory was cleared. This is never cleared by the app.")
                    }
                }

                if session.canClearFaults {
                    Section {
                        Button("Clear fault memory", role: .destructive) { confirmClear = true }
                            .disabled(session.busy || session.faults.isEmpty)
                    } footer: {
                        Text("Clearing removes the stored codes and their freeze-frame data. Note them down first.")
                    }
                }
            }
        }
        .navigationTitle("Fault memory")
        .confirmationDialog("Clear all faults in this ECU?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { Task { await session.clearFaults() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
        .onAppear { session.resetFaults() }
    }
}

/// Job name with its English meaning in italics: translated description if the SGBD has one, else a reading of the name.
struct JobRow: View {
    @EnvironmentObject var translator: TranslationStore
    let job: JobEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(job.name).font(.body.monospaced())
            if translator.enabled {
                if !job.comment.isEmpty {
                    TText(job.comment, italic: true).font(.footnote).foregroundStyle(.secondary)
                } else if let en = JobNameGlossary.english(job.name) {
                    Text(en).italic().font(.footnote).foregroundStyle(.secondary)
                }
            } else if !job.comment.isEmpty {
                Text(job.comment).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

struct FaultRow: View {
    let f: Fault

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(f.codeText).font(.headline.monospaced())
                Spacer()
                Text(f.hex.map { String(format: "%02X", $0) }.joined(separator: " "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            TText(f.location)
            if !f.symptom.isEmpty { TText(f.symptom).font(.subheadline).foregroundStyle(.secondary) }
            if !f.presence.isEmpty { TText(f.presence).font(.footnote).foregroundStyle(.orange) }
            if !f.warning.isEmpty { TText(f.warning).font(.footnote).foregroundStyle(.secondary) }
            if !f.ready.isEmpty { TText(f.ready).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .textSelection(.enabled)
    }
}

// MARK: vehicle scan

struct ScanView: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var confirmClearAll = false

    private var withFaults: [EcuScanResult] { session.scanResults.filter { !$0.faults.isEmpty } }
    private var clean: [EcuScanResult] { session.scanResults.filter { $0.faults.isEmpty && $0.error == nil } }
    private var problems: [EcuScanResult] { session.scanResults.filter { $0.faults.isEmpty && $0.error != nil } }

    var body: some View {
        List {
            Section {
                if session.scanning {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: session.scanProgress)
                        Text(session.scanMessage).font(.footnote).foregroundStyle(.secondary)
                        Button("Cancel", role: .cancel) { session.cancelJob() }
                    }
                } else {
                    if !session.knownEcus.isEmpty {
                        Button {
                            Task { await session.startVehicleScan(quick: true) }
                        } label: {
                            Label("Quick scan (\(session.knownEcus.count) known ECUs)", systemImage: "bolt")
                        }
                        .disabled(session.busy)
                    }
                    Button {
                        Task { await session.startVehicleScan() }
                    } label: {
                        Label(session.knownEcus.isEmpty ? "Start scan" : "Full scan (search all addresses)", systemImage: "magnifyingglass")
                    }
                    .disabled(session.busy)
                }
            } footer: {
                if !session.scanning && session.scanResults.isEmpty {
                    Text("Looks for every ECU that answers on the diagnostic bus, then reads its fault memory. This takes about a minute. Ignition on, engine off.")
                }
            }

            if session.scanFinished || !session.scanResults.isEmpty {
                Section {
                    Text("\(session.scanResults.count) ECUs found, \(session.scanFaultCount) fault\(session.scanFaultCount == 1 ? "" : "s") in \(withFaults.count) ECU\(withFaults.count == 1 ? "" : "s")")
                        .font(.headline)
                }
            }

            if !session.insights.isEmpty {
                Section("What this suggests") {
                    ForEach(session.insights) { i in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(i.title).font(.subheadline.weight(.semibold))
                            Text(i.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let d = session.scanChanges, session.scanFinished {
                Section("Since the previous scan") {
                    if d.isEmpty {
                        Label("No changes", systemImage: "equal.circle").foregroundStyle(.secondary)
                    } else {
                        ForEach(d.new) { f in Label("New: \(f.ecuName) \(f.codeText)", systemImage: "plus.circle.fill").foregroundStyle(.red) }
                        ForEach(d.gone) { f in Label("Gone: \(f.ecuName) \(f.codeText)", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    }
                }
            }

            if let snap = session.snapshot, !snap.findings.isEmpty {
                Section("By system") {
                    ForEach(snap.bySystem, id: \.system) { group in
                        DisclosureGroup(group.system.rawValue + " (\(group.findings.count))") {
                            ForEach(group.findings) { f in FindingRow(f: f) }
                        }
                    }
                }
            }

            if !withFaults.isEmpty {
                Section("With faults") {
                    ForEach(withFaults) { ecu in
                        NavigationLink { EcuFaultsView(address: ecu.address) } label: { EcuRow(ecu: ecu) }
                    }
                }
                Section {
                    Button("Clear all faults", role: .destructive) { confirmClearAll = true }
                        .disabled(session.busy)
                } footer: {
                    Text("Clears the fault memory of the ECUs listed above, except the engine ECU (DME/DDE): its codes are evidence, so clear it separately from its own page once you have noted them. Note the codes down first.")
                }
            }

            if !clean.isEmpty {
                Section("No faults") {
                    ForEach(clean) { ecu in EcuRow(ecu: ecu) }
                }
            }

            if session.snapshot != nil {
                Section {
                    ShareLink(item: session.reportText, subject: Text("Fault report")) {
                        Label("Share fault report", systemImage: "square.and.arrow.up")
                    }
                    NavigationLink { ScanHistoryView() } label: { Label("Earlier scans", systemImage: "clock.arrow.circlepath") }
                }
            }

            if !problems.isEmpty {
                Section("Could not be read") {
                    ForEach(problems) { ecu in EcuRow(ecu: ecu) }
                }
            }
        }
        .navigationTitle("Vehicle scan")
        .confirmationDialog("Clear the faults of all ECUs?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Clear all", role: .destructive) { Task { await session.clearAllScanned() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }
}

struct EcuRow: View {
    let ecu: EcuScanResult

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(ecu.name).font(.body)
                HStack(spacing: 6) {
                    Text(ecu.addressText).font(.caption.monospaced())
                    if !ecu.variant.isEmpty { Text(ecu.variant.uppercased()).font(.caption.monospaced()) }
                }
                .foregroundStyle(.secondary)
                if !ecu.infoFaults.isEmpty {
                    Text("\(ecu.infoFaults.count) in info memory (history)").font(.caption).foregroundStyle(.orange)
                }
                if let e = ecu.error { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if !ecu.faults.isEmpty {
                Text("\(ecu.faults.count)").font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 3).background(Capsule().fill(.red))
            }
        }
    }
}

struct EcuFaultsView: View {
    @EnvironmentObject var session: DiagnosticSession
    let address: UInt8
    @State private var confirmClear = false

    private var ecu: EcuScanResult? { session.scanResults.first { $0.address == address } }

    var body: some View {
        List {
            if let ecu {
                Section {
                    LabeledContent("Address", value: ecu.addressText)
                    LabeledContent("Group", value: ecu.group)
                    LabeledContent("Variant", value: ecu.variant.uppercased())
                }
                if ecu.faults.isEmpty {
                    Section { Label("No faults stored", systemImage: "checkmark.circle").foregroundStyle(.green) }
                } else {
                    Section("\(ecu.faults.count) fault\(ecu.faults.count == 1 ? "" : "s")") {
                        ForEach(ecu.faults) { f in
                            NavigationLink { FaultDetailView(ecu: ecu, fault: f) } label: { FaultRow(f: f) }
                        }
                    }
                    Section {
                        Button("Clear this ECU's faults", role: .destructive) { confirmClear = true }
                            .disabled(session.busy)
                        if session.busy { ProgressView() }
                    } footer: {
                        if ecu.isEngineEcu { Text("Engine ECU: the codes are useful evidence. Note them down before clearing.") }
                    }
                }
                if !ecu.infoFaults.isEmpty {
                    Section {
                        ForEach(ecu.infoFaults) { f in FaultRow(f: f) }
                    } header: {
                        Text("Info memory (history)")
                    } footer: {
                        Text("Past and intermittent faults the ECU keeps even after the fault memory was cleared. This is never cleared by the app.")
                    }
                }
            }
        }
        .navigationTitle(ecu?.name ?? "ECU")
        .confirmationDialog("Clear the fault memory of this ECU?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                if let ecu { Task { await session.clearScanned(ecu) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}


// MARK: setup

/// Adapter, ECU files, display options and the trace.
struct SetupView: View {
    var body: some View {
        AdapterView()
            .navigationTitle("Setup")
            .toolbar {
                ToolbarItem(placement: .secondaryAction) {
                    NavigationLink("Trace") { LogView() }
                }
            }
    }
}

// MARK: faults tab

struct FaultsHomeView: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        Group {
            if !session.isConnected && session.scanResults.isEmpty {
                ConnectionPlaceholder()
            } else if session.ecuFolder == nil {
                ContentUnavailableView("No ECU files", systemImage: "folder.badge.questionmark",
                                       description: Text("Add your ECU folder on the Setup tab."))
            } else {
                ScanView()
            }
        }
        .navigationTitle("Faults")
    }
}


struct FindingRow: View {
    let f: FaultFinding

    private var color: Color {
        switch f.severity {
        case .warning: return .red
        case .present: return .orange
        case .stored: return .yellow
        case .history: return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("\(f.ecuName) \(f.codeText)").font(.subheadline.monospaced().weight(.semibold))
                Spacer()
                Text(f.severity.label).font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.25))).foregroundStyle(color)
            }
            TText(f.location).font(.footnote)
            if !f.symptom.isEmpty { TText(f.symptom).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct ScanHistoryView: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        List {
            let scans = session.pastScans
            if scans.isEmpty { Text("No scans yet.").foregroundStyle(.secondary) }
            ForEach(Array(scans.enumerated()), id: \.element.id) { index, snap in
                NavigationLink {
                    SnapshotDetailView(snap: snap, previous: index + 1 < scans.count ? scans[index + 1] : nil)
                } label: {
                    VStack(alignment: .leading) {
                        Text(snap.date.formatted(date: .abbreviated, time: .shortened))
                        Text("\(snap.vehicle): \(snap.ecuCount) ECUs, \(snap.presentCount) present, \(snap.findings.count) entries")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Earlier scans")
    }
}

struct SnapshotDetailView: View {
    let snap: ScanSnapshot
    let previous: ScanSnapshot?

    private var diff: ScanDiff? { previous.map { ScanDiff(from: $0, to: snap) } }

    var body: some View {
        List {
            if let d = diff {
                Section("Since the scan before") {
                    if d.isEmpty { Text("No changes").foregroundStyle(.secondary) }
                    ForEach(d.new) { f in Label("New: \(f.ecuName) \(f.codeText)", systemImage: "plus.circle.fill").foregroundStyle(.red) }
                    ForEach(d.gone) { f in Label("Gone: \(f.ecuName) \(f.codeText)", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
            ForEach(snap.bySystem, id: \.system) { group in
                Section(group.system.rawValue) { ForEach(group.findings) { f in FindingRow(f: f) } }
            }
            if snap.findings.isEmpty { Section { Label("No faults", systemImage: "checkmark.circle").foregroundStyle(.green) } }
            Section {
                ShareLink(item: ScanReport.text(snap, diff: diff), subject: Text("Fault report")) {
                    Label("Share this report", systemImage: "square.and.arrow.up")
                }
            }
        }
        .navigationTitle(snap.date.formatted(date: .abbreviated, time: .shortened))
    }
}


struct FaultDetailView: View {
    @EnvironmentObject var session: DiagnosticSession
    let ecu: EcuScanResult
    let fault: Fault
    @State private var rows: [(name: String, value: String)]?
    @State private var loading = true

    var body: some View {
        List {
            Section { FaultRow(f: fault) }
            Section("Conditions when it occurred") {
                if loading {
                    HStack { ProgressView(); Text("Reading from the ECU…").foregroundStyle(.secondary) }
                } else if let rows, !rows.isEmpty {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        LabeledContent { Text(r.value).textSelection(.enabled) } label: { TText(r.name.replacingOccurrences(of: "_", with: " ").capitalized) }
                    }
                } else {
                    Text(rows == nil ? "The ECU could not be read." : "This ECU stores no extra conditions for this fault.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(fault.codeText)
        .task {
            rows = await session.faultDetail(ecu, fault)
            loading = false
        }
    }
}
