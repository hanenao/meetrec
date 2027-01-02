import Foundation

/// Finds command-line tools. Apps started from the Finder do not get the `PATH` of the user's shell.
enum CommandLocator {
    static func resolve(_ name: String, overridePath: String?, extraDirectories: [String] = []) -> URL? {
        var candidates: [String] = []
        if let overridePath = overridePath?.trimmingCharacters(in: .whitespacesAndNewlines), !overridePath.isEmpty {
            candidates.append(overridePath)
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories =
            ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin"] + extraDirectories + path.split(separator: ":").map(String.init)
        candidates += directories.map { "\($0)/\(name)" }
        return
            candidates
            .map { ($0 as NSString).expandingTildeInPath }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
