import Foundation

/// Signals of the MINI R56 (N18) engine ECU that it hands out in its two fixed status blocks. Each id is the
/// result name of the ECU file job that returns it (STATUS_MESSWERTE: `22 40 00`, STATUS_MESSWERTE_VVT: `22 40 0B`).
public enum MiniSignals {
    public static let rpm = LiveSignal("STAT_NMOT_W_MW", "Engine speed", unit: "rpm", range: 0...7000, warnHigh: 6500, alarmHigh: 6900)
    public static let idleTarget = LiveSignal("STAT_NSOL_MW", "Idle target", unit: "rpm", range: 0...2000)
    public static let speed = LiveSignal("STAT_VFZG_MW", "Speed", unit: "km/h", range: 0...240)
    public static let coolant = LiveSignal("STAT_TCO_MES", "Coolant", unit: "°C", decimals: 1, range: 40...130, warnHigh: 105, alarmHigh: 112)
    public static let coolantOut = LiveSignal("STAT_TCO_2_MES", "Coolant outlet", unit: "°C", decimals: 1, range: 40...130, warnHigh: 105, alarmHigh: 112)
    public static let intakeAir = LiveSignal("STAT_TIA", "Intake air", unit: "°C", decimals: 1, range: -20...100, warnHigh: 60, alarmHigh: 75)
    public static let battery = LiveSignal("STAT_VB", "Battery", unit: "V", decimals: 1, range: 9...16, warnHigh: 15.2, alarmHigh: 15.8, warnLow: 11.8, alarmLow: 11.0)
    public static let throttle = LiveSignal("STAT_TPS_AV_1", "Throttle", unit: "%", decimals: 1, range: 0...100)
    public static let torque = LiveSignal("STAT_TQI_AV", "Torque request", unit: "Nm", range: -50...250)
    public static let airFlow = LiveSignal("STAT_MAF_KGH_MES_BAS", "Air mass flow", unit: "kg/h", decimals: 1, range: 0...600)
    public static let ignition = LiveSignal("STAT_IGA_IGC", "Ignition angle", unit: "°KW", decimals: 1, range: -10...50)
    public static let lambdaControl = LiveSignal("STAT_LR1_MW", "Lambda control", unit: "", decimals: 3, range: 0.75...1.25,
                                                 warnHigh: 1.15, alarmHigh: 1.22, warnLow: 0.85, alarmLow: 0.78)
    public static let intakeCam = LiveSignal("STAT_CAM_IN", "Intake cam", unit: "°KW", decimals: 1, range: -60...20)
    public static let exhaustCam = LiveSignal("STAT_CAM_EX", "Exhaust cam", unit: "°KW", decimals: 1, range: -20...40)

    /// Everything the driving dashboard reads, in display order.
    public static let all: [LiveSignal] = [rpm, speed, coolant, coolantOut, intakeAir, battery, throttle, torque, airFlow,
                                           ignition, lambdaControl, intakeCam, exhaustCam]
}

/// The inside view of the engine: valve timing, Valvetronic, cylinders.
public enum EngineSignals {
    public static let valvetronicTarget = LiveSignal("STAT_SOLLW_VVT", "Valvetronic target", unit: "°", decimals: 1, range: 0...180)
    public static let valvetronic = LiveSignal("STAT_ISTW_VVT", "Valvetronic angle", unit: "°", decimals: 1, range: 0...180)
    public static let valvetronicCurrent = LiveSignal("STAT_I_VVT", "Valvetronic motor current", unit: "A", decimals: 2, range: -10...10)
    public static let valvetronicSupply = LiveSignal("STAT_U_LOW_BYTE", "Valvetronic supply", unit: "V", decimals: 1, range: 9...16, warnLow: 11, alarmLow: 9.5)
    /// Non-zero = the ECU reports Valvetronic limp-home / overload.
    public static let valvetronicLimp = LiveSignal("STAT_NOTL_VVT", "Valvetronic limp-home", unit: "", range: 0...1, warnHigh: 1)
    public static let valvetronicOverload = LiveSignal("STAT_SUEL_VVT", "Valvetronic overload", unit: "", range: 0...255, warnHigh: 1)

    public static let knock: [LiveSignal] = (0...3).map {
        LiveSignal("STAT_NL_\($0)", "Knock sensor \($0 + 1)", unit: "V", decimals: 2, range: 0...5)
    }

    public static let sections: [(title: String, signals: [LiveSignal])] = [
        ("Valve timing", [MiniSignals.intakeCam, MiniSignals.exhaustCam]),
        ("Valvetronic", [valvetronic, valvetronicTarget, valvetronicCurrent, valvetronicSupply]),
        ("Combustion", [MiniSignals.lambdaControl, MiniSignals.ignition, MiniSignals.airFlow, MiniSignals.throttle]),
        ("Knock", knock),
    ]

    public static let all: [LiveSignal] = [MiniSignals.rpm, MiniSignals.coolant] + sections.flatMap { $0.signals }
        + [valvetronicLimp, valvetronicOverload]
}

/// Reads signals from the ECU's fixed status jobs: one short request per job and sample, no set-up needed.
public final class FixedLiveReader {
    private let engine: DiagEngine
    public let signals: [LiveSignal]
    /// Result name -> job that returns it.
    static let jobOf: [String: String] = {
        var m: [String: String] = [:]
        for s in MiniSignals.all + [MiniSignals.idleTarget] { m[s.id] = "STATUS_MESSWERTE" }
        for s in EngineSignals.knock { m[s.id] = "STATUS_MESSWERTE" }
        for s in [EngineSignals.valvetronic, EngineSignals.valvetronicTarget, EngineSignals.valvetronicCurrent,
                  EngineSignals.valvetronicSupply, EngineSignals.valvetronicLimp, EngineSignals.valvetronicOverload] {
            m[s.id] = "STATUS_MESSWERTE_VVT"
        }
        return m
    }()

    public init(engine: DiagEngine, signals: [LiveSignal]) {
        self.engine = engine
        self.signals = signals
    }

    /// Jobs needed for the signals, in a fixed order.
    var jobs: [String] {
        let wanted = Set(signals.compactMap { Self.jobOf[$0.id] })
        return ["STATUS_MESSWERTE", "STATUS_MESSWERTE_VVT"].filter { wanted.contains($0) }
    }

    public func define() throws {
        for s in signals where Self.jobOf[s.id] == nil { throw LiveError.unsupportedSignal(s.id) }
        try engine.openCurrentFile()
        for j in jobs where !engine.isJobExisting(j) { throw LiveError.unsupportedSignal(j) }
    }

    public func reset() {}

    public func read() throws -> LiveSample {
        var values: [String: Double] = [:]
        for job in jobs {
            engine.argString = ""
            engine.resultsRequests = ""
            try engine.executeJob(job)
            guard let set = engine.resultSets?.dropFirst().first else { throw LiveError.noValues }
            for s in signals where Self.jobOf[s.id] == job {
                guard let r = set[s.id] else { continue }
                switch r.value {
                case .double(let d): values[s.id] = d
                case .int(let i): values[s.id] = Double(i)
                default: break
                }
            }
        }
        if values.isEmpty { throw LiveError.noValues }
        return LiveSample(time: Date(), values: values)
    }
}
