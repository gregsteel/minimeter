import Foundation
@preconcurrency import CoreBluetooth
import MiniMeterCore

// Usage: ElmBleSim [recording.sim] [--name OBDII]
//        ElmBleSim --car <recording.sim> [--scenario drive|idle|cold|ignition|vvt-fault] [--speed 5]
// With --car the simulator is a whole MINI R56: identification from the recording, live data that follows the
// scenario, fault memories that can be cleared, service data that can be reset. Type "help" for live commands.
// Advertises a "serial" GATT service (FFE0 / FFE1, the layout of most cheap BLE ELM327 adapters).

setvbuf(stdout, nil, _IONBF, 0)
let stampFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
func print(_ s: String) { Swift.print("[\(stampFormatter.string(from: Date()))] \(s)") }
var simPath: String?
var adapterName = "OBDII"
var rawLog = false
var codingDir: String?
var carPath: String?
var scenarioName = "drive"
var timeScale = 1.0
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    if a == "--name", !args.isEmpty { adapterName = args.removeFirst() }
    else if a == "--car", !args.isEmpty { carPath = args.removeFirst() }
    else if a == "--scenario", !args.isEmpty { scenarioName = args.removeFirst() }
    else if a == "--speed", !args.isEmpty { timeScale = Double(args.removeFirst()) ?? 1 }
    else if a == "--raw" { rawLog = true }
    else if a == "--coding", !args.isEmpty { codingDir = args.removeFirst() }
    else { simPath = a }
}

var simFile: SimFileResponder?
let elm = ElmSimulator()
elm.log = { print($0) }
var car: R56Car?
if let carPath {
    do {
        let file = try SimFileResponder(contentsOf: URL(fileURLWithPath: carPath))
        simFile = file
        guard let scenario = R56Car.Scenario(rawValue: scenarioName) else {
            print("Unknown scenario \(scenarioName). Choose from: " + R56Car.Scenario.allCases.map { $0.rawValue }.joined(separator: ", "))
            exit(1)
        }
        let c = R56Car(recording: file, scenario: scenario)
        c.timeScale = timeScale
        if let codingDir {
            c.useCodingFiles(CodingLibrary(directory: URL(fileURLWithPath: codingDir)))
            print("Coding data from \(codingDir) (made-up values: every setting at its first listed choice)")
        }
        car = c
        elm.responder = { target, payload in
            let r = c.respond(target, payload)
            if r == nil { print(String(format: "  (no answer for %02X ", target) + payload.map { String(format: "%02X", $0) }.joined(separator: " ") + ")") }
            return r
        }
        elm.log = nil   // the telegram log is too chatty for a car; type "log on" to see it
        print("Simulated MINI R56, scenario \(scenario.rawValue), time x\(timeScale). Type help for commands.")
    } catch {
        print("Cannot read \(carPath): \(error)")
        exit(1)
    }
} else if let simPath {
    do {
        let file = try SimFileResponder(contentsOf: URL(fileURLWithPath: simPath))
        simFile = file
        elm.responder = { target, payload in
            let r = file.answer(target: target, payload: payload)
            if r == nil { print(String(format: "  (no recorded answer for %02X ", target) + payload.map { String(format: "%02X", $0) }.joined(separator: " ") + ")") }
            return r
        }
        print("Loaded \(file.entryCount) recorded requests from \(simPath)")
        print("This replays the recording only (fixed answers, no live data changes, no fault commands). For the full simulated car use: --car <recording.sim>")
    } catch {
        print("Cannot read \(simPath): \(error)")
        exit(1)
    }
} else {
    print("No .sim file given: using the built-in test ECU 0x12 (VIN F190, DID reads, 0x31 routine)")
}

