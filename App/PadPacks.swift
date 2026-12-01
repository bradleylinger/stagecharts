import Foundation
import ChordProKit

/// A pad pack: recordings the player loaded, one per key (file names say the key). Stored on this device only,
/// in Application Support/Pads/<pack name>/, since the files are large and audio setups differ per device.
struct PadPack: Identifiable, Equatable {
    let name: String
    /// Key root (0 = C) → recording.
    let files: [Int: URL]
    var id: String { name }

    /// The recording for a key: its own, or the nearest one shifted (up to 6 semitones) when the pack lacks it.
    func file(for root: Int) -> (url: URL, semitones: Int)? {
        for distance in 0...6 {
            for shift in distance == 0 ? [0] : [distance, -distance] {
                // A file in (root - shift) played `shift` semitones higher.
                if let u = files[((root - shift) % 12 + 12) % 12] { return (u, shift) }
            }
        }
        return nil
    }

    /// Keys the pack has its own recording for, spelled for display.
    var keyNames: String {
        files.keys.sorted().map { Key(root: $0, isMinor: false).description }.joined(separator: " ")
    }
}

enum PadPacks {
    static let audioExtensions: Set<String> = ["wav", "aif", "aiff", "caf", "m4a", "mp3", "aac", "flac"]

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Pads", isDirectory: true)
    }

    static func list() -> [PadPack] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> PadPack? in
            let files = keyedFiles(in: (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            return files.isEmpty ? nil : PadPack(name: dir.lastPathComponent, files: files)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Audio files whose names say a key, by key root (the first file wins if two name the same key).
    static func keyedFiles(in urls: [URL]) -> [Int: URL] {
        var out: [Int: URL] = [:]
        for u in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where audioExtensions.contains(u.pathExtension.lowercased()) {
            if let k = Key.inFileName(u.lastPathComponent), out[k.root] == nil { out[k.root] = u }
        }
        return out
    }

    struct ImportError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Copies a folder of pad recordings (or several picked files) into a new pack. Returns the pack.
    static func importPack(from picked: [URL]) throws -> PadPack {
        let fm = FileManager.default
        var sources: [URL] = []
        var name = "Pads"
        for url in picked {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                name = url.lastPathComponent
                let inside = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                sources += try copyToTemp(inside)
            } else {
                name = url.deletingLastPathComponent().lastPathComponent
                sources += try copyToTemp([url])
            }
        }
        let keyed = keyedFiles(in: sources)
        guard !keyed.isEmpty else {
            throw ImportError(message: "None of the files' names say a key. Name them like “Pad - C.m4a”, “Pad - C#.m4a”… (wav, aif, m4a, mp3, flac).")
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = Set(list().map(\.name))
        var unique = name, n = 2
        while existing.contains(unique) || fm.fileExists(atPath: folder.appendingPathComponent(unique).path) {
            unique = "\(name) \(n)"; n += 1
        }
        let dest = folder.appendingPathComponent(unique, isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var files: [Int: URL] = [:]
        for (root, src) in keyed {
            let to = dest.appendingPathComponent(src.lastPathComponent)
            try fm.moveItem(at: src, to: to)
            files[root] = to
        }
        Set(sources.map { $0.deletingLastPathComponent() }).forEach { try? fm.removeItem(at: $0) }
        return PadPack(name: unique, files: files)
    }

    /// Picked files are copied out while access lasts (iOS: security-scoped), into a temporary folder.
    private static func copyToTemp(_ urls: [URL]) throws -> [URL] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pad-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return try urls.filter { audioExtensions.contains($0.pathExtension.lowercased()) }.map { u in
            let to = tmp.appendingPathComponent(u.lastPathComponent)
            try FileManager.default.copyItem(at: u, to: to)
            return to
        }
    }

    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name, isDirectory: true))
    }
}
