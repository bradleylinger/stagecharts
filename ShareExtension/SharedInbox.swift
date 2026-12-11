import Foundation

/// Files shared to StageCharts from other apps ("Add to StageCharts" in the share sheet) wait here, in the app
/// group both share, until StageCharts next opens and imports them. Compiled into the app and the extension.
enum SharedInbox {
    static let group = "group.com.bradlinger.stagecharts"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Inbox", isDirectory: true)
    }

    /// Copies `file` in under `name` (each share in its own folder, so names never collide).
    @discardableResult
    static func add(_ file: URL, name: String) throws -> URL {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(clean(name))
        try FileManager.default.copyItem(at: file, to: target)
        return target
    }

    static func add(_ data: Data, name: String) throws {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        let dir = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: dir.appendingPathComponent(clean(name)))
    }

    /// Everything waiting, oldest first.
    static func pending() -> [URL] {
        guard let folder else { return [] }
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return dirs.sorted {
            ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
                < ((try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast)
        }
        .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        .filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    /// Removes imported files (and their folders).
    static func remove(_ files: [URL]) {
        for f in files { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
    }

    static func clean(_ name: String) -> String {
        let s = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s.hasPrefix(".") ? "Shared chart" : s
    }
}
