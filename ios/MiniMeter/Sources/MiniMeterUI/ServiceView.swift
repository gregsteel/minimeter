import SwiftUI
import MiniMeterCore

private extension ServiceItem {
    var color: Color { urgency == 2 ? .red : (urgency == 1 ? .orange : .green) }
    var progress: Double? {
        if let a = availability { return Double(max(0, min(100, a))) / 100 }
        if let p = remainingPercent { return Double(max(0, min(100, p))) / 100 }
        if let km = remainingKm, let total = intervalKm, total > 0 { return Double(max(0, min(total, km))) / Double(total) }
        return nil
    }
}

struct ServiceRow: View {
    let item: ServiceItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.title).font(.headline)
                Spacer()
                Text(item.summary).font(.subheadline.weight(.semibold)).foregroundStyle(item.color).monospacedDigit()
            }
            if let p = item.progress { ProgressView(value: p).tint(item.color) }
            HStack(spacing: 12) {
                if let due = item.dueText { Label("Due \(due)", systemImage: "calendar") }
                if let n = item.serviceCount { Label("\(n) services", systemImage: "wrench") }
                if let km = item.intervalKm {
                    Label("every \(km) km" + (item.intervalMonths.map { " / \($0) mo" } ?? ""), systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct ServiceView: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var pending: ServiceItem?
    @State private var showLog = false

    var body: some View {
        Group {
            if !session.isConnected && !session.serviceRead {
                ConnectionPlaceholder()
            } else if session.ecuFolder == nil {
                ContentUnavailableView("No ECU files", systemImage: "folder.badge.questionmark",
                                       description: Text("Add your ECU folder on the Setup tab."))
            } else {
                list
            }
        }
        .navigationTitle("Service")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await session.readService() } } label: { Label("Read", systemImage: "arrow.clockwise") }
                    .disabled(!session.isConnected || session.busy)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { showLog = true } label: { Label("Changes", systemImage: "clock.arrow.circlepath") }
                    .disabled(session.serviceLog.isEmpty)
            }
        }
        .sheet(isPresented: $showLog) { NavigationStack { ServiceLogView() } }
        .task {
            if session.isConnected, !session.serviceRead { await session.readService() }
        }
        .onChange(of: session.isConnected) { _, connected in
            if connected, !session.serviceRead { Task { await session.readService() } }
        }
        .confirmationDialog(pending.map { "Reset \($0.title)?" } ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                if let p = pending { Task { await session.resetService(p) } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            if let p = pending {
                Text("Currently \(p.summary). This tells the \(p.ecuName.lowercased()) the service was done: the interval restarts and the service count goes up by one. Only do this after the work has actually been done.")
            }
        }
    }

    private var list: some View {
        List {
            if session.busy && session.serviceItems.isEmpty {
                HStack { ProgressView(); Text("Reading…").padding(.leading, 8) }
            }
            if !session.serviceStatus.isEmpty {
                Label(session.serviceStatus, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            ForEach(Dictionary(grouping: session.serviceItems, by: { $0.ecuName }).keys.sorted(), id: \.self) { ecu in
                Section(ecu) {
                    ForEach(session.serviceItems.filter { $0.ecuName == ecu }) { item in
                        ServiceRow(item: item)
                            .swipeActions(edge: .trailing) {
                                Button("Reset") { pending = item }.tint(.orange)
                            }
                            .contextMenu { Button("Mark as serviced…", systemImage: "checkmark.circle") { pending = item } }
                    }
                }
            }
            if session.serviceRead && session.serviceItems.isEmpty && session.serviceStatus.isEmpty {
                Text("The car reported no service items.").foregroundStyle(.secondary)
            }
            if session.serviceRead {
                Section {
                    Text("Swipe an item left, or press and hold, to mark it as serviced. Each reset is logged under Changes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .refreshable { await session.readService() }
    }
}

struct ServiceLogView: View {
    @EnvironmentObject var session: DiagnosticSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(session.serviceLog) { e in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(e.title) (\(e.ecu))").font(.headline)
                Text("\(e.before) → \(e.after)").font(.subheadline).monospacedDigit()
                Text(e.time.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Changes")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}
