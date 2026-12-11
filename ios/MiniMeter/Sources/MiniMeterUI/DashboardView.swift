import SwiftUI
import MiniMeterCore
#if canImport(UIKit)
import UIKit
#endif

private extension LiveSignal.Level {
    var color: Color {
        switch self {
        case .normal: return .green
        case .warning: return .orange
        case .alarm: return .red
        }
    }
}

/// Open ring gauge with the value in the middle.
struct ArcGauge: View {
    let title: String
    let value: Double?
    let range: ClosedRange<Double>
    let unit: String
    var decimals = 0
    var color: Color = .green
    var size: CGFloat = 150

    private var fraction: Double {
        guard let v = value else { return 0 }
        return max(0, min(1, (v - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        ZStack {
            Circle().trim(from: 0.12, to: 0.88)
                .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(90))
            Circle().trim(from: 0.12, to: 0.12 + 0.76 * fraction)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(90))
            VStack(spacing: 0) {
                Text(value.map { String(format: "%.\(decimals)f", $0) } ?? "–")
                    .font(.system(size: size * 0.26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                Text(unit).font(.system(size: size * 0.10)).foregroundStyle(.secondary)
                Text(title).font(.system(size: size * 0.10, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.2), value: fraction)
    }
}

struct SignalTile: View {
    let signal: LiveSignal
    let value: Double?
    let peak: (min: Double, max: Double)?

    private var level: LiveSignal.Level { value.map { signal.level(for: $0) } ?? .normal }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(signal.title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value.map { String(format: "%.\(signal.decimals)f", $0) } ?? "–")
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(level == .normal ? Color.primary : level.color)
                Text(signal.unit).font(.footnote).foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
                .tint(level.color)
            if let p = peak {
                Text("min \(String(format: "%.\(signal.decimals)f", p.min))  max \(String(format: "%.\(signal.decimals)f", p.max))")
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemBackground)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(level == .normal ? Color.clear : level.color, lineWidth: 2))
    }

    private var fraction: Double {
        guard let v = value else { return 0 }
        return max(0, min(1, (v - signal.range.lowerBound) / (signal.range.upperBound - signal.range.lowerBound)))
    }
}

struct DashboardView: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var exportURL: URL?
    @State private var showing = false

    private func v(_ s: LiveSignal) -> Double? {
        // the air flow reading is meaningless while the engine is stopped
        if s.id == MiniSignals.airFlow.id, (session.liveValues[MiniSignals.rpm.id] ?? 0) < 100 { return nil }
        return session.liveValues[s.id]
    }

    private var engineWarm: Bool { (v(MiniSignals.coolant) ?? 0) >= 85 }

    private let tiles: [LiveSignal] = [MiniSignals.speed, MiniSignals.coolant, MiniSignals.coolantOut, MiniSignals.intakeAir,
                                       MiniSignals.battery, MiniSignals.throttle, MiniSignals.airFlow, MiniSignals.ignition,
                                       MiniSignals.lambdaControl, MiniSignals.intakeCam, MiniSignals.exhaustCam]

    var body: some View {
        Group {
            if !session.isConnected, !session.liveRunning {
                ConnectionPlaceholder()
            } else if session.ecuFolder == nil {
                ContentUnavailableView("No ECU files", systemImage: "folder.badge.questionmark",
                                       description: Text("Add your ECU folder on the Setup tab."))
            } else {
                content
            }
        }
        .onAppear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
            showing = true
            Task { await session.prepareLive(owner: "dashboard", stillWanted: { showing }) }
        }
        .onChange(of: session.isConnected) { _, connected in
            if connected, showing { Task { await session.prepareLive(owner: "dashboard", stillWanted: { showing }) } }
        }
        .task {
            // look at the fault memories again every so often while the dashboard is up (a short pause in the readings)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if showing, session.isConnected, !session.busy, !session.knownEcus.isEmpty {
                    await session.prepareLive(owner: "dashboard", force: true, stillWanted: { showing })
                }
            }
        }
        .onDisappear {
            showing = false
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
            session.stopLive(owner: "dashboard")
        }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !session.liveStatus.isEmpty {
                    Label(session.liveStatus, systemImage: session.liveRunning ? "hourglass" : "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(session.liveRunning ? Color.secondary : Color.orange)
                }

                gauges

                ActiveFaultsCard()

                if engineWarm {
                    Label("Engine warm", systemImage: "thermometer.sun").font(.footnote).foregroundStyle(.green)
                } else if session.liveValues[MiniSignals.coolant.id] != nil {
                    Label("Warming up - go easy on the throttle", systemImage: "thermometer.low").font(.footnote).foregroundStyle(.orange)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(tiles) { s in
                        SignalTile(signal: s, value: v(s), peak: session.livePeaks[s.id])
                    }
                }

                controls
            }
            .padding()
        }
    }

    private var coolantColor: Color {
        guard let c = v(MiniSignals.coolant) else { return .gray }
        let level = MiniSignals.coolant.level(for: c)
        if level != .normal { return level.color }
        return c < 70 ? .blue : .green
    }

    private var gauges: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
            ArcGauge(title: "Engine speed", value: v(MiniSignals.rpm), range: 0...7000, unit: "rpm",
                     color: (v(MiniSignals.rpm) ?? 0) > MiniSignals.rpm.warnHigh ?? 9999 ? .red : .green, size: 150)
            ArcGauge(title: "Coolant", value: v(MiniSignals.coolant), range: 40...130, unit: "°C", decimals: 0,
                     color: coolantColor, size: 150)
            ArcGauge(title: "Torque request", value: v(MiniSignals.torque), range: -50...250, unit: "Nm",
                     color: .blue, size: 150)
            Button {
                Task { await session.prepareLive(owner: "dashboard", force: true, stillWanted: { showing }) }
            } label: {
                FaultGauge(summary: session.faultSummary, checking: session.scanning, size: 150)
            }
            .buttonStyle(.plain)
            .disabled(!session.isConnected || session.busy)
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                if session.liveRunning {
                    Button { session.stopLive() } label: { Label("Pause", systemImage: "pause.fill") }
                } else {
                    Button { session.startLive(owner: "dashboard") } label: { Label("Resume", systemImage: "play.fill") }
                        .disabled(!session.isConnected)
                }
                Spacer()
                Button { session.resetLivePeaks() } label: { Label("Reset peaks", systemImage: "arrow.counterclockwise") }
            }
            HStack {
                Button { session.toggleLiveRecording() } label: {
                    Label(session.liveRecording ? "Stop recording (\(session.liveRecordedRows))" : "Record to CSV",
                          systemImage: session.liveRecording ? "stop.circle.fill" : "record.circle")
                }
                .tint(session.liveRecording ? .red : .accentColor)
                Spacer()
                if !session.liveRecording, session.liveRecordedRows > 0 {
                    if let url = exportURL {
                        ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("Save file") { exportURL = session.exportLiveCSV() }
                    }
                }
            }
            if session.liveRunning {
                Text(String(format: "%.1f readings per second", session.liveRate))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.bordered)
        .onChange(of: session.liveRecording) { _, now in if now { exportURL = nil } }
    }
}