final class Peripheral: NSObject, CBPeripheralManagerDelegate {
    let queue = DispatchQueue(label: "ble.sim")
    var manager: CBPeripheralManager!
    let serviceUUID = CBUUID(string: "FFE0")
    let charUUID = CBUUID(string: "FFE1")
    var characteristic: CBMutableCharacteristic!
    var subscriber: CBCentral?
    var pending: [Data] = []

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: queue)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        print("Bluetooth state: \(peripheral.state.rawValue)")
        guard peripheral.state == .poweredOn else { return }
        characteristic = CBMutableCharacteristic(
            type: charUUID,
            properties: [.notify, .write, .writeWithoutResponse, .read],
            value: nil,
            permissions: [.readable, .writeable])
        let service = CBMutableService(type: serviceUUID, primary: true)
        service.characteristics = [characteristic]
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { print("Add service failed: \(error)"); return }
        startAdvertising()
        print("Advertising as \"\(adapterName)\" - connect from the app. Ctrl-C to stop.")
        // macOS does not always resume advertising after a client disconnects: check regularly
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, self.manager.state == .poweredOn, !self.manager.isAdvertising else { return }
            print("Not advertising any more - restarting")
            self.startAdvertising()
        }
        timer.resume()
        watchdog = timer
    }

    var watchdog: DispatchSourceTimer?

    func startAdvertising() {
        manager.startAdvertising([CBAdvertisementDataLocalNameKey: adapterName, CBAdvertisementDataServiceUUIDsKey: [serviceUUID]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error { print("Advertising error: \(error)") }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        subscriber = central
        pending.removeAll()
        elm.reset()
        simFile?.reset()
        print("Client subscribed (max notification size \(central.maximumUpdateValueLength))")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        subscriber = nil
        pending.removeAll()
        print("Client unsubscribed")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for r in requests {
            if let v = r.value {
                if rawLog { print("app -> " + String(decoding: v, as: UTF8.self).replacingOccurrences(of: "\r", with: "<CR>")) }
                try? elm.write([UInt8](v))
            }
            peripheral.respond(to: r, withResult: .success)
        }
        flush()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        request.value = Data()
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) { send() }

    /// Moves everything the ELM simulator produced into the notification queue.
    func flush() {
        var bytes: [UInt8] = []
        while elm.hasData { bytes.append(UInt8(elm.readByte())) }
        if rawLog, !bytes.isEmpty { print("sim -> " + String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\r", with: "<CR>")) }
        guard !bytes.isEmpty, let central = subscriber else { return }
        let mtu = max(20, central.maximumUpdateValueLength)
        var i = 0
        while i < bytes.count {
            pending.append(Data(bytes[i..<min(i + mtu, bytes.count)]))
            i += mtu
        }
        send()
    }

    func send() {
        while let first = pending.first {
            if manager.updateValue(first, for: characteristic, onSubscribedCentrals: nil) {
                pending.removeFirst()
            } else {
                return   // wait for peripheralManagerIsReady
            }
        }
    }
}

let peripheral = Peripheral()
_ = peripheral

/// Live commands for the simulated car, read from the terminal.
func runCommand(_ line: String) {
    guard let car else { print("Commands only work with --car"); return }
    let w = line.split(separator: " ").map(String.init)
    guard let cmd = w.first?.lowercased() else { return }
    switch cmd {
    case "help":
        print("""
        scenario <\(R56Car.Scenario.allCases.map { $0.rawValue }.joined(separator: "|"))>   change what the car is doing
        speed <x>                      run the clock x times faster (warm-up, driving cycle)
        fault <addr> <code> [present|stored|lamp|remove]   hex, e.g. fault 12 205A  /  fault 72 A8C0 remove  (default: present)
        faults                         list the fault memories
        log on|off                     telegram log
        """)
    case "scenario":
        if w.count > 1, let s = R56Car.Scenario(rawValue: w[1]) { car.scenario = s; print("Scenario \(s.rawValue)") } else { print("Unknown scenario") }
    case "speed":
        if w.count > 1, let x = Double(w[1]), x > 0 { car.timeScale = x; print("Time x\(x)") }
    case "fault":
        guard w.count >= 3, let a = UInt8(w[1], radix: 16), let c = UInt16(w[2], radix: 16) else { print("fault <addr> <code> [present|stored|lamp|remove]"); return }
        let kind = w.count > 3 ? w[3] : "present"
        switch kind {
        case "remove": car.removeFault(address: a, code: c)
        case "stored": car.addFault(address: a, code: c, status: 0x24)      // not there now, but remembered
        case "lamp": car.addFault(address: a, code: c, status: 0xE0)        // present, stored and lights the warning lamp
        default: car.addFault(address: a, code: c, status: 0x4C)            // present now
        }
        print("Faults of \(w[1]): " + car.faults(address: a).map { String(format: "%04X", $0.code) }.joined(separator: " "))
    case "faults":
        for a in [0x00, 0x01, 0x02, 0x12, 0x29, 0x30, 0x37, 0x40, 0x60, 0x62, 0x63, 0x67, 0x72, 0x73, 0x78, 0xA0] as [UInt8] {
            let f = car.faults(address: a)
            if !f.isEmpty { print(String(format: "%02X: ", a) + f.map { String(format: "%04X", $0.code) }.joined(separator: " ")) }
        }
    case "log":
        elm.log = (w.count > 1 && w[1] == "on") ? { print($0) } : nil
    case "raw":
        rawLog = w.count > 1 && w[1] == "on"
    default: print("Unknown command, type help")
    }
}
DispatchQueue.global().async {
    while let line = readLine() { runCommand(line) }
}
dispatchMain()
