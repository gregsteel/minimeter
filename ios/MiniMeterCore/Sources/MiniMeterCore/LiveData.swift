import Foundation

/// One value shown on the dashboard. `id` is the signal key of the ECU file's measurement table (column ARG);
/// the ECU file supplies the scaling and unit, the fields here only say how to present it.
public struct LiveSignal: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let unit: String
    public let decimals: Int
    /// Scale of the gauge.
    public let range: ClosedRange<Double>
    /// Values above this are shown as a warning / alarm (nil = never).
    public let warnHigh: Double?
    public let alarmHigh: Double?
    public let warnLow: Double?
    public let alarmLow: Double?

    public init(_ id: String, _ title: String, unit: String, decimals: Int = 0, range: ClosedRange<Double>,
                warnHigh: Double? = nil, alarmHigh: Double? = nil, warnLow: Double? = nil, alarmLow: Double? = nil) {
        self.id = id; self.title = title; self.unit = unit; self.decimals = decimals; self.range = range
        self.warnHigh = warnHigh; self.alarmHigh = alarmHigh; self.warnLow = warnLow; self.alarmLow = alarmLow
    }

    public enum Level: Int, Sendable { case normal, warning, alarm }

    public func level(for v: Double) -> Level {
        if let a = alarmHigh, v >= a { return .alarm }
        if let a = alarmLow, v <= a { return .alarm }
        if let w = warnHigh, v >= w { return .warning }
        if let w = warnLow, v <= w { return .warning }
        return .normal
    }
}

/// Signals read through the dynamic measurement block. The R56's engine ECU refuses to define such a block
/// (negative reply 2C 31), so the app does not use these; kept for ECUs that accept it.
public enum ExtendedSignals {
    public static let rpm = LiveSignal("INMOT", "Engine speed", unit: "rpm", range: 0...7000, warnHigh: 6500, alarmHigh: 6900)
    public static let speed = LiveSignal("IVKM2", "Speed", unit: "km/h", range: 0...240)
    public static let coolant = LiveSignal("ITKUM", "Coolant", unit: "°C", range: 40...130, warnHigh: 105, alarmHigh: 112)
    public static let oil = LiveSignal("ITOEL", "Oil temperature", unit: "°C", range: 40...160, warnHigh: 130, alarmHigh: 145)
    public static let intakeAir = LiveSignal("ITANS", "Intake air", unit: "°C", range: -20...100, warnHigh: 60, alarmHigh: 75)
    public static let ambientTemp = LiveSignal("ITUMG", "Outside (ECU)", unit: "°C", range: -30...50)
    public static let manifold = LiveSignal("IPLAD", "Manifold pressure", unit: "hPa", range: 0...2600, warnHigh: 2300, alarmHigh: 2500)
    public static let ambientPressure = LiveSignal("IPUMG", "Ambient pressure", unit: "hPa", range: 700...1100)
    public static let battery = LiveSignal("IUBAT", "Battery", unit: "V", decimals: 1, range: 9...16, warnHigh: 15.2, alarmHigh: 15.8, warnLow: 11.8, alarmLow: 11.0)
    public static let pedal = LiveSignal("IFPWG", "Accelerator", unit: "%", range: 0...100)
    public static let throttle = LiveSignal("IWDKL", "Throttle", unit: "%", range: 0...100)
    public static let load = LiveSignal("ILREL", "Engine load", unit: "%", range: 0...200)
    public static let airFlow = LiveSignal("ILMMG", "Air mass flow", unit: "kg/h", range: 0...600)
    public static let fuel = LiveSignal("IKTFS", "Fuel level", unit: "L", range: 0...50, warnLow: 7, alarmLow: 4)

    /// Everything the dashboard can read, in display order.
    public static let all: [LiveSignal] = [rpm, speed, manifold, ambientPressure, coolant, oil, intakeAir, ambientTemp,
                                           battery, pedal, throttle, load, airFlow, fuel]

    /// Gauge pressure in bar from the absolute manifold and ambient pressures (hPa).
    public static func boostBar(manifoldHPa: Double, ambientHPa: Double) -> Double {
        (manifoldHPa - ambientHPa) / 1000
    }
}

