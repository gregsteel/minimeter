import Foundation
@testable import MiniMeterCore

/// Puts a delay between a request and its answer, like a Bluetooth link: bytes the simulator produces only
/// become readable `latencyMs` after the write that caused them.
final class LatencyTransport: ByteTransport {
    private let inner: ElmSimulator
    private let latencyMs: Int64
    private var visibleAt: Int64 = 0
    var writes: [String] = []

    init(_ inner: ElmSimulator, latencyMs: Int64) { self.inner = inner; self.latencyMs = latencyMs }

    func write(_ data: [UInt8]) throws {
        writes.append(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r", with: "<CR>"))
        try inner.write(data)
        visibleAt = monotonicMs() + latencyMs
    }

    var hasData: Bool { inner.hasData && monotonicMs() >= visibleAt }
    func readByte() -> Int { hasData ? inner.readByte() : -1 }
    func close() { inner.close() }
}
