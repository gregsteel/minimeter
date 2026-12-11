import SwiftUI
import MiniMeterCore
#if canImport(UIKit)
import UIKit
#endif

/// Inside view of the N18: valve timing and Valvetronic, fuel and boost control, combustion, per-cylinder health.
struct EngineView: View {
    @EnvironmentObject var session: DiagnosticSession

    private func v(_ s: LiveSignal) -> Double? {
        // the air flow reading is meaningless while the engine is stopped
        if s.id == MiniSignals.airFlow.id, (session.liveValues[MiniSignals.rpm.id] ?? 0) < 100 { return nil }
        return session.liveValues[s.id]
    }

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
            if session.isConnected { session.startLive(signals: EngineSignals.all, owner: "engine") }
        }
        .onChange(of: session.isConnected) { _, connected in
            if connected { session.startLive(signals: EngineSignals.all, owner: "engine") }
        }
        .onDisappear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
            session.stopLive(owner: "engine")
        }
    }

    /// Differences that say more than the single values.
    private var findings: [(text: String, level: LiveSignal.Level)] {
        var out: [(String, LiveSignal.Level)] = []
        if let a = v(EngineSignals.valvetronic), let t = v(EngineSignals.valvetronicTarget), abs(a - t) > 3 {
            out.append((String(format: "Valvetronic is %.1f° from its target", a - t), abs(a - t) > 8 ? .alarm : .warning))
        }
        if let l = v(EngineSignals.valvetronicLimp), l != 0 {
            out.append(("The ECU reports Valvetronic limp-home", .alarm))
        }
        return out
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !session.liveStatus.isEmpty {
                    Label(session.liveStatus, systemImage: session.liveRunning ? "hourglass" : "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(session.liveRunning ? Color.secondary : Color.orange)
                }
                if !findings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, f in
                            Label(f.text, systemImage: f.level == .alarm ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .font(.subheadline).foregroundStyle(f.level == .alarm ? Color.red : Color.orange)
                        }
                    }
                }
                ForEach(EngineSignals.sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(section.title).font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: section.signals.count > 5 ? 120 : 150), spacing: 10)], spacing: 10) {
                            ForEach(section.signals) { s in
                                SignalTile(signal: s, value: v(s), peak: session.livePeaks[s.id])
                            }
                        }
                    }
                }
                HStack {
                    Button { session.resetLivePeaks() } label: { Label("Reset peaks", systemImage: "arrow.counterclockwise") }
                    Spacer()
                    if session.liveRunning {
                        Text(String(format: "%.1f readings per second", session.liveRate)).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding()
        }
    }
}

/// The Dashboard tab: the driving dashboard, or the engine's inside view.
struct LiveHostView: View {
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ConnectionBadge()
                    .frame(maxWidth: 130, alignment: .leading)
                Picker("Page", selection: $page) {
                    Text("Driving").tag(0)
                    Text("Engine").tag(1)
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            if page == 0 { DashboardView() } else { EngineView() }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}
