import SwiftUI
import MiniMeterCore

struct IdentityView: View {
    @EnvironmentObject var session: DiagnosticSession

    private var report: String { IdentityReport.text(session.identities, vehicle: "MINI Cooper S (R56)") }

    var body: some View {
        List {
            if session.knownEcus.isEmpty {
                Text("Run a full scan on the Faults tab first, so the control units are known.").foregroundStyle(.secondary)
            }
            if session.busy && session.identities.isEmpty {
                HStack { ProgressView(); Text(session.identityProgress.isEmpty ? "Reading…" : session.identityProgress).padding(.leading, 8) }
            }
            ForEach(session.identities) { id in
                Section("\(id.name)  \(id.addressText)") {
                    if let e = id.error { Text(e).foregroundStyle(.orange).font(.footnote) }
                    ForEach(id.fields, id: \.self) { f in
                        HStack {
                            Text(f.label).foregroundStyle(.secondary)
                            Spacer()
                            Text(f.value).monospacedDigit().multilineTextAlignment(.trailing)
                        }
                        .font(.subheadline)
                    }
                    Text(id.variant).font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .navigationTitle("Identification")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                HStack {
                    if !session.identities.isEmpty { ShareLink(item: report) }
                    Button { Task { await session.readIdentities() } } label: { Label("Read", systemImage: "arrow.clockwise") }
                        .disabled(session.busy || !session.isConnected || session.knownEcus.isEmpty)
                }
            }
        }
        .task { if session.identities.isEmpty, session.isConnected, !session.knownEcus.isEmpty { await session.readIdentities() } }
    }
}