/// Dynamic-block readings of the N18 (not used, see ExtendedSignals): how the engine is doing inside: valve timing, Valvetronic, fuel and boost control,
/// combustion quality and the four cylinders.
public enum ExtendedEngineSignals {
    // Valve timing (VANOS) and Valvetronic
    public static let intakeCam = LiveSignal("STAT_0x581A_WERT", "Intake cam", unit: "°KW", decimals: 1, range: -100...100)
    public static let intakeCamTarget = LiveSignal("STAT_0x581B_WERT", "Intake cam target", unit: "°KW", decimals: 1, range: -100...100)
    public static let exhaustCam = LiveSignal("STAT_0x581C_WERT", "Exhaust cam", unit: "°KW", decimals: 1, range: -100...100)
    public static let exhaustCamTarget = LiveSignal("STAT_0x581D_WERT", "Exhaust cam target", unit: "°KW", decimals: 1, range: -100...100)
    public static let eccentric = LiveSignal("STAT_0x58A2_WERT", "Valvetronic angle", unit: "°", decimals: 1, range: 0...200)
    public static let eccentricTarget = LiveSignal("STAT_0x589E_WERT", "Valvetronic target", unit: "°", decimals: 1, range: 0...200)
    public static let vvtCurrent = LiveSignal("STAT_0x58BB_WERT", "Valvetronic motor current", unit: "A", decimals: 2, range: -20...20)
    public static let vvtTemperature = LiveSignal("STAT_0x58C0_WERT", "Valvetronic driver temp", unit: "°C", range: 20...160, warnHigh: 120, alarmHigh: 140)

    // Fuel, oil and boost control
    public static let railPressure = LiveSignal("STAT_0x58F0_WERT", "Rail pressure", unit: "MPa", decimals: 1, range: 0...20)
    public static let railTarget = LiveSignal("STAT_0x5AC4_WERT", "Rail target", unit: "MPa", decimals: 1, range: 0...20)
    public static let oilPressure = LiveSignal("STAT_0x5A25_WERT", "Oil pressure", unit: "hPa", range: 0...6000)
    public static let wastegate = LiveSignal("STAT_0x5AAB_WERT", "Wastegate", unit: "%", decimals: 1, range: 0...100)
    public static let boostTarget = LiveSignal("STAT_0x5AB0_WERT", "Boost target", unit: "hPa", range: 0...2600)

    // Combustion
    public static let lambda = LiveSignal("ILAG1", "Lambda", unit: "", decimals: 3, range: 0.7...1.3)
    public static let lambdaTarget = LiveSignal("SINT1", "Lambda target", unit: "", decimals: 3, range: 0.7...1.3)
    public static let fuelTrim = LiveSignal("ILAM1", "Fuel trim (adaptation)", unit: "", decimals: 3, range: 0.75...1.25,
                                            warnHigh: 1.15, alarmHigh: 1.22, warnLow: 0.85, alarmLow: 0.78)
    public static let ignition = LiveSignal("IZZY1", "Ignition angle", unit: "°KW", decimals: 1, range: -10...50)

    // Cylinders 1-4
    public static let roughness: [LiveSignal] = (1...4).map {
        LiveSignal(["ILUZ1", "ILUZ2", "ILUZ3", "ILUZ4"][$0 - 1], "Rough running \($0)", unit: "", decimals: 2, range: -3...3, warnHigh: 1.5, alarmHigh: 2.5, warnLow: -1.5, alarmLow: -2.5)
    }
    public static let misfires: [LiveSignal] = (1...4).map {
        LiveSignal(["STAT_0x5B23_WERT", "STAT_0x5B32_WERT", "STAT_0x5B31_WERT", "STAT_0x5B25_WERT"][$0 - 1], "Misfires \($0)", unit: "", range: 0...100, warnHigh: 3, alarmHigh: 20)
    }
    public static let knock: [LiveSignal] = (1...4).map {
        LiveSignal(["STAT_0x5883_WERT", "STAT_0x5894_WERT", "STAT_0x5885_WERT", "STAT_0x5888_WERT"][$0 - 1], "Knock \($0)", unit: "V", decimals: 2, range: 0...5)
    }
    public static let sparkDuration: [LiveSignal] = (1...4).map {
        LiveSignal(["IZFZ1", "IZFZ2", "IZFZ3", "IZFZ4"][$0 - 1], "Spark duration \($0)", unit: "ms", decimals: 2, range: 0...3)
    }

