import SwiftUI
import MiniMeterCore

/// Message and fix for a Bluetooth radio or permission problem.
struct BluetoothProblem: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        switch session.bluetoothStatus {
        case .off:
            problem("Bluetooth is turned off",
                    "Turn it on in Control Centre (swipe down from the top right corner and tap the Bluetooth button). Airplane mode also switches it off. The search starts by itself once it is on.",
                    settings: false)
        case .denied:
            problem("Mini Meter is not allowed to use Bluetooth",
                    "Open Settings, tap Mini Meter and switch Bluetooth on. Without that permission the adapter cannot be found.",
                    settings: true)
        case .unsupported:
            problem("This device cannot use Bluetooth LE", "An iPhone or iPad with Bluetooth is needed to talk to the adapter.", settings: false)
        case .unknown, .on:
            EmptyView()
        }
    }

    private func problem(_ title: String, _ text: String, settings: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.red)
            Text(text).font(.subheadline)
            if settings { Button("Open Settings") { session.openAppSettings() }.buttonStyle(.borderedProminent) }
        }
    }
}

/// The adapter search: live progress, the devices found, what to do when nothing turns up.
struct AdapterFinderSections: View {
    @EnvironmentObject var session: DiagnosticSession
    @State private var othersOpen = false
    @State private var othersTouched = false

    private var adapters: [BleDevice] { session.devices.filter { $0.looksLikeAdapter } }
    private var others: [BleDevice] { session.devices.filter { !$0.looksLikeAdapter } }

    var body: some View {
        if session.bluetoothStatus == .off || session.bluetoothStatus == .denied || session.bluetoothStatus == .unsupported {
            Section { BluetoothProblem() }
        } else if !session.isConnected {
            Section { progress }
        }

        if let f = session.connectFailure {
            Section {
                Label(f, systemImage: "xmark.octagon.fill").font(.subheadline).foregroundStyle(.red)
            }
        }

        if !session.isConnected {
            Section {
                ForEach(adapters) { d in row(d, strong: true) }
                if adapters.isEmpty {
                    Text(session.state == .scanning ? "None yet…" : "Nothing found. Tap Scan to search again.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("OBD adapters")
            } footer: {
                Text("Tap your adapter to connect. There is no need to pair it in the iPhone's Bluetooth settings.")
            }

            if !others.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: Binding(
                        get: { othersTouched ? othersOpen : adapters.isEmpty },
                        set: { othersOpen = $0; othersTouched = true })) {
                        ForEach(others) { d in row(d, strong: false) }
                    } label: {
                        Text("All other Bluetooth devices (\(others.count))")
                    }
                } footer: {
                    Text("Some adapters show up without a recognisable name. If you can't see yours above, try the ones with the strongest signal (the number closest to zero) while standing next to the adapter.")
                }
            }
        }

        Section {
            NavigationLink { TroubleshootView() } label: { Label("Can't find your adapter?", systemImage: "questionmark.circle") }
            ShareLink(item: session.diagnosticReport()) { Label("Send a diagnostic report", systemImage: "square.and.arrow.up") }
        } footer: {
            Text("The report lists the Bluetooth devices this phone can see and what the app did. It helps to work out a problem remotely.")
        }
    }

    // MARK: pieces

    @ViewBuilder private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let secs = session.scanStartedAt.map { Int((session.scanEndedAt ?? ctx.date).timeIntervalSince($0)) } ?? 0
            VStack(alignment: .leading, spacing: 8) {
                switch session.state {
                case .scanning:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Searching… \(secs) s").font(.headline)
                    }
                    Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    if secs >= 12 && adapters.isEmpty { noneFound }
                case .connecting(let n):
                    HStack(spacing: 10) { ProgressView(); Text("Connecting to \(n)…").font(.headline) }
                    Text("This can take up to 10 seconds.").font(.subheadline).foregroundStyle(.secondary)
                case .reconnecting(let n):
                    HStack(spacing: 10) { ProgressView(); Text("Reconnecting to \(n)…").font(.headline) }
                default:
                    if session.scanStartedAt == nil {
                        Text("Make sure the adapter is plugged into the car and the ignition is on, then tap Scan.")
                            .font(.subheadline)
                    } else {
                        Text(adapters.isEmpty ? "No adapter found" : "Search stopped").font(.headline)
                        Text(summary).font(.subheadline).foregroundStyle(.secondary)
                        if adapters.isEmpty { noneFound }
                    }
                }
            }
        }
    }

    private var summary: String {
        let n = session.devices.count
        if n == 0 { return "No Bluetooth devices seen yet." }
        let a = adapters.count
        return "\(n) Bluetooth device\(n == 1 ? "" : "s") nearby, \(a) that look\(a == 1 ? "s" : "") like an OBD adapter."
    }

    private var noneFound: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Check these first").font(.subheadline.weight(.semibold))
            Group {
                Text("• The adapter is pushed fully into the car's OBD socket and its light is on.")
                Text("• The ignition is on (the car must power the socket).")
                Text("• No other phone or OBD app is connected to it. Unplug it for 10 seconds to reset.")
                Text("• It is a Bluetooth LE adapter. Older \"classic\" Bluetooth adapters don't work with iPhones.")
            }
            .font(.footnote)
            if !others.isEmpty {
                Text("Your adapter may be in the list of other Bluetooth devices below.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ d: BleDevice, strong: Bool) -> some View {
        Button {
            Task { await session.connect(d) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.name).foregroundStyle(.primary)
                    if d.rssi < -85 { Text("Weak signal: move the phone closer").font(.caption).foregroundStyle(.orange) }
                }
                Spacer()
                signal(d.rssi)
                Text("\(d.rssi) dBm").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .disabled(session.isConnected || { if case .connecting = session.state { return true } else { return false } }())
    }

    private func signal(_ rssi: Int) -> some View {
        let bars = rssi > -60 ? 3 : rssi > -75 ? 2 : rssi > -90 ? 1 : 0
        return Image(systemName: "cellularbars", variableValue: Double(bars) / 3.0).foregroundStyle(bars == 0 ? .orange : .accentColor)
    }
}

