import Foundation
import SwiftUI
import MiniMeterCore

public struct JobEntry: Identifiable, Hashable {
    public var id: String { name }
    public let name: String
    public var comment: String
}

public struct ResultRow: Identifiable {
    public let id = UUID()
    public let name: String
    public let type: String
    public let text: String
}

public struct ResultSection: Identifiable {
    public let id = UUID()
    public let title: String
    public let rows: [ResultRow]
}

public enum ConnectionState: Equatable {
    case disconnected
    case scanning
    case connecting(String)
    case connected(String)
    /// The adapter dropped (for example it reset when the engine was cranked); trying to get it back.
    case reconnecting(String)
}

private final class AbortFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}

/// Owns the BLE link, the EDIABAS engine and the worker queue that runs jobs.
@MainActor
public final class DiagnosticSession: ObservableObject {
    @Published public var devices: [BleDevice] = []
    @Published public var bluetoothStatus: BluetoothStatus = .unknown
    /// When the current (or last) scan began and ended; used for the "searching for N s" display and the report.
    @Published public var scanStartedAt: Date?
    @Published public var scanEndedAt: Date?
    /// Plain-language reason the last connection attempt failed, shown next to the device list.
    @Published public var connectFailure: String?
    private var wantsScan = false
    private var findInFlight = false
    @Published public var state: ConnectionState = .disconnected
    @Published public var ecuFolder: URL?
    @Published public var sgbdFiles: [String] = []
    @Published public var selectedSgbd: String?
    @Published public var jobs: [JobEntry] = []
    @Published public var sections: [ResultSection] = []
    @Published public var busy = false
    @Published public var errorMessage: String?
    @Published public var logText = ""
    @Published public var traceEnabled = true
    @Published public var showSystemResults = false

    public let translator = TranslationStore()

    // recently used tools (SGBD names), most recent first
    @Published public var recentSgbd: [String] = []

    private func noteRecent(_ name: String) {
        var list = recentSgbd.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        list.insert(name, at: 0)
        recentSgbd = Array(list.prefix(8))
        UserDefaults.standard.set(recentSgbd, forKey: recentKey)
    }

    private var central: BleCentral?
    private var transport: BleSerialTransport?
    private var iface: ElmAdapter?
    private var engine: DiagEngine?
    private let worker = DispatchQueue(label: "engine.worker", qos: .userInitiated)
    private let abort = AbortFlag()
    private var scopedURL: URL?
    private var logBuffer: [String] = []
    private var logFlushScheduled = false

    public init() {
        loadProfiles()
    }

    // MARK: log