    /// Screen sections in display order.
    public static let sections: [(title: String, signals: [LiveSignal])] = [
        ("Valve timing and Valvetronic", [intakeCam, intakeCamTarget, exhaustCam, exhaustCamTarget, eccentric, eccentricTarget, vvtCurrent, vvtTemperature]),
        ("Fuel, oil and boost", [railPressure, railTarget, oilPressure, wastegate, boostTarget]),
        ("Combustion", [lambda, lambdaTarget, fuelTrim, ignition]),
        ("Rough running", roughness),
        ("Misfire counters", misfires),
        ("Knock", knock),
        ("Spark duration", sparkDuration),
    ]

    /// Everything the engine screen reads, plus manifold and ambient pressure for the boost figure.
    public static let all: [LiveSignal] = sections.flatMap { $0.signals } + [ExtendedSignals.manifold, ExtendedSignals.ambientPressure]
}

public struct LiveSample: Sendable {
    public let time: Date
    /// signal id -> value in the unit given by the ECU file
    public let values: [String: Double]
}

public enum LiveError: Error, CustomStringConvertible {
    case unsupportedSignal(String)
    case noValues
    public var description: String {
        switch self {
        case .unsupportedSignal(let s): return "The ECU file has no signal \(s)"
        case .noValues: return "The ECU returned no values"
        }
    }
}

/// Reads a set of measurement-table signals from the engine ECU. The block is defined in the ECU once (job argument
/// MODE=JA) and then read repeatedly (MODE=NEIN), which is a single short request per sample.
public final class LiveReader {
    private let engine: DiagEngine
    public let signals: [LiveSignal]
    private var resultNames: [String: String] = [:]
    private var defined = false
    private let job = "STATUS_MESSWERTBLOCK_LESEN"

    /// The job accepts at most 42 signals per block.
    public static let maxSignals = 42

    public init(engine: DiagEngine, signals: [LiveSignal]) {
        self.engine = engine
        self.signals = Array(signals.prefix(Self.maxSignals))
    }

    /// Signal key -> result name, from the measurement table of the opened ECU file.
    private func loadResultNames() throws {
        try engine.openCurrentFile()
        guard let lines = try engine.tableLines("MESSWERTETAB"), let header = lines.first else {
            throw LiveError.noValues
        }
        let arg = header.firstIndex { $0.uppercased() == "ARG" } ?? 0
        let res = header.firstIndex { $0.uppercased() == "RESULTNAME" } ?? 2
        for row in lines.dropFirst() where row.count > max(arg, res) { resultNames[row[arg].uppercased()] = row[res] }
        for s in signals where resultNames[s.id.uppercased()] == nil { throw LiveError.unsupportedSignal(s.id) }
    }

    private func argument(mode: String) -> String { ([mode] + signals.map { $0.id }).joined(separator: ";") }

    /// Defines the block (call again after the adapter reconnected or the ECU was reset).
    public func define() throws {
        if resultNames.isEmpty { try loadResultNames() }
        engine.argString = argument(mode: "JA")
        engine.resultsRequests = ""
        try engine.executeJob(job)
        defined = true
    }

    /// One reading of all signals.
    public func read() throws -> LiveSample {
        if !defined { try define() }
        engine.argString = argument(mode: "NEIN")
        engine.resultsRequests = ""
        try engine.executeJob(job)
        guard let set = engine.resultSets?.dropFirst().first else { throw LiveError.noValues }
        var values: [String: Double] = [:]
        for s in signals {
            guard let name = resultNames[s.id.uppercased()], let r = set[name] else { continue }
            switch r.value {
            case .double(let d): values[s.id] = d
            case .int(let i): values[s.id] = Double(i)
            default: break
            }
        }
        if values.isEmpty { throw LiveError.noValues }
        return LiveSample(time: Date(), values: values)
    }

    /// Forget the definition so the next read defines the block again.
    public func reset() { defined = false }
}