/// A step-by-step checklist, ordered by how often each one turns out to be the cause.
struct TroubleshootView: View {
    @EnvironmentObject var session: DiagnosticSession

    var body: some View {
        List {
            Section("This phone right now") {
                switch session.bluetoothStatus {
                case .on: Label("Bluetooth is on and allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .off: Label("Bluetooth is off. Turn it on in Control Centre.", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                case .denied:
                    Label("Bluetooth is not allowed for Mini Meter", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                    Button("Open Settings") { session.openAppSettings() }
                case .unsupported: Label("Bluetooth LE is not available on this device", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                case .unknown: Label("Bluetooth state not known yet. Tap Scan on the previous screen.", systemImage: "questionmark.circle")
                }
                let n = session.devices.count
                Label(n == 0 ? "No Bluetooth devices seen in the last search" : "\(n) Bluetooth devices seen in the last search",
                      systemImage: n == 0 ? "circle" : "checkmark.circle.fill")
                    .foregroundStyle(n == 0 ? Color.secondary : Color.green)
            }

            step("1. Is the adapter powered?", [
                "Push it firmly into the OBD socket (under the dash, driver's side).",
                "Its light should be on. If not, the socket has no power: turn the ignition on (without starting is fine) or open and close the driver's door.",
                "Some cars switch the socket off when locked. Sit in the car with the ignition on.",
                "Try unplugging it for 10 seconds, then plug it back in. This also clears a stuck connection.",
            ])
            step("2. Is something else connected to it?", [
                "These adapters accept only one Bluetooth connection. If another phone, tablet or OBD app is connected, this app can't see or reach it.",
                "Force-quit other OBD apps on this phone. Apps in the background can keep hold of the adapter.",
                "Switch Bluetooth off on any other phone that has used the adapter, or unplug the adapter for 10 seconds.",
            ])
            step("3. Is it a Bluetooth LE adapter?", [
                "iPhones only work with Bluetooth LE (also called Bluetooth 4.0 or Smart) adapters, such as the vLinker MC+ or MC-IOS.",
                "Cheap \"classic\" adapters usually show up in the iPhone's own Settings > Bluetooth list as \"OBDII\". Those cannot work with Mini Meter, and pairing them there does nothing.",
                "If your adapter has a mode or Android / iOS switch, set it to iOS or BLE.",
            ])
            step("4. Check permissions", [
                "Settings > Mini Meter > Bluetooth must be on.",
                "Bluetooth must be on in Control Centre, and Airplane mode off.",
            ])
            step("5. Distance and signal", [
                "Stay within about 3 metres of the adapter, with the phone in the car.",
                "A weak signal (-85 dBm or lower) can fail to connect. Move closer.",
            ])
            step("6. Restart things", [
                "Switch Bluetooth off and on again.",
                "Force-quit Mini Meter (swipe it away) and open it again.",
                "Restart the phone.",
            ])

            Section {
                ShareLink(item: session.diagnosticReport()) { Label("Send a diagnostic report", systemImage: "square.and.arrow.up") }
            } header: {
                Text("Still stuck?")
            } footer: {
                Text("Run a search first so the report includes the devices this phone can see, then send it.")
            }
        }
        .navigationTitle("Can't find your adapter?")
        .navigationBarTitleDisplayModeInline()
    }

    private func step(_ title: String, _ lines: [String]) -> some View {
        Section(title) {
            ForEach(lines, id: \.self) { Text($0).font(.subheadline) }
        }
    }
}

extension View {
    @ViewBuilder func navigationBarTitleDisplayModeInline() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

/// The adapter search as a sheet, opened from the "not connected" screens.
struct FindAdapterSheet: View {
    @EnvironmentObject var session: DiagnosticSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List { AdapterFinderSections() }
                .navigationTitle("Find your adapter")
                .navigationBarTitleDisplayModeInline()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        if session.state == .scanning { Button("Stop") { session.stopScan() } }
                        else if !session.isConnected { Button("Scan") { Task { await session.startScan() } } }
                    }
                }
        }
        .onAppear { session.beginFindingAdapter() }
        .onDisappear { session.endFindingAdapter() }
        .onChange(of: session.isConnected) { _, c in if c { dismiss() } }
    }
}