    nonisolated private func appendLog(_ text: String) {
        let line = TraceFile.stamp() + " " + text
        TraceFile.shared.write(line)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.logBuffer.append(line)
            if self.logBuffer.count > 4000 { self.logBuffer.removeFirst(1000) }
            if !self.logFlushScheduled {
                self.logFlushScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.logFlushScheduled = false
                    self.logText = self.logBuffer.joined(separator: "\n")
                }
            }
        }
    }

    public func clearLog() {
        logBuffer.removeAll()
        logText = ""
    }

    // MARK: ECU sets (named SGBD folders)

    public struct EcuProfile: Codable, Identifiable, Equatable {
        public var id = UUID()
        public var name: String
        var bookmark: Data
    }

    @Published public var profiles: [EcuProfile] = []
    @Published public var activeProfileID: UUID?

    private static let profilesKey = "ecuProfiles"
    private static let activeKey = "ecuActiveProfile"
    private static let legacyBookmarkKey = "ecuFolderBookmark"

    public var activeProfile: EcuProfile? { profiles.first { $0.id == activeProfileID } }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: Self.profilesKey) }
        UserDefaults.standard.set(activeProfileID?.uuidString, forKey: Self.activeKey)
    }

    private func loadProfiles() {
        if let data = UserDefaults.standard.data(forKey: Self.profilesKey),
           let list = try? JSONDecoder().decode([EcuProfile].self, from: data) {
            profiles = list
        }
        // migrate the single folder of earlier versions
        // the ECU set shipped inside the app, if any
        if Self.bundledFolder != nil, !profiles.contains(where: { $0.bookmark.isEmpty }) {
            profiles.insert(EcuProfile(name: "Built-in", bookmark: Data()), at: 0)
        }
        if profiles.isEmpty, let legacy = UserDefaults.standard.data(forKey: Self.legacyBookmarkKey),
           let url = Self.resolve(legacy)?.url {
            profiles = [EcuProfile(name: url.lastPathComponent, bookmark: legacy)]
            UserDefaults.standard.removeObject(forKey: Self.legacyBookmarkKey)
        }
        if let id = UserDefaults.standard.string(forKey: Self.activeKey).flatMap(UUID.init(uuidString:)),
           profiles.contains(where: { $0.id == id }) {
            activeProfileID = id
        } else {
            activeProfileID = profiles.first?.id
        }
        saveProfiles()
        if let p = activeProfile { activate(p, clearTool: false) }
        recentSgbd = loadRecents()
    }

    /// ECU files bundled with the app (an empty bookmark marks the built-in profile).
    static var bundledFolder: URL? {
        let u = Bundle.main.resourceURL?.appendingPathComponent("R56_v74")
        return u.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static func resolve(_ data: Data) -> (url: URL, stale: Bool)? {
        if data.isEmpty { return bundledFolder.map { ($0, false) } }
        var stale = false
        #if os(iOS)
        let options: URL.BookmarkResolutionOptions = []
        #else
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return (url, stale)
    }

    /// Adds a folder as a new named ECU set and makes it the active one.
    public func addProfile(url: URL, name: String) {
        _ = url.startAccessingSecurityScopedResource()
        defer { url.stopAccessingSecurityScopedResource() }
        guard let data = try? url.bookmarkData() else {
            errorMessage = "Cannot remember that folder."
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = EcuProfile(name: trimmed.isEmpty ? url.lastPathComponent : trimmed, bookmark: data)
        profiles.append(profile)
        saveProfiles()
        activate(profile)
    }

    public func renameProfile(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[i].name = trimmed
        saveProfiles()
    }

    public func deleteProfile(_ id: UUID) {
        guard !busy else { return }
        let wasActive = id == activeProfileID
        profiles.removeAll { $0.id == id }
        UserDefaults.standard.removeObject(forKey: "recentSgbd." + id.uuidString)
        if wasActive {
            scopedURL?.stopAccessingSecurityScopedResource()
            scopedURL = nil
            ecuFolder = nil
            sgbdFiles = []
            jobs = []
            selectedSgbd = nil
            activeProfileID = profiles.first?.id
            saveProfiles()
            if let p = activeProfile { activate(p) }
            else { recentSgbd = [] }
        } else {
            saveProfiles()
        }
    }

    public func activate(_ profile: EcuProfile, clearTool: Bool = true) {
        guard !busy else { return }
        guard var resolved = Self.resolve(profile.bookmark) else {
            errorMessage = "The folder for \"\(profile.name)\" is no longer available. Remove it and add it again."
            return
        }
        scopedURL?.stopAccessingSecurityScopedResource()
        _ = resolved.url.startAccessingSecurityScopedResource()
        scopedURL = resolved.url
        if resolved.stale, let fresh = try? resolved.url.bookmarkData(),
           let i = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[i].bookmark = fresh
        }
        activeProfileID = profile.id
        saveProfiles()
        if clearTool {
            selectedSgbd = nil
            jobs = []
            sections = []
            resetFaults()
        }
        applyFolder(resolved.url)
        recentSgbd = loadRecents()
    }

    /// Folder with the coding files (`daten`), next to or inside the chosen ECU folder.
    @Published public var codingFolder: URL?
    private var codingLibraryCache: CodingLibrary?

    public var codingLibrary: CodingLibrary? {
        if let c = codingLibraryCache { return c }
        guard let f = codingFolder else { return nil }
        let l = CodingLibrary(directory: f)
        codingLibraryCache = l
        return l
    }

    private func applyFolder(_ url: URL) {
        var url = url
        let fm = FileManager.default
        var root = url
        // the chosen folder may be the set's top folder, with the ECU files in `ecu`
        let direct = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).contains { $0.lowercased().hasSuffix(".prg") }
        if !direct, fm.fileExists(atPath: url.appendingPathComponent("ecu").path) { url = url.appendingPathComponent("ecu") }
        let candidates = [root.appendingPathComponent("daten"), url.appendingPathComponent("daten"), url.deletingLastPathComponent().appendingPathComponent("daten")]
        codingFolder = candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("SWTFSW10.dat").path) }
        codingLibraryCache = nil
        root = url
        ecuFolder = url
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        sgbdFiles = names
            .filter { $0.lowercased().hasSuffix(".prg") || $0.lowercased().hasSuffix(".grp") }
            .sorted { $0.lowercased() < $1.lowercased() }
        if let e = engine, !e.jobRunning { e.setConfigProperty("EcuPath", url.path) }
    }

    private var recentKey: String { "recentSgbd." + (activeProfileID?.uuidString ?? "none") }
    private func loadRecents() -> [String] { UserDefaults.standard.stringArray(forKey: recentKey) ?? [] }

    // MARK: BLE

    public func startScan(auto: Bool = false) async {
        if !auto { autoSuspended = false; wantsScan = true }
        autoScanning = auto
        errorMessage = nil
        connectFailure = nil
        devices = []
        if central == nil {
            let c = BleCentral()
            c.log = { [weak self] in self?.appendLog($0) }
            c.onStatus = { [weak self] st in
                DispatchQueue.main.async { self?.bluetoothChanged(st) }
            }
            central = c
            bluetoothStatus = c.status
        }
        do {
            try await central!.waitUntilReady()
            bluetoothStatus = .on
        } catch {
            bluetoothStatus = central!.status
            autoScanning = false
            return
        }
        if auto, state != .disconnected && state != .scanning { autoScanning = false; return }
        state = .scanning
        scanStartedAt = Date()
        scanEndedAt = nil
        if auto {
            autoSearchTimedOut = false
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, self.autoScanning, self.state == .scanning else { return }
                self.stopScan()
                self.autoSearchTimedOut = true
            }
        }
        central!.startScan { [weak self] device in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.autoScanning, device.id == self.lastAdapterID, self.state == .scanning {
                    self.autoScanning = false
                    self.appendLog("Found the last adapter, \(device.name): connecting")
                    Task { await self.connect(device, auto: true) }
                }
                if let i = self.devices.firstIndex(of: device) {
                    var d = device
                    d.looksLikeAdapter = device.looksLikeAdapter || self.devices[i].looksLikeAdapter
                    if device.name == "(unnamed)" { d.name = self.devices[i].name }
                    self.devices[i] = d
                } else { self.devices.append(device) }
                self.devices.sort {
                    if $0.looksLikeAdapter != $1.looksLikeAdapter { return $0.looksLikeAdapter }
                    return $0.rssi > $1.rssi
                }
            }
        }
    }

    private func bluetoothChanged(_ st: BluetoothStatus) {
        bluetoothStatus = st
        guard st == .on else { return }
        // the user just turned Bluetooth on or allowed it: carry on with what they were doing
        if wantsScan, state == .disconnected { Task { await startScan() } }
        else { Task { await autoConnectIfNeeded() } }
    }

    /// Called when a screen that lists adapters appears: start looking by itself, once.
    public func beginFindingAdapter() {
        guard !isConnected, state == .disconnected, !findInFlight else { return }
        findInFlight = true
        Task {
            await startScan()
            findInFlight = false
        }
    }

    /// Called when such a screen goes away: a hand-started scan should not keep running unseen.
    public func endFindingAdapter() {
        wantsScan = false
        if state == .scanning, !autoScanning { stopScan() }
    }

    public func stopScan() {
        autoScanning = false
        central?.stopScan()
        if state == .scanning { state = .disconnected; scanEndedAt = Date() }
    }

    private var lastDevice: BleDevice?
    private var reconnectTask: Task<Void, Never>?

    public func connect(_ device: BleDevice, auto: Bool = false) async {
        if !auto { autoSuspended = false }
        errorMessage = nil
        connectFailure = nil
        central?.stopScan()
        scanEndedAt = scanEndedAt ?? Date()
        state = .connecting(device.name)
        appendLog("Connecting to \(device.name)")
        do {
            let t = try await central!.connect(device)
            lastDevice = device
            rememberAdapter(device)
            attach(t, device: device)
            appendLog("Connected: \(device.name) via \(t.profileName)")
        } catch {
            state = .disconnected
            if auto {
                // the adapter was seen a moment ago: try again shortly, quietly
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    await self?.autoConnectIfNeeded()
                }
            } else {
                connectFailure = Self.friendly(error, device: device)
                appendLog("Connect to \(device.name) failed: \(error.localizedDescription)")
            }
        }
    }

    /// A failed connection explained in plain words, with the most likely fix.
    static func friendly(_ error: Error, device: BleDevice) -> String {
        let name = device.name
        let busy = "\(name) did not answer. Most often another phone or app is already connected to it (these adapters accept only one connection). Close other OBD apps, switch Bluetooth off on other phones nearby, or unplug the adapter for 10 seconds and plug it back in, then try again."
        if let e = error as? BleError {
            switch e {
            case .timeout(let what):
                return what == "connecting" ? busy : "\(name) connected but did not finish setting up. Unplug the adapter for 10 seconds, plug it back in and try again."
            case .noSerialService:
                return "\(name) is a Bluetooth device but not an OBD adapter this app can talk to. Choose a different device from the list."
            case .connectFailed(let d):
                return "The iPhone could not connect to \(name) (\(d)). " + busy
            case .bluetoothUnavailable(let d):
                return "Bluetooth is not available: \(d)."
            case .notConnected:
                return "The connection to \(name) dropped. Try again."
            }
        }
        return "Could not connect to \(name): \(error.localizedDescription)"
    }

    /// Everything needed to work out remotely why an adapter was not found.
    public func diagnosticReport() -> String {
        let info = Bundle.main.infoDictionary
        let ver = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        var sys = utsname(); uname(&sys)
        let model = withUnsafePointer(to: &sys.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
        var out = ["Mini Meter diagnostic report", "App \(ver), \(model), \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        out.append("Bluetooth: \(bluetoothStatus.rawValue); state: \(state)")
        if let a = scanStartedAt {
            let end = scanEndedAt ?? Date()
            out.append("Scan: \(Int(end.timeIntervalSince(a))) s, \(devices.count) devices, \(devices.filter { $0.looksLikeAdapter }.count) look like adapters")
        } else { out.append("No scan has run") }
        out.append("Remembered adapter: \(lastAdapterName ?? "none")")
        if let f = connectFailure { out.append("Last connect failure: \(f)") }
        out.append("")
        out.append("Devices seen (name, signal, adapter-like):")
        for d in devices { out.append("  \(d.name)  \(d.rssi) dBm  \(d.looksLikeAdapter ? "yes" : "no")") }
        out.append("")
        out.append("Recent log:")
        out.append(contentsOf: logBuffer.suffix(80))
        return out.joined(separator: "\n")
    }

    public func openAppSettings() {
        #if canImport(UIKit)
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
        #endif
    }

    // MARK: remembered adapter

    private static let lastAdapterKey = "lastAdapterID"
    private static let lastAdapterNameKey = "lastAdapterName"
    private static let autoConnectKey = "autoConnectLastAdapter"

    private var autoScanning = false
    /// The automatic search ran for a while without seeing the remembered adapter.
    @Published public var autoSearchTimedOut = false
    /// Set when the user disconnected by hand: stay disconnected until the app is opened again.
    private var autoSuspended = false

    var lastAdapterID: UUID? { UserDefaults.standard.string(forKey: Self.lastAdapterKey).flatMap(UUID.init(uuidString:)) }
    public var lastAdapterName: String? { UserDefaults.standard.string(forKey: Self.lastAdapterNameKey) }

    /// Connect by itself to the adapter used last, whenever it is in range while the app is open.
    public var autoConnect: Bool {
        get { UserDefaults.standard.object(forKey: Self.autoConnectKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoConnectKey)
            objectWillChange.send()
            if newValue { Task { await autoConnectIfNeeded() } } else if autoScanning { stopScan() }
        }
    }

    private func rememberAdapter(_ d: BleDevice) {
        UserDefaults.standard.set(d.id.uuidString, forKey: Self.lastAdapterKey)
        UserDefaults.standard.set(d.name, forKey: Self.lastAdapterNameKey)
        objectWillChange.send()
    }

    public func forgetAdapter() {
        UserDefaults.standard.removeObject(forKey: Self.lastAdapterKey)
        UserDefaults.standard.removeObject(forKey: Self.lastAdapterNameKey)
        if autoScanning { stopScan() }
        objectWillChange.send()
    }

    /// Starts looking for the remembered adapter (only while the app is open and nothing is connected).
    public func autoConnectIfNeeded() async {
        guard autoConnect, !autoSuspended, !autoScanning, lastAdapterID != nil, state == .disconnected else { return }
        await startScan(auto: true)
    }

    /// Try the remembered adapter again (after a time-out or a manual disconnect).
    public func retryConnect() {
        autoSuspended = false
        autoSearchTimedOut = false
        Task { await autoConnectIfNeeded() }
    }

    /// What the screens that need the adapter should tell the user while it is not connected.
    public enum LinkStatus: Equatable {
        case working(String)
        case notFound(String)
        case noAdapterChosen
        case idle(String?)
    }

    public var linkStatus: LinkStatus {
        switch state {
        case .connecting(let n): return .working("Connecting to \(n)…")
        case .reconnecting(let n): return .working("Reconnecting to \(n)…")
        case .scanning:
            return .working(autoScanning ? "Looking for \(lastAdapterName ?? "the adapter")…" : "Scanning for adapters…")
        case .connected: return .idle(nil)
        case .disconnected:
            guard let name = lastAdapterName else { return .noAdapterChosen }
            if autoSearchTimedOut { return .notFound(name) }
            if autoConnect, !autoSuspended { return .working("Looking for \(name)…") }
            return .idle(name)
        }
    }

    /// The app came to the front.
    public func appBecameActive() {
        autoSuspended = false
        autoSearchTimedOut = false
        Task { await autoConnectIfNeeded() }
    }

    /// The app went to the background: stop searching (an existing connection is kept as before).
    public func appWentToBackground() {
        if autoScanning { stopScan() }
    }

    /// Wires a fresh BLE transport to the ELM layer; keeps the EDIABAS engine (and the selected ECU) when one exists.
    private func attach(_ t: BleSerialTransport, device: BleDevice) {
        t.onDisconnect = { [weak self] in
            DispatchQueue.main.async { self?.linkLost(t) }
        }
        transport = t
        let i = ElmAdapter(transport: t)
        iface = i
        if let e = engine {
            e.interface = i
            e.closeSgbdRequest()      // run the SGBD start-up (ELM init) again on the new link
        } else {
            let e = DiagEngine(ecuPath: ecuFolder?.path ?? "")
            e.setConfigProperty("BipDebugLevel", traceEnabled ? "3" : "0")
            e.logHandler = { [weak self] level, text in
                guard let self else { return }
                self.appendLog(text)
            }
            e.interface = i
            engine = e
        }
        state = .connected(device.name)
    }

    private func linkLost(_ lost: BleSerialTransport) {
        guard transport === lost, let device = lastDevice else { return }
        appendLog("Adapter link lost - trying to reconnect")
        let resumeLive = liveWanted
        liveStop.set(true)
        liveRunning = false
        transport = nil
        iface = nil
        busy = false
        scanning = false
        state = .reconnecting(device.name)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in await self?.reconnectLoop(device, resumeLive: resumeLive) }
    }

    /// Tries for about a minute: the adapter restarts when the engine is cranked and comes back on its own.
    private func reconnectLoop(_ device: BleDevice, resumeLive: Bool) async {
        for attempt in 1...30 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            guard case .reconnecting = state, let central else { return }
            do {
                let t = try await central.connect(device, timeout: 6)
                if Task.isCancelled { t.close(); return }
                attach(t, device: device)
                appendLog("Reconnected (attempt \(attempt))")
                if resumeLive {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    liveWanted = true
                    startLive(signals: liveSignals, owner: liveOwner)
                }
                return
            } catch {
                appendLog("Reconnect attempt \(attempt) failed: \(error.localizedDescription)")
            }
        }
        guard case .reconnecting = state else { return }
        state = .disconnected
        engine = nil
        jobs = []
        selectedSgbd = nil
        errorMessage = "The adapter did not come back. Check it is plugged in, then reconnect on the Adapter tab."
    }

    public func disconnect() {
        autoSuspended = true
        autoScanning = false
        reconnectTask?.cancel()
        reconnectTask = nil
        lastDevice = nil
        let e = engine
        let i = iface
        let t = transport
        worker.async {
            try? e?.closeAll()
            _ = try? i?.interfaceDisconnect()
            t?.close()
        }
        engine = nil
        iface = nil
        transport = nil
        jobs = []
        selectedSgbd = nil
        state = .disconnected
    }

    public var isConnected: Bool { if case .connected = state { return true } else { return false } }

    // MARK: worker helpers

    private func onWorker<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            worker.async {
                do { cont.resume(returning: try body()) } catch { cont.resume(throwing: error) }
            }
        }
    }

    public func cancelJob() {
        abort.set(true)
    }

    // MARK: jobs

    public func selectSgbd(_ name: String) async {
        await ensureLiveStopped()
        guard let e = engine else { errorMessage = "Not connected"; return }
        guard let folder = ecuFolder else { errorMessage = "Choose the ECU folder first"; return }
        errorMessage = nil
        busy = true
        defer { busy = false }
        selectedSgbd = name
        jobs = []
        sections = []
        let flag = abort
        flag.set(false)
        do {
            let list: [JobEntry] = try await onWorker {
                e.abortJobFunc = { flag.isSet }
                e.setConfigProperty("EcuPath", folder.path)
                try e.resolveSgbdFile(name)
                try e.executeJob("_JOBS")
                let names = (e.resultSets ?? []).dropFirst().compactMap { $0["JOBNAME"]?.value.asString }
                return names.sorted().map { JobEntry(name: $0, comment: e.jobComments($0).first ?? "") }
            }
            jobs = list
            noteRecent(name)
        } catch {
            errorMessage = describe(error)
        }
    }

    /// Loads the description of one job (comment, arguments, results) from the SGBD.
    public func jobInfo(_ job: String) async -> [String] {
        await ensureLiveStopped()
        guard let e = engine, selectedSgbd != nil else { return [] }
        do {
            return try await onWorker {
                var lines: [String] = []
                e.argString = job
                try e.executeJob("_JOBCOMMENTS")
                for set in (e.resultSets ?? []).dropFirst() {
                    for key in set.keys.sorted() { if let s = set[key]?.value.asString { lines.append(s) } }
                }
                e.argString = job
                try e.executeJob("_ARGUMENTS")
                for set in (e.resultSets ?? []).dropFirst() {
                    let arg = set["ARG"]?.value.asString ?? ""
                    let type = set["ARGTYPE"]?.value.asString ?? ""
                    let comments = set.keys.filter { $0.hasPrefix("ARGCOMMENT") }.sorted().compactMap { set[$0]?.value.asString }
                    lines.append("Arg: \(arg) (\(type)) \(comments.joined(separator: " "))")
                }
                e.argString = job
                try e.executeJob("_RESULTS")
                for set in (e.resultSets ?? []).dropFirst() {
                    let r = set["RESULT"]?.value.asString ?? ""
                    let type = set["RESULTTYPE"]?.value.asString ?? ""
                    let comments = set.keys.filter { $0.hasPrefix("RESULTCOMMENT") }.sorted().compactMap { set[$0]?.value.asString }
                    lines.append("Result: \(r) (\(type)) \(comments.joined(separator: " "))")
                }
                return lines
            }
        } catch {
            return ["Error: \(describe(error))"]
        }
    }

    // MARK: fault memory

    @Published public var faults: [Fault] = []
    @Published public var faultsRead = false
    @Published public var faultStatus = ""

    @Published public var infoFaults: [Fault] = []
    public var canReadInfoMemory: Bool { jobs.contains { $0.name.uppercased() == "IS_LESEN" } }

    public var canReadFaults: Bool { jobs.contains { $0.name.uppercased() == "FS_LESEN" } }
    public var canClearFaults: Bool { jobs.contains { $0.name.uppercased() == "FS_LOESCHEN" } }

    public func readFaults() async {
        await ensureLiveStopped()
        guard let e = engine else { errorMessage = "Not connected"; return }
        errorMessage = nil
        busy = true
        faultStatus = "Reading…"
        defer { busy = false }
        let flag = abort
        flag.set(false)
        do {
            let sets: [ResultSet] = try await onWorker {
                e.abortJobFunc = { flag.isSet }
                e.argString = ""
                e.resultsRequests = ""
                try e.executeJob("FS_LESEN")
                return e.resultSets ?? []
            }
            faults = FaultReader.parse(sets)
            infoFaults = []
            if canReadInfoMemory {
                let info: [ResultSet] = try await onWorker {
                    e.argString = ""
                    try e.executeJob("IS_LESEN")
                    return e.resultSets ?? []
                }
                infoFaults = FaultReader.parse(info)
            }
            faultsRead = true
            faultStatus = FaultReader.isOkay(sets) ? "" : "The ECU reported an error while reading."
        } catch {
            faultStatus = ""
            errorMessage = describe(error)
        }
    }

    public func clearFaults() async {
        await ensureLiveStopped()
        guard let e = engine else { errorMessage = "Not connected"; return }
        errorMessage = nil
        busy = true
        faultStatus = "Clearing…"
        defer { busy = false }
        let flag = abort
        flag.set(false)
        do {
            let sets: [ResultSet] = try await onWorker {
                e.abortJobFunc = { flag.isSet }
                e.argString = ""
                e.resultsRequests = ""
                try e.executeJob("FS_LOESCHEN")
                return e.resultSets ?? []
            }
            faultStatus = FaultReader.isOkay(sets) ? "Fault memory cleared." : "The ECU did not accept the clear command."
        } catch {
            faultStatus = ""
            errorMessage = describe(error)
            return
        }
        await readFaults()
    }

    public func resetFaults() {
        faults = []
        infoFaults = []
        faultsRead = false
        faultStatus = ""
    }

    // MARK: live dashboard

    @Published public var liveValues: [String: Double] = [:]
    @Published public var livePeaks: [String: (min: Double, max: Double)] = [:]
    @Published public var liveRunning = false
    @Published public var liveStatus = ""
    @Published public var liveRate = 0.0
    @Published public var liveRecording = false
    @Published public var liveRecordedRows = 0
    private let liveStop = AbortFlag()
    private var liveRows: [LiveSample] = []
    private var liveWanted = false
    private var liveSignals: [LiveSignal] = MiniSignals.all
    private var liveOwner = ""
    private var liveRestart = false

    /// Dashboard entry: refresh the fault status when it is stale, then start the live readings for `owner`.
    /// `stillWanted` says whether the screen is still showing when the check is done.
    public func prepareLive(signals: [LiveSignal] = MiniSignals.all, owner: String, force: Bool = false, stillWanted: @escaping () -> Bool) async {
        guard isConnected else { return }
        let stale = lastFaultCheck.map { Date().timeIntervalSince($0) > 300 } ?? true
        if (force || stale), !knownEcus.isEmpty, !scanning, !busy {
            await startVehicleScan(quick: true)
        }
        if stillWanted() { startLive(signals: signals, owner: owner) }
    }

    /// Starts reading `signals`. `owner` names the screen: a screen that takes over from another one switches the
    /// signal set, and the previous screen's later stop request is ignored.
    public func startLive(signals: [LiveSignal] = MiniSignals.all, owner: String = "dashboard") {
        guard engine != nil, isConnected, !busy else { return }
        if liveRunning {
            if liveOwner != owner {
                liveOwner = owner
                liveSignals = signals
                liveRestart = true
                liveWanted = true
                liveStop.set(true)
            }
            return
        }
        if liveOwner != owner || liveSignals != signals {
            liveValues = [:]
            livePeaks = [:]
            liveRows = []
            liveRecordedRows = 0
            liveRecording = false
        }
        liveOwner = owner
        liveSignals = signals
        beginLive()
    }

    private func beginLive() {
        guard let e = engine, let folder = ecuFolder, isConnected, !liveRunning, !busy else { return }
        liveRunning = true
        liveWanted = true
        liveStatus = "Starting…"
        liveStop.set(false)
        let stop = liveStop
        let signals = liveSignals
        let known = knownEcus
        worker.async { [weak self] in
            var count = 0
            var windowStart = Date()
            do {
                e.abortJobFunc = { stop.isSet }
                e.setConfigProperty("EcuPath", folder.path)
                let file: String
                if let k = known.first(where: { $0.address == 0x12 }), !k.variant.isEmpty { file = k.variant + ".prg" }
                else {
                    try e.resolveSgbdFile("D_MOTOR.grp")
                    file = e.sgbdFileName
                }
                try e.resolveSgbdFile(file)
                let reader = FixedLiveReader(engine: e, signals: signals)
                try reader.define()
                DispatchQueue.main.async { self?.liveStatus = "" }
                while !stop.isSet {
                    let sample = try reader.read()
                    count += 1
                    let elapsed = Date().timeIntervalSince(windowStart)
                    var rate: Double?
                    if elapsed >= 1 { rate = Double(count) / elapsed; count = 0; windowStart = Date() }
                    DispatchQueue.main.async { self?.applyLive(sample, rate: rate) }
                }
                DispatchQueue.main.async { self?.liveFinished(nil) }
            } catch {
                let text = (error as? DiagException)?.code.text ?? (error as? DiagFailure)?.message ?? "\(error)"
                DispatchQueue.main.async { self?.liveFinished(stop.isSet ? nil : text) }
            }
        }
    }

    private func applyLive(_ sample: LiveSample, rate: Double?) {
        for (k, v) in sample.values {
            liveValues[k] = v
            if let p = livePeaks[k] { livePeaks[k] = (min(p.min, v), max(p.max, v)) } else { livePeaks[k] = (v, v) }
        }
        if let rate { liveRate = rate }
        if liveRecording { liveRows.append(sample); liveRecordedRows = liveRows.count }
    }

    private func liveFinished(_ error: String?) {
        liveRunning = false
        liveRate = 0
        if liveRestart, error == nil || liveStop.isSet {
            liveRestart = false
            liveValues = [:]
            livePeaks = [:]
            liveRows = []
            liveRecordedRows = 0
            liveRecording = false
            beginLive()
            return
        }
        liveRestart = false
        if let error {
            liveStatus = error
            liveWanted = false
        } else if !liveWanted { liveStatus = "" }
    }

    /// Other jobs share the adapter: stop the dashboard first and wait until it let go of it.
    func ensureLiveStopped() async {
        guard liveRunning else { return }
        stopLive()
        for _ in 0..<60 where liveRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    /// Stops reading. With `owner`, only if that screen is the one currently reading.
    public func stopLive(owner: String? = nil) {
        if let owner, owner != liveOwner { return }
        liveWanted = false
        liveRestart = false
        liveStop.set(true)
    }

    public func resetLivePeaks() { livePeaks = liveValues.mapValues { ($0, $0) } }

    public func toggleLiveRecording() {
        liveRecording.toggle()
        if liveRecording { liveRows = []; liveRecordedRows = 0 }
    }

    /// Writes the recorded samples to Documents/live-<date>.csv and returns the file.
    public func exportLiveCSV() -> URL? {
        guard !liveRows.isEmpty, let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let ids = liveSignals.map { $0.id }
        var text = "time," + liveSignals.map { "\($0.title) [\($0.unit)]" }.joined(separator: ",") + "\n"
        let f = ISO8601DateFormatter()
        for row in liveRows {
            text += f.string(from: row.time) + "," + ids.map { row.values[$0].map { String(format: "%.3f", $0) } ?? "" }.joined(separator: ",") + "\n"
        }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("live-\(df.string(from: Date())).csv")
        do { try text.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }

    // MARK: fault analysis and history

    @Published public var snapshot: ScanSnapshot?
    @Published public var scanChanges: ScanDiff?
    private lazy var scanHistory: ScanHistory = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return ScanHistory(directory: docs.appendingPathComponent("scans"))
    }()

    public var insights: [FaultInsight] { snapshot.map(FaultInsights.analyse) ?? [] }
    public var reportText: String { snapshot.map { ScanReport.text($0, diff: scanChanges) } ?? "" }
    public var pastScans: [ScanSnapshot] { scanHistory.all().reversed() }

    private var vehicleName: String { activeProfile?.name ?? "Vehicle" }

    /// Called when a scan finished: classify, compare with the previous scan and keep it in the history.
    private func recordScan(_ results: [EcuScanResult]) {
        let snap = ScanSnapshot(vehicle: vehicleName, results: results)
        if let previous = scanHistory.latest(), previous.vehicle == snap.vehicle {
            scanChanges = ScanDiff(from: previous, to: snap)
        } else {
            scanChanges = nil
        }
        scanHistory.save(snap)
        snapshot = snap
    }

    /// After one ECU was cleared and re-read: refresh the analysis (the history keeps the scan as it was).
    private func refreshSnapshot() {
        guard snapshot != nil else { return }
        snapshot = ScanSnapshot(vehicle: vehicleName, results: scanResults)
    }

    // MARK: vehicle scan

    @Published public var scanResults: [EcuScanResult] = []
    @Published public var scanProgress = 0.0
    @Published public var scanMessage = ""
    @Published public var scanning = false
    @Published public var scanFinished = false
    /// When the fault memories were last read completely (full or quick scan).
    @Published public var lastFaultCheck: Date?

    public enum FaultSummary: Equatable {
        case unknown
        case none
        case stored(Int)
        case active(Int)
    }

    /// Present faults count as active; faults that are only stored are shown separately.
    private var heldSummary: FaultSummary = .unknown

    public var faultSummary: FaultSummary {
        // while a re-check runs, keep showing the previous answer instead of flickering to "unknown"
        if scanning { return heldSummary }
        return computedSummary
    }

    private var computedSummary: FaultSummary {
        guard lastFaultCheck != nil, scanFinished, !scanResults.isEmpty else { return .unknown }
        let all = scanResults.flatMap { $0.faults }
        let active = all.filter { $0.isPresent }.count
        if active > 0 { return .active(active) }
        return all.isEmpty ? .none : .stored(all.count)
    }
    private var scanner: VehicleScanner?
    private var mapCache: [UUID: (map: [UInt8: [String]], names: [UInt8: String])] = [:]

    public var scanFaultCount: Int { scanResults.reduce(0) { $0 + $1.faults.count } }

    // ECUs found by the last full scan of the active ECU set (a quick scan only visits these)
    private var scanCacheKey: String { "scanCache." + (activeProfileID?.uuidString ?? "none") }
    public var knownEcus: [KnownEcu] {
        get {
            guard let d = UserDefaults.standard.data(forKey: scanCacheKey) else { return [] }
            return (try? JSONDecoder().decode([KnownEcu].self, from: d)) ?? []
        }
        set {
            if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: scanCacheKey) }
            objectWillChange.send()
        }
    }

    /// `quick`: only probe the ECUs of the last full scan and open their SGBD directly.
    public func startVehicleScan(quick: Bool = false) async {
        await ensureLiveStopped()
        guard let e = engine, let i = iface, let folder = ecuFolder else { errorMessage = "Not connected"; return }
        guard !busy else { return }
        errorMessage = nil
        heldSummary = computedSummary
        busy = true
        scanning = true
        scanFinished = false
        scanResults = []
        scanProgress = 0
        scanMessage = "Preparing ECU list…"
        appendLog("=== Vehicle scan started")
        let scanStart = Date()
        let known: [KnownEcu]? = quick && !knownEcus.isEmpty ? knownEcus : nil
        appendLog(known == nil ? "full scan" : "quick scan of \(known!.count) known ECUs")
        defer { busy = false; scanning = false }
        let flag = abort
        flag.set(false)
        let key = activeProfileID ?? UUID()
        let cached = mapCache[key]
        do {
            let maps: (map: [UInt8: [String]], names: [UInt8: String]) = try await onWorker {
                if let c = cached { return c }
                return (EcuMap.build(ecuDir: folder.path), EcuMap.ecuNames(ecuDir: folder.path))
            }
            mapCache[key] = maps
            let sc = VehicleScanner(engine: e, interface: i, ecuDir: folder.path, map: maps.map, names: maps.names)
            scanner = sc
            scanMessage = "Connecting to the adapter…"
            let results: [EcuScanResult] = try await onWorker { [weak self] in
                e.abortJobFunc = { flag.isSet }
                e.setConfigProperty("EcuPath", folder.path)
                _ = try i.interfaceConnect()
                return sc.scan(known: known, progress: { f, m in
                    DispatchQueue.main.async { self?.scanProgress = f; self?.scanMessage = m }
                }, shouldStop: { flag.isSet })
            }
            scanResults = Self.sortScan(results)
            if !flag.isSet && !results.isEmpty { recordScan(scanResults) }
            scanFinished = !flag.isSet
            if scanFinished { lastFaultCheck = Date() }
            if known == nil && !flag.isSet && !results.isEmpty {
                knownEcus = results.compactMap { $0.known }
            }
            scanMessage = flag.isSet ? "Cancelled" : "Done"
            appendLog(String(format: "=== Vehicle scan finished in %.1f s: %d ECUs, %d faults", Date().timeIntervalSince(scanStart), results.count, results.reduce(0) { $0 + $1.faults.count }))
        } catch {
            errorMessage = describe(error)
        }
    }

    private static func sortScan(_ r: [EcuScanResult]) -> [EcuScanResult] {
        r.sorted {
            if ($0.faults.isEmpty) != ($1.faults.isEmpty) { return !$0.faults.isEmpty }
            return $0.address < $1.address
        }
    }

    /// Clears one ECU of the scan and reads it again.
    public func clearScanned(_ ecu: EcuScanResult) async {
        await ensureLiveStopped()
        guard let e = engine, let sc = scanner, !busy else { return }
        busy = true
        defer { busy = false }
        let flag = abort
        flag.set(false)
        let updated: EcuScanResult = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                let ok = sc.clear(ecu)
                var r = sc.reread(ecu)
                if !ok && r.error == nil { r.error = "The ECU did not accept the clear command." }
                cont.resume(returning: r)
            }
        }
        if let i = scanResults.firstIndex(where: { $0.address == ecu.address }) { scanResults[i] = updated }
        scanResults = Self.sortScan(scanResults)
        refreshSnapshot()
        // verify by the re-read: faults that are still there have a cause that is still present
        let remaining = updated.faults.filter { $0.isPresent }.count
        if remaining > 0, updated.error == nil {
            errorMessage = "\(ecu.name): \(remaining) fault\(remaining == 1 ? "" : "s") returned straight after clearing, so the cause is still present."
        }
    }

    /// Clears every ECU with faults except engine control units (their codes are kept as evidence).
    /// Freeze-frame style conditions of one fault of a scanned ECU.
    public func faultDetail(_ ecu: EcuScanResult, _ fault: Fault) async -> [(name: String, value: String)]? {
        await ensureLiveStopped()
        guard let sc = scanner, !busy else { return nil }
        busy = true
        defer { busy = false }
        return await withCheckedContinuation { cont in
            worker.async { cont.resume(returning: sc.detail(ecu, code: fault.code)) }
        }
    }

    public func clearAllScanned() async {
        for ecu in scanResults where !ecu.faults.isEmpty && !ecu.isEngineEcu {
            await clearScanned(ecu)
        }
    }

    // MARK: coding (read only)

    public struct CodingResult: Identifiable {
        public let id = UUID()
        public let ecu: KnownEcu
        public let fileName: String
        public let index: Int
        public let rows: [CodingRow]
        public let failures: [String]
        public let backup: URL?
        public let file: CodingFile
        public let blocks: [Int: [UInt8]]
    }

    @Published public var codingResult: CodingResult?
    @Published public var codingWritesEnabled: Bool = UserDefaults.standard.bool(forKey: "codingWritesEnabled") {
        didSet { UserDefaults.standard.set(codingWritesEnabled, forKey: "codingWritesEnabled"); if !codingWritesEnabled { pendingCoding = [] } }
    }
    /// Changes the user picked and has not written yet.
    @Published public var pendingCoding: [CodingChange] = []

    public struct CodingLogEntry: Codable, Identifiable, Hashable {
        public var id = UUID()
        public var time = Date()
        public var module: String
        public var changes: [String]
        public var result: String
        public var backupFile: String?
    }
    @Published public var codingLog: [CodingLogEntry] = {
        guard let d = UserDefaults.standard.data(forKey: "codingLog") else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([CodingLogEntry].self, from: d)) ?? []
    }()

    private func saveCodingLog() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(Array(codingLog.prefix(200))) { UserDefaults.standard.set(d, forKey: "codingLog") }
    }

    public var canWriteCoding: Bool {
        codingWritesEnabled && codingResult.map { CodingPolicy.canWrite(variant: $0.ecu.variant) } == true
    }

    /// Picks `choice` for a setting; choosing the value it already has removes the pending change.
    public func stageCoding(_ row: CodingRow, _ choice: CodingChoice) {
        guard let lib = codingLibrary else { return }
        pendingCoding.removeAll { $0.option.id == row.option.id }
        if choice.value != row.raw {
            pendingCoding.append(CodingEditor.change(row.option, to: choice, current: row.raw, keywords: lib.keywords))
        }
    }

    public func clearPendingCoding() { pendingCoding = [] }

    @Published public var codingWriteReport: CodingWriteReport?
    @Published public var codingWriteBackup: CodingBackup?

    /// Refuses unless the battery is strong enough: a write that stops halfway can leave a module unusable.
    private func batteryOK() async -> Bool {
        guard let e = engine else { return false }
        let volts: Double? = await withCheckedContinuation { cont in
            worker.async {
                let r = FixedLiveReader(engine: e, signals: [MiniSignals.battery])
                // the engine ECU holds the reading
                do { try EcuJobRunner(engine: e).open(address: 0x12, variant: "mvd1722"); try r.define(); cont.resume(returning: try r.read().values[MiniSignals.battery.id]) }
                catch { cont.resume(returning: nil) }
            }
        }
        if let v = volts, v < 12.0 {
            errorMessage = String(format: "Battery voltage is %.1f V. Connect a charger or start the engine before changing coding.", v)
            return false
        }
        if volts == nil { appendLog("coding: battery voltage could not be read") }
        return true
    }

    /// Writes the pending changes: backup first (already saved by the read), battery check, block write with
    /// checksum, read back. The result is kept for "Undo".
    public func writeCoding() async {
        await ensureLiveStopped()
        guard let result = codingResult, let lib = codingLibrary, let e = engine, !busy, !pendingCoding.isEmpty, canWriteCoding else { return }
        busy = true
        guard await batteryOK() else { busy = false; return }
        codingWriteReport = nil
        codingStatus = "Writing coding…"
        let changes = pendingCoding
        let flag = abort
        flag.set(false)
        let planned = CodingEditor.apply(changes, to: result.blocks)
        let diffs = CodingEditor.diffs(old: result.blocks, new: planned)
        let backup = CodingBackup(module: result.ecu.name, address: result.ecu.address, variant: result.ecu.variant, codingIndex: result.index, file: result.file.fileName, blocks: result.blocks)
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("coding-backups")
        let outcome: Result<CodingWriteReport, Error> = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                do {
                    if let dir { _ = try backup.save(in: dir) }       // a copy of exactly what is about to be replaced
                    let w = CodingWriter(engine: e)
                    cont.resume(returning: .success(try w.apply(address: result.ecu.address, variant: result.ecu.variant, file: result.file, current: result.blocks, diffs: diffs)))
                } catch { cont.resume(returning: .failure(error)) }
            }
        }
        codingStatus = ""
        busy = false
        var summary: String
        switch outcome {
        case .success(let r):
            codingWriteReport = r
            codingWriteBackup = backup
            summary = r.ok ? "written and verified" : "PROBLEM: " + r.problems.joined(separator: "; ")
            if r.ok { pendingCoding = [] }
        case .failure(let error):
            summary = "not written: " + ((error as? DiagFailure)?.description ?? describe(error))
            errorMessage = summary
        }
        codingLog.insert(CodingLogEntry(module: result.ecu.name, changes: changes.map { "\($0.name): \($0.oldText) → \($0.newText)" }, result: summary), at: 0)
        saveCodingLog()
        _ = lib
        await readCoding(result.ecu)
    }

    /// Puts the coding back as it was before the last write.
    public func restoreCoding() async {
        await ensureLiveStopped()
        guard let backup = codingWriteBackup, let lib = codingLibrary, let e = engine, !busy,
              let file = lib.file(variant: backup.variant, index: backup.codingIndex) else { return }
        busy = true
        guard await batteryOK() else { busy = false; return }
        codingStatus = "Restoring coding…"
        let flag = abort
        flag.set(false)
        let outcome: Result<CodingWriteReport, Error> = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                do { cont.resume(returning: .success(try CodingWriter(engine: e).restore(backup, file: file))) }
                catch { cont.resume(returning: .failure(error)) }
            }
        }
        codingStatus = ""
        busy = false
        let ecu = KnownEcu(address: backup.address, name: backup.module, group: "", variant: backup.variant)
        switch outcome {
        case .success(let r):
            let summary = r.ok || r.problems.isEmpty ? "restored" : "PROBLEM: " + r.problems.joined(separator: "; ")
            codingLog.insert(CodingLogEntry(module: backup.module, changes: ["restored the coding from before the last change"], result: summary), at: 0)
            if r.problems.isEmpty { codingWriteBackup = nil; codingWriteReport = nil } else { errorMessage = summary }
        case .failure(let error):
            errorMessage = (error as? DiagFailure)?.description ?? describe(error)
        }
        saveCodingLog()
        await readCoding(ecu)
    }
    @Published public var codingStatus = ""

    /// Known modules that the coding files cover.
    public var codingModules: [KnownEcu] {
        knownEcus.filter { CodingLibrary.supports(variant: $0.variant) }.sorted { $0.address < $1.address }
    }

    /// Reads a module's coding, decodes it and keeps a backup. Nothing is written to the car.
    public func readCoding(_ ecu: KnownEcu) async {
        await ensureLiveStopped()
        guard let e = engine, let lib = codingLibrary, !busy else { return }
        busy = true
        defer { busy = false }
        codingResult = nil
        pendingCoding = []
        codingStatus = "Reading \(ecu.name)…"
        let flag = abort
        flag.set(false)
        let backupDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("coding-backups")
        let outcome: Result<CodingResult, Error> = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                do {
                    let reader = CodingReader(engine: e)
                    let index = try reader.codingIndex(address: ecu.address, variant: ecu.variant)
                    guard let file = lib.file(variant: ecu.variant, index: index) else {
                        throw DiagFailure("No coding file for \(ecu.name) at coding index \(String(format: "%02X", index))")
                    }
                    let r = try reader.read(address: ecu.address, variant: ecu.variant, file: file)
                    let rows = CodingDecoder.rows(file: file, keywords: lib.keywords, blocks: r.blocks)
                    var url: URL?
                    if let dir = backupDir, !r.blocks.isEmpty {
                        url = try? CodingBackup(module: ecu.name, address: ecu.address, variant: ecu.variant, codingIndex: index, file: file.fileName, blocks: r.blocks).save(in: dir)
                    }
                    cont.resume(returning: .success(CodingResult(ecu: ecu, fileName: file.fileName, index: index, rows: rows, failures: r.failures, backup: url, file: file, blocks: r.blocks)))
                } catch { cont.resume(returning: .failure(error)) }
            }
        }
        codingStatus = ""
        switch outcome {
        case .success(let r): codingResult = r
        case .failure(let error): errorMessage = (error as? DiagFailure)?.description ?? describe(error)
        }
    }

    // MARK: identification

    @Published public var identities: [EcuIdentity] = []
    @Published public var identityProgress = ""

    /// Reads IDENT from every ECU the last full scan found.
    public func readIdentities() async {
        await ensureLiveStopped()
        guard let e = engine, !busy else { return }
        let known = knownEcus
        guard !known.isEmpty else { errorMessage = "Run a full scan first so the ECUs are known."; return }
        busy = true
        defer { busy = false; identityProgress = "" }
        let flag = abort
        flag.set(false)
        identities = []
        let progress: @Sendable (Int, Int) -> Void = { [weak self] i, n in
            Task { @MainActor in self?.identityProgress = "ECU \(i + 1) of \(n)" }
        }
        let result: [EcuIdentity] = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                cont.resume(returning: IdentityReader(engine: e).readAll(known, progress: progress, shouldStop: { flag.isSet }))
            }
        }
        identities = result
    }

    // MARK: service

    public struct ServiceLogEntry: Codable, Identifiable, Hashable {
        public var id = UUID()
        public var time = Date()
        public var title: String
        public var ecu: String
        public var before: String
        public var after: String
    }

    @Published public var serviceItems: [ServiceItem] = []
    @Published public var serviceStatus = ""
    @Published public var serviceRead = false
    @Published public var serviceLog: [ServiceLogEntry] = {
        guard let d = UserDefaults.standard.data(forKey: "serviceLog") else { return [] }
        return (try? JSONDecoder().decode([ServiceLogEntry].self, from: d)) ?? []
    }()

    private func saveServiceLog() {
        if let d = try? JSONEncoder().encode(Array(serviceLog.prefix(200))) { UserDefaults.standard.set(d, forKey: "serviceLog") }
    }

    private func variant(of address: UInt8) -> String? {
        let v = knownEcus.first { $0.address == address }?.variant
        return (v?.isEmpty ?? true) ? nil : v
    }

    /// Reads the service items of the engine ECU and the instrument cluster.
    public func readService() async {
        await ensureLiveStopped()
        guard let e = engine, !busy else { return }
        busy = true
        defer { busy = false }
        let flag = abort
        flag.set(false)
        let sources = ServiceData.sources.map { ($0.address, $0.name, variant(of: $0.address)) }
        serviceStatus = "Reading service data…"
        let result: (items: [ServiceItem], problems: [String]) = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                let reader = ServiceReader(engine: e)
                var items: [ServiceItem] = []
                var problems: [String] = []
                for (address, name, variant) in sources {
                    do { items += try reader.read(address: address, ecuName: name, variant: variant) }
                    catch { problems.append("\(name): \((error as? DiagFailure)?.description ?? "\(error)")") }
                }
                cont.resume(returning: (items, problems))
            }
        }
        serviceItems = result.items
        serviceRead = true
        serviceStatus = result.problems.isEmpty ? "" : result.problems.joined(separator: "\n")
    }

    /// Resets one service item (after the user confirmed) and records the change.
    public func resetService(_ item: ServiceItem) async {
        await ensureLiveStopped()
        guard let e = engine, !busy else { return }
        busy = true
        defer { busy = false }
        let flag = abort
        flag.set(false)
        let v = variant(of: item.address)
        let outcome: Result<(ServiceItem, ServiceItem?), Error> = await withCheckedContinuation { cont in
            worker.async {
                e.abortJobFunc = { flag.isSet }
                do { let r = try ServiceReader(engine: e).reset(item, variant: v); cont.resume(returning: .success((r.before, r.after))) }
                catch { cont.resume(returning: .failure(error)) }
            }
        }
        switch outcome {
        case .success(let r):
            serviceLog.insert(ServiceLogEntry(title: item.title, ecu: item.ecuName, before: r.0.summary,
                                              after: r.1?.summary ?? "not read back"), at: 0)
            saveServiceLog()
            if let after = r.1, let i = serviceItems.firstIndex(where: { $0.id == item.id }) { serviceItems[i] = after }
            if r.1 == nil { errorMessage = "The reset was sent but \(item.title) could not be read back." }
        case .failure(let error):
            errorMessage = (error as? DiagFailure)?.description ?? describe(error)
        }
    }

    public func run(job: String, args: String, results: String) async {
        await ensureLiveStopped()
        guard let e = engine else { errorMessage = "Not connected"; return }
        errorMessage = nil
        busy = true
        defer { busy = false }
        let flag = abort
        flag.set(false)
        do {
            let sets: [ResultSet] = try await onWorker {
                e.abortJobFunc = { flag.isSet }
                e.argString = args
                e.resultsRequests = results
                try e.executeJob(job)
                return e.resultSets ?? []
            }
            sections = Self.makeSections(sets, includeSystem: showSystemResults)
        } catch {
            errorMessage = describe(error)
        }
    }

    private func describe(_ error: Error) -> String {
        if let e = error as? DiagException { return e.code.text }
        if let e = error as? DiagFailure { return e.message }
        return error.localizedDescription
    }

    // MARK: result formatting

    static func makeSections(_ sets: [ResultSet], includeSystem: Bool) -> [ResultSection] {
        var out: [ResultSection] = []
        for (index, set) in sets.enumerated() {
            if index == 0 && !includeSystem { continue }
            let rows = set.values.sorted { $0.name < $1.name }.map { r in
                ResultRow(name: r.name, type: "\(r.type)".dropFirst(4).uppercased(), text: Self.text(r.value))
            }
            out.append(ResultSection(title: index == 0 ? "System" : "Set \(index)", rows: rows))
        }
        return out
    }

    static func text(_ v: ResultValue) -> String {
        switch v {
        case .int(let i): return "\(i)"
        case .double(let d): return String(format: "%g", d)
        case .string(let s): return s
        case .bytes(let b): return b.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
    }
}


/// Writes the trace to Documents/trace-latest.txt (the previous session is kept as trace-previous.txt), so it can be
/// copied off the phone from Finder or the Files app even after the app was closed.
final class TraceFile: @unchecked Sendable {
    static let shared = TraceFile()
    private let queue = DispatchQueue(label: "engine.trace")
    private var handle: FileHandle?

    private init() {
        queue.async { [self] in
            guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let latest = dir.appendingPathComponent("trace-latest.txt")
            let previous = dir.appendingPathComponent("trace-previous.txt")
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: latest, to: previous)
            FileManager.default.createFile(atPath: latest.path, contents: nil)
            handle = try? FileHandle(forWritingTo: latest)
        }
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    func write(_ line: String) {
        queue.async { [self] in
            handle?.write(Data((line + "\n").utf8))
        }
    }
}