/// Green when no fault is active, orange when faults are only stored, red when one is active.
struct FaultGauge: View {
    let summary: DiagnosticSession.FaultSummary
    let checking: Bool
    var size: CGFloat = 150

    private var color: Color {
        switch summary {
        case .unknown: return .gray
        case .none: return .green
        case .stored: return .orange
        case .active: return .red
        }
    }

    private var symbol: String {
        switch summary {
        case .unknown: return "questionmark"
        case .none: return "checkmark"
        case .stored, .active: return "exclamationmark"
        }
    }

    private var detail: String {
        if checking { return "checking…" }
        switch summary {
        case .unknown: return "not checked"
        case .none: return "none active"
        case .stored(let n): return "\(n) stored"
        case .active(let n): return "\(n) active"
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
            VStack(spacing: 2) {
                if checking {
                    ProgressView()
                } else {
                    Image(systemName: symbol).font(.system(size: size * 0.26, weight: .bold)).foregroundStyle(color)
                }
                Text(detail).font(.system(size: size * 0.10)).foregroundStyle(.secondary)
                Text("Faults").font(.system(size: size * 0.10, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .combine)
    }
}

/// The adapter link at a glance: a dot and the adapter name.
struct ConnectionBadge: View {
    @EnvironmentObject var session: DiagnosticSession

    private var info: (text: String, color: Color) {
        switch session.state {
        case .connected(let n): return (n, .green)
        case .connecting: return ("Connecting…", .orange)
        case .reconnecting: return ("Reconnecting…", .orange)
        case .scanning: return ("Searching…", .orange)
        case .disconnected: return ("Not connected", .red)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(info.color).frame(width: 9, height: 9)
            Text(info.text).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Shown by the screens that need the adapter while it is not connected: says what is going on.
struct ConnectionPlaceholder: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var finding = false

    private var bluetoothBlocked: Bool { session.bluetoothStatus == .off || session.bluetoothStatus == .denied }

    var body: some View {
        VStack(spacing: 14) {
            if bluetoothBlocked {
                BluetoothProblem().frame(maxWidth: 420, alignment: .leading)
            } else {
                content
            }
            if !session.isConnected, !bluetoothBlocked {
                Button("Find my adapter") { finding = true }
                    .buttonStyle(.bordered)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $finding) { FindAdapterSheet() }
    }

    @ViewBuilder private var content: some View {
        switch session.linkStatus {
        case .working(let text):
            ProgressView().controlSize(.large)
            Text(text).font(.headline)
            Text("The adapter needs power from the car: ignition on, adapter plugged in.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        case .notFound(let name):
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("\(name) not found").font(.headline)
            Text("Is the adapter plugged in, its light on, the ignition on, and nothing else (another phone or app) connected to it?")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Try again") { session.retryConnect() }.buttonStyle(.borderedProminent)
        case .noAdapterChosen:
            Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Connect your adapter").font(.headline)
            Text("Plug the adapter into the car, turn the ignition on, then tap Find my adapter. You only need to do this once.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        case .idle(let name):
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Not connected").font(.headline)
            if let name {
                Button("Connect to \(name)") { session.retryConnect() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

/// Under the gauges when a fault is active: where it is and how serious it is.
struct ActiveFaultsCard: View {
    @EnvironmentObject var session: DiagnosticSession
    @EnvironmentObject var translator: TranslationStore

    private var active: [FaultFinding] {
        (session.snapshot?.findings ?? [])
            .filter { !$0.inInfoMemory && $0.severity >= .present }
            .sorted { $0.severity != $1.severity ? $0.severity > $1.severity : $0.ecuAddress < $1.ecuAddress }
    }

    private func color(_ s: FaultSeverity) -> Color { s == .warning ? .red : .orange }

    var body: some View {
        if case .active = session.faultSummary, !active.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(active.prefix(4)) { f in
                    // "Engine and exhaust, VANOS, Intake: regulator malfunction, camshaft jam"
                    (Text(f.system.rawValue + ", ").fontWeight(.semibold).foregroundColor(color(f.severity)) + Text(translator.english(f.location) ?? f.location))
                        .font(.subheadline)
                }
                if active.count > 4 {
                    Text("+ \(active.count - 4) more on the Faults tab").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.red.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.red.opacity(0.5), lineWidth: 1))
            .onAppear { for f in active { translator.request(f.location) } }
        }
    }
}
