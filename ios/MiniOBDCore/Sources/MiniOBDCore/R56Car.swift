import Foundation

/// A simulated 2011 MINI Cooper S (R56): the control units that answered on a real car, with live engine data that
/// follows a driving scenario, fault memories that can be cleared, and service data that can be reset.
/// Identification answers come from a recording of the real car; everything else is modelled.
public final class R56Car {
    public enum Scenario: String, CaseIterable {
        /// Ignition on, engine stopped (the state of the first real captures).
        case ignitionOn = "ignition"
        /// Engine at warm idle.
        case idle
        /// Cold start: idles while the engine warms up.
        case coldStart = "cold"
        /// Warm engine, repeating town driving cycle.
        case drive
        /// Like `drive`, but the Valvetronic lags its target and reports limp-home.
        case valvetronicFault = "vvt-fault"
    }

    public struct Dtc: Equatable {
        public var code: UInt16
        public var status: UInt8
        public init(code: UInt16, status: UInt8) { self.code = code; self.status = status }
    }

    final class Ecu {
        var faults: [Dtc] = []
        var info: [Dtc] = []
        /// Bytes after the fault list in the real answer (some units append a filler byte).
        var faultTail: [UInt8] = []
        init() {}
    }

    private let recording: SimFileResponder
    private var ecus: [UInt8: Ecu] = [:]
    private let lock = NSLock()

    public var scenario: Scenario { didSet { lock.lock(); startTime = nil; vvtActual = nil; lock.unlock() } }
    /// Simulated seconds per real second (speeds up warm-up and the driving cycle).
    public var timeScale: Double = 1
    /// Fixes the scenario clock (seconds since start); for tests.
    public var elapsedOverride: Double?

    private var startTime: Date?
    private var vvtActual: Double?
    private var vvtTime: Double = 0

    // coding: module variant and coding index per address (as read from the real car), data built from the coding files
    private var coding: CodingLibrary?
    private static let codingModules: [UInt8: (variant: String, index: Int)] = [
        0x60: ("komb56", 5), 0x12: ("mvd1722", 21), 0x72: ("frm_70", 53), 0x40: ("cas", 9), 0x29: ("dsc_56", 12),
        0x30: ("eps_56", 1), 0x01: ("acsm60", 69), 0x63: ("champ2r", 22),
    ]
    private var codingBlocks: [UInt8: [Int: [UInt8]]] = [:]
    /// Makes the car refuse coding writes (negative answer).
    public var rejectCodingWrites = false

