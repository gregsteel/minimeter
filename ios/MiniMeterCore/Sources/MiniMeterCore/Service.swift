import Foundation

/// One service (condition based service) item: how much is left until the car asks for it.
public struct ServiceItem: Identifiable, Sendable, Hashable, Codable {
    public var id: String { "\(address)-\(code)" }
    public let address: UInt8
    public let ecuName: String
    /// Item number in the ECU's service table.
    public let code: Int
    /// Short key the reset job expects (Oel, Br_v, ...).
    public let key: String
    public let title: String
    /// Remaining distance in km, if the ECU counts in distance.
    public let remainingKm: Int?
    /// Remaining days, if the ECU counts in time.
    public let remainingDays: Int?
    /// Remaining life in percent, if the ECU counts in percent.
    public let remainingPercent: Int?
    /// Percent of the interval still available (nil = not reported).
    public let availability: Int?
    /// How many times this item has been serviced (nil = not reported).
    public let serviceCount: Int?
    /// Target month/year for date based items (inspection, emissions).
    public let dueMonth: Int?
    public let dueYear: Int?
    /// Forecast interval in km / months (nil = not reported).
    public let intervalKm: Int?
    public let intervalMonths: Int?

    public var summary: String {
        if let km = remainingKm { return "\(km) km left" }
        if let d = remainingDays { return "\(d) days left" }
        if let p = remainingPercent { return "\(p) % left" }
        if let a = availability { return "\(a) % left" }
        return "no value"
    }

    public var dueText: String? {
        guard let m = dueMonth, let y = dueYear, (1...12).contains(m) else { return nil }
        return String(format: "%02d/%d", m, 2000 + y)
    }

    /// 0 fine, 1 soon, 2 due.
    public var urgency: Int {
        if let km = remainingKm { return km <= 0 ? 2 : (km < 2000 ? 1 : 0) }
        if let d = remainingDays { return d <= 0 ? 2 : (d < 30 ? 1 : 0) }
        if let p = remainingPercent ?? availability { return p <= 5 ? 2 : (p < 20 ? 1 : 0) }
        return 0
    }
}

public enum ServiceData {
    /// Item number -> (reset key, English name).
    static let known: [Int: (key: String, title: String)] = [
        0x01: ("Oel", "Engine oil"), 0x02: ("Br_v", "Front brake pads"), 0x03: ("Brfl", "Brake fluid"),
        0x04: ("Filt", "Cabin microfilter"), 0x06: ("Br_h", "Rear brake pads"), 0x07: ("CSF", "Particulate filter"),
        0x08: ("Batt", "Battery"), 0x09: ("QMV", "QMV-H oil"), 0x0A: ("ZKrz_a", "Spark plugs (adaptive)"),
        0x0D: ("NOx_a", "NOx additive"), 0x10: ("ZKrz", "Spark plugs"), 0x11: ("Sic", "Vehicle check"),
        0x12: ("Kfl", "Coolant"), 0x13: ("H2", "H2 check"), 0x14: ("Ueb", "Handover inspection"),
        0x15: ("Efk", "Run-in check"), 0x16: ("DAD", "Particulate filter additive"), 0x20: ("TUV", "Vehicle inspection"),
        0x21: ("AU", "Emissions test"), 0x23: ("DKG", "Dual-clutch gearbox oil"),
    ]

    public static func title(forCode code: Int) -> String { known[code]?.title ?? String(format: "Item 0x%02X", code) }

    /// Builds the items from the result sets of CBS_DATEN_LESEN.
    public static func parse(_ sets: [ResultSet], address: UInt8, ecuName: String) -> [ServiceItem] {
        var items: [ServiceItem] = []
        for set in sets.dropFirst() {
            guard let id = set["ID_FN_CBS_MESS_WERT"]?.value.asInt.map({ Int($0) }), let entry = known[id] else { continue }
            func int(_ k: String) -> Int? { set[k]?.value.asInt.map { Int($0) } }
            let unit = set["RMMI_CBS_EINH"]?.value.asString ?? ""
            var km: Int?, days: Int?, pct: Int?
            // the ECU file already returns a signed 16 bit value; -32768 (0x8000) means "no value"
            if let raw = int("RMMI_CBS_WERT"), raw != -32768, raw != 0x7FFF {
                switch unit {
                case "x 10 km": km = raw * 10
                case "Tage": days = raw
                case "%": pct = raw
                default: break
                }
            }
            var avail = int("AVAI_CBS_WERT"); if avail == 255 { avail = nil }
            var count = int("COU_RSTG_CBS_MESS_WERT"); if count == 255 || count == 31 { count = nil }
            var mm = int("ZIEL_MM_WERT"); if let m = mm, !(1...12).contains(m) { mm = nil }
            let yy = mm == nil ? nil : int("ZIEL_YY_WERT")
            var way = int("FRC_INTM_WAY_CBS_MESS"); if way == 0 || way == 255 { way = nil }
            var months = int("FRC_INTM_T_CBS_MESS"); if months == 0 || months == 255 { months = nil }
            items.append(ServiceItem(address: address, ecuName: ecuName, code: id, key: entry.key, title: entry.title,
                                     remainingKm: km, remainingDays: days, remainingPercent: pct, availability: avail,
                                     serviceCount: count, dueMonth: mm, dueYear: yy,
                                     intervalKm: way.map { $0 * 1000 }, intervalMonths: months))
        }
        return items.sorted { $0.code < $1.code }
    }

    /// Argument string for CBS_RESET: availability 100 %, one more service counted; everything else left as is.
    public static func resetArguments(key: String) -> String { [key, "100", "31"].joined(separator: ";") }

    public static func isOkay(_ sets: [ResultSet]) -> Bool {
        sets.dropFirst().contains { $0["JOB_STATUS"]?.value.asString?.uppercased() == "OKAY" }
    }

    /// ECUs that hold service data on the R56 and their job file (engine ECU: engine items; cluster: time based items).
    public static let sources: [(address: UInt8, name: String)] = [(0x12, "Engine"), (0x60, "Instrument cluster")]
}

/// Reads and resets service items.
public final class ServiceReader {
    private let runner: EcuJobRunner
    public init(engine: DiagEngine) { runner = EcuJobRunner(engine: engine) }

    public func read(address: UInt8, ecuName: String, variant: String?) throws -> [ServiceItem] {
        try runner.open(address: address, variant: variant)
        let sets = try runner.run("CBS_DATEN_LESEN")
        return ServiceData.parse(sets, address: address, ecuName: ecuName)
    }

    /// Resets one item: reads it first, refuses if the ECU does not report it, resets, then reads it back.
    /// Returns the item as read before and after.
    public func reset(_ item: ServiceItem, variant: String?) throws -> (before: ServiceItem, after: ServiceItem?) {
        guard let before = try read(address: item.address, ecuName: item.ecuName, variant: variant).first(where: { $0.code == item.code }) else {
            throw DiagFailure("\(item.title) is not reported by this ECU")
        }
        let sets = try runner.run("CBS_RESET", args: ServiceData.resetArguments(key: item.key))
        guard ServiceData.isOkay(sets) else { throw DiagFailure("The ECU did not accept the reset") }
        let after = try read(address: item.address, ecuName: item.ecuName, variant: variant).first { $0.code == item.code }
        return (before, after)
    }
}
