import Foundation

/// Walks up from this source file until `marker` exists next to it.
private func findUp(_ marker: String) -> URL {
    var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while url.path != "/" {
        if FileManager.default.fileExists(atPath: url.appendingPathComponent(marker).path) { return url }
        url.deleteLastPathComponent()
    }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
}

/// Root of the whole repository (contains the shared test ECU files and ios/).
let repoRoot = findUp("EdiabasLib")
/// This Swift package (MiniMeterCore/).
let kitRoot = findUp("Package.swift")

/// Folder with the ECU files of a licensed set under <repo>/SGBD (either `<name>/ecu` or `<name>` itself).
func ecuSetDir(_ name: String, marker: String) -> String {
    let base = repoRoot.appendingPathComponent("SGBD/\(name)")
    for candidate in [base.appendingPathComponent("ecu"), base] {
        if FileManager.default.fileExists(atPath: candidate.appendingPathComponent(marker).path) { return candidate.path }
    }
    return base.appendingPathComponent("ecu").path
}