    /// Current coding block of a module (for tests).
    public func codingBlock(address: UInt8, number: Int) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        return blocks(for: address)?[number]
    }

    /// Changes a coding block behind the app's back (for tests).
    public func setCodingBlock(address: UInt8, number: Int, data: [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        guard var all = blocks(for: address) else { return }
        all[number] = data
        codingBlocks[address] = all
    }

    /// Gives the car coding data (made up: every option at its first listed value).
    public func useCodingFiles(_ library: CodingLibrary) {
        lock.lock(); defer { lock.unlock() }
        coding = library
        codingBlocks = [:]
    }

    private func blocks(for address: UInt8) -> [Int: [UInt8]]? {
        if let b = codingBlocks[address] { return b }
        guard let lib = coding, let m = Self.codingModules[address], let file = lib.file(variant: m.variant, index: m.index) else { return nil }
        var blocks: [Int: [UInt8]] = [:]
        for b in file.blocks where b.size > 0 { blocks[b.number] = [UInt8](repeating: 0, count: b.size) }
        for o in file.options {
            guard var data = blocks[o.block], let choice = o.choices.first, o.offset + max(o.size, 1) <= data.count else { continue }
            if o.size <= 1, let v = choice.value.first {
                let sh = UInt8(o.mask == 0 ? 0 : o.mask.trailingZeroBitCount)
                data[o.offset] = (data[o.offset] & ~o.mask) | ((v << sh) & o.mask)
            } else {
                for (i, v) in choice.value.prefix(o.size).enumerated() { data[o.offset + i] = v }
            }
            blocks[o.block] = data
        }
        codingBlocks[address] = blocks
        return blocks
    }

    // service records (12 bytes each) per address
    private var service: [UInt8: [[UInt8]]] = [:]

    public init(recording: SimFileResponder, scenario: Scenario = .drive) {
        self.recording = recording
        self.scenario = scenario
        for address: UInt8 in [0x00, 0x01, 0x02, 0x12, 0x29, 0x30, 0x37, 0x40, 0x60, 0x62, 0x63, 0x67, 0x72, 0x73, 0x78, 0xA0] {
            let ecu = Ecu()
            if let f = recording.answer(target: address, payload: [0x18, 0x02, 0xFF, 0xFF])?.first?.payload,
               f.count >= 2, f[0] == 0x58 {
                let n = Int(f[1])
                if f.count >= 2 + 3 * n {
                    for i in 0..<n {
                        let b = 2 + 3 * i
                        ecu.faults.append(Dtc(code: UInt16(f[b]) << 8 | UInt16(f[b + 1]), status: f[b + 2]))
                    }
                    ecu.faultTail = Array(f[(2 + 3 * n)...])
                }
            }
            if let f = recording.answer(target: address, payload: [0x22, 0x20, 0x00])?.first?.payload,
               f.count >= 4, f[0] == 0x62 {
                let n = Int(f[3])
                if f.count >= 4 + 3 * n {
                    for i in 0..<n {
                        let b = 4 + 3 * i
                        ecu.info.append(Dtc(code: UInt16(f[b]) << 8 | UInt16(f[b + 1]), status: f[b + 2]))
                    }
                }
            }
            ecus[address] = ecu
        }
        // service memory as read from the real car: oil in the engine ECU, brake fluid and vehicle check in the cluster
        service[0x12] = [[0x01, 0x0D, 0xF9, 0x01, 0x09, 0x62, 0x25, 0x0A, 0x1C, 0x18, 0x00, 0x00]]
        service[0x60] = [[0x03, 0x80, 0x00, 0xF1, 0xE7, 0x62, 0x00, 0xFA, 0xDC, 0x18, 0x00, 0xFF],
                         [0x11, 0x05, 0x82, 0xF1, 0xED, 0x5E, 0x0F, 0xFA, 0xDB, 0x0C, 0x00, 0xFF]]
    }

    // MARK: editing the car from outside

    public func addFault(address: UInt8, code: UInt16, status: UInt8 = 0x24) {
        lock.lock(); defer { lock.unlock() }
        guard let e = ecus[address], !e.faults.contains(where: { $0.code == code }) else { return }
        e.faults.append(Dtc(code: code, status: status))
        if !e.info.contains(where: { $0.code == code }) { e.info.append(Dtc(code: code, status: status)) }
    }

    public func removeFault(address: UInt8, code: UInt16) {
        lock.lock(); defer { lock.unlock() }
        ecus[address]?.faults.removeAll { $0.code == code }
    }

    public func faults(address: UInt8) -> [Dtc] {
        lock.lock(); defer { lock.unlock() }
        return ecus[address]?.faults ?? []
    }

    // MARK: telegrams

    public func respond(_ target: UInt8, _ p: [UInt8]) -> [SimEcuAnswer]? {
        lock.lock(); defer { lock.unlock() }
        guard let first = p.first else { return nil }
        func ans(_ b: [UInt8]) -> [SimEcuAnswer] { [SimEcuAnswer(source: target, payload: b)] }
        if let ecu = ecus[target] {
            switch first {
            case 0x18 where p.count >= 4:
                var out: [UInt8] = [0x58, UInt8(ecu.faults.count)]
                for f in ecu.faults { out += [UInt8(f.code >> 8), UInt8(f.code & 0xFF), f.status] }
                return ans(out + ecu.faultTail)
            case 0x22 where p == [0x22, 0x20, 0x00]:
                var out: [UInt8] = [0x62, 0x20, 0x00, UInt8(ecu.info.count)]
                for f in ecu.info { out += [UInt8(f.code >> 8), UInt8(f.code & 0xFF), f.status] }
                return ans(out)
            case 0x14 where p.count >= 3:
                ecu.faults.removeAll()
                return ans([0x54, p[1], p[2]])
            case 0x17 where p.count >= 3:
                return ans([0x57, 0x00])
            default: break
            }
        }
        if p.count == 3, p[0] == 0x22, (0x30...0x3E).contains(p[1]), let all = blocks(for: target) {
            let number = Int(p[1]) << 8 | Int(p[2])
            if let data = all[number] { return ans([0x62, p[1], p[2]] + data) }
            return ans([0x7F, 0x22, 0x31])
        }
        if p.count > 3, p[0] == 0x2E, (0x30...0x3E).contains(p[1]), var all = blocks(for: target) {
            let number = Int(p[1]) << 8 | Int(p[2])
            if rejectCodingWrites { return ans([0x7F, 0x2E, 0x22]) }
            guard let old = all[number], old.count == p.count - 3 else { return ans([0x7F, 0x2E, 0x31]) }
            all[number] = Array(p[3...])
            codingBlocks[target] = all
            return ans([0x6E, p[1], p[2]])
        }
        if p == [0x1A, 0x9B], let m = Self.codingModules[target] { return ans([0x5A, 0x9B, UInt8(m.index)]) }
        if target == 0x12 {
            if p == [0x22, 0x40, 0x00] { return ans([0x62, 0x40, 0x00] + liveBlock()) }
            if p == [0x22, 0x40, 0x0B] { return ans([0x62, 0x40, 0x0B] + valvetronicBlock()) }
        }
        if p.count >= 3, p[1] == 0x10, p[2] == 0x01, var records = service[target] {
            if first == 0x22 {
                let data: [UInt8] = [0x62, 0x10, 0x01] + records.flatMap { $0 }
                // the engine ECU first says "response pending"
                return target == 0x12 ? [SimEcuAnswer(source: target, payload: [0x7F, 0x22, 0x78]), SimEcuAnswer(source: target, payload: data)]
                                      : ans(data)
            }
            if first == 0x2E, p.count >= 7, let i = records.firstIndex(where: { $0[0] == p[4] }) {
                var r = records[i]
                if p[5] <= 100 { r[5] = p[5] }
                if p[6] == 31 { r[4] = (r[4] & 0xE0) | UInt8(min(30, Int(r[4] & 0x1F) + 1)) }
                // the interval starts again (distance based items only)
                if r[3] & 0x0F == 0x01, r[6] != 0, r[6] != 0xFF {
                    let raw = Int(r[6]) * 100
                    r[1] = UInt8(raw >> 8); r[2] = UInt8(raw & 0xFF)
                }
                records[i] = r
                service[target] = records
                return ans([0x6E, 0x10, 0x01])
            }
        }
        return recording.answer(target: target, payload: p)
    }

    /// Current service records (for tests).
    public func serviceRecord(address: UInt8, id: UInt8) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        return service[address]?.first { $0[0] == id }
    }

    // MARK: driving model

    struct Live {
        var rpm = 0.0, idleTarget = 0.0, speed = 0.0
        var camIn = 0.0, camEx = 0.0
        var intakeAir = 0.0, coolant = 0.0, coolantOut = 0.0
        var ignition = 0.0, throttle = 0.0, airFlow = 0.0, torque = 0.0
        var battery = 0.0, lambda = 1.0, pedalVolts = 0.0
        var knock = [0.0, 0.0, 0.0, 0.0]
        var running = false
    }

    private var elapsed: Double {
        if let e = elapsedOverride { return e }
        if startTime == nil { startTime = Date() }
        return Date().timeIntervalSince(startTime!) * timeScale
    }

    /// Town driving cycle: (second, km/h) key points, repeating.
    private static let cycle: [(Double, Double)] = [(0, 0), (10, 0), (30, 58), (50, 62), (65, 0), (75, 0), (88, 34), (98, 34), (110, 0)]

    private func speed(at t: Double) -> Double {
        let period = Self.cycle.last!.0
        let x = t.truncatingRemainder(dividingBy: period)
        for i in 1..<Self.cycle.count where x <= Self.cycle[i].0 {
            let a = Self.cycle[i - 1], b = Self.cycle[i]
            return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0)
        }
        return 0
    }

    func live() -> Live {
        let t = elapsed
        var s = Live()
        func wobble(_ period: Double, _ amp: Double) -> Double { sin(t * 2 * .pi / period) * amp }
        if scenario == .ignitionOn {
            s.coolant = 78; s.coolantOut = 78; s.intakeAir = 54; s.battery = 12.62; s.pedalVolts = 0.72
            s.camIn = 14.30; s.camEx = 2.0
            return s
        }
        s.running = true
        // warm-up: cold start from 18 degrees, otherwise a warm engine
        let startTemp = scenario == .coldStart ? 18.0 : 94.0
        let target = 96.0
        s.coolant = target - (target - startTemp) * exp(-t / 420)
        s.coolantOut = s.coolant - (s.coolant > 85 ? 11 : 3)
        s.intakeAir = 28 + (s.coolant - 18) * 0.12 + wobble(40, 0.5)

        let moving = scenario == .drive || scenario == .valvetronicFault
        let v = moving ? speed(at: t) : 0
        let vPrev = moving ? speed(at: max(0, t - 1)) : 0
        let accel = v - vPrev                            // km/h per second
        s.speed = v
        // gear by speed, engine speed from the gear
        let ratios: [(Double, Double)] = [(18, 125), (32, 72), (48, 50), (65, 38), (999, 30)]
        let ratio = ratios.first { v < $0.0 }?.1 ?? 30
        let idle = 700.0 + (s.coolant < 60 ? (60 - s.coolant) * 6 : 0)
        s.idleTarget = idle
        s.rpm = max(idle, v * ratio) + (accel > 0 ? accel * 40 : 0) + wobble(3, 8)
        s.throttle = v < 1 && accel == 0 ? 6.9 : (accel > 0.5 ? 14 + accel * 7 : (accel < -0.5 ? 6.5 : 12 + v * 0.05))
        s.torque = v < 1 && accel == 0 ? -6 : (accel > 0.5 ? 60 + accel * 22 : (accel < -0.5 ? -25 : 35))
        s.pedalVolts = 0.72 + (s.throttle - 6.9) * 0.04
        s.airFlow = 6 + (s.rpm / 1000) * (8 + max(0, s.torque) * 0.17)
        s.ignition = max(-5, min(40, 20.1 + (s.rpm - 700) / 220 - max(0, s.torque) * 0.12))
        s.lambda = 1.0 + wobble(2.5, 0.012)
        s.battery = 14.13 + wobble(11, 0.08)
        let coldFactor = max(0, min(1, (88 - s.coolant) / 70))
        s.camIn = -25.6 * (1 - coldFactor) - 2 * coldFactor - max(0, s.torque) * 0.06 + wobble(5, 0.25)
        s.camEx = 5.2 + max(0, s.torque) * 0.05 + wobble(17, 2.5)
        let base = [0.79, 2.65, 1.56, 2.98]
        for i in 0..<4 { s.knock[i] = base[i] * (1 + 0.05 * sin(t * 1.7 + Double(i))) * (0.8 + s.rpm / 3500) }
        return s
    }

    // MARK: encoding (inverse of the ECU file's scaling)

    private func u16(_ v: Double, _ scale: Double) -> [UInt8] {
        let r = UInt16(max(0, min(65535, (v / scale).rounded())))
        return [UInt8(r >> 8), UInt8(r & 0xFF)]
    }
    private func s16(_ v: Double, _ scale: Double) -> [UInt8] {
        let r = Int16(max(-32768, min(32767, (v / scale).rounded())))
        let u = UInt16(bitPattern: r)
        return [UInt8(u >> 8), UInt8(u & 0xFF)]
    }
    private func u8(_ v: Double, _ scale: Double, add: Double = 0) -> UInt8 {
        UInt8(max(0, min(255, ((v - add) / scale).rounded())))
    }

    /// The 40 data bytes of `22 40 00`.
    func liveBlock() -> [UInt8] {
        let s = live()
        var b = [UInt8](repeating: 0xFF, count: 40)
        func put(_ at: Int, _ bytes: [UInt8]) { for (i, x) in bytes.enumerated() { b[at + i] = x } }
        put(4, u16(s.lambda, 1.0 / 4096))
        put(8, u16(s.speed, 1.0 / 128))
        put(10, u16(s.running ? s.rpm : 0, 0.25))
        put(12, u16(s.running ? s.idleTarget : 0, 0.25))
        put(14, s16(s.camIn, 1.0 / 128))
        put(16, s16(s.camEx, 1.0 / 128))
        b[18] = u8(s.intakeAir, 0.75, add: -48)
        b[19] = u8(s.coolant, 0.75, add: -48)
        put(20, s16(s.running ? s.ignition : 0, 0.1))
        put(22, s16(s.running ? s.throttle : 0, 100.0 / 4096))
        put(24, s16(s.running ? s.airFlow : 0, 0.1))
        put(26, s16(s.running ? s.torque : 0, 0.5))
        b[28] = u8(s.battery, 0.0942)
        put(29, u16(s.pedalVolts, 5.0 / 1024))
        b[31] = u8(s.coolantOut, 0.75, add: -48)
        for i in 0..<4 { put(32 + 2 * i, u16(s.running ? s.knock[i] : 0, 5.0 / 1024)) }
        return b
    }

    /// The 14 data bytes of `22 40 0B` (Valvetronic).
    func valvetronicBlock() -> [UInt8] {
        let s = live()
        var target = 173.4, actual = 174.0, current = 0.0, limp: UInt8 = 0
        if s.running {
            target = min(150, 22.5 + max(0, s.airFlow - 6) * 0.9)
            let now = elapsed
            let dt = max(0, now - vvtTime)
            vvtTime = now
            let lag = scenario == .valvetronicFault ? 12.0 : 0.0
            let goal = target - (target > 30 ? lag : 0)
            let previous = vvtActual ?? goal
            actual = previous + (goal - previous) * min(1, dt / 0.25)
            vvtActual = actual
            current = (goal - previous) * 0.12
            if scenario == .valvetronicFault { limp = 1 }
        } else {
            vvtActual = nil
        }
        var b = [UInt8](repeating: 0xFF, count: 14)
        func put(_ at: Int, _ bytes: [UInt8]) { for (i, x) in bytes.enumerated() { b[at + i] = x } }
        put(0, u16(target, 0.1))
        put(2, u16(actual, 0.1))
        put(4, s16(current, 0.006103515625))
        b[6] = 0
        b[7] = u8(s.running ? 14.2 : 12.7, 0.1)
        put(8, u16(0, 0.02197265625))
        b[10] = limp
        b[11] = 8
        return b
    }
}
