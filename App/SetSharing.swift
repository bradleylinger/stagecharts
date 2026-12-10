import Foundation
import ChordProKit
import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    /// A set list plus its song charts, for sending to another device running StageCharts.
    static let stageSet = UTType(exportedAs: "com.bradlinger.stagecharts.set", conformingTo: .json)
}

/// File format of a .stageset: the set (with per-song keys/capos) and the ChordPro text of every song.
struct SetBundle: Codable {
    struct Song: Codable {
        var fileName: String
        var chordPro: String
        var notes: [SongNote]? = nil      // sticky notes travel with the chart
        var tempo: Int? = nil             // the band's BPM
        var pdfData: Data? = nil          // original document of a PDF-only song
        var recordingKey: String? = nil   // the key its practice recording is in, when that isn't the chart's
        var partShifts: [String: Int]? = nil   // parts in another key than the recording: label → semitones above it
    }
    /// A practice track carried after the JSON in a set file sent "with practice tracks" (never in band sync).
    struct Track: Codable {
        var song: String          // the song's file name
        var part: String?         // the part's label; nil = the song's recording
        var ext: String
        var size: Int
    }
    var format = 1
    var set: SetList
    var songs: [Song]
    var tracks: [Track]? = nil
}

/// A set file with practice tracks: "STAGESET2\n", the JSON's length (8 bytes, little-endian), the JSON, then each
/// track's bytes in the order `tracks` lists them. Audio is already compressed, so it's stored as it is; without
/// tracks a set file stays plain JSON, which every version reads.
enum SetFileFormat {
    static let magic = Data("STAGESET2\n".utf8)
    static let audioExtensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac", "flac", "mp4"]
}

extension SongLibrary {
    /// Writes the set and its songs to a temporary .stageset file.
    func makeSetBundle(_ set: SetList) -> SetBundle {
        var seen = Set<String>()
        let songs = set.items.compactMap { item -> SetBundle.Song? in
            guard seen.insert(item.songID).inserted, let f = song(id: item.songID) else { return nil }
            let s = settings(for: f.id)
            let pdf = f.pdfURL.flatMap { try? Data(contentsOf: $0) }
            return SetBundle.Song(fileName: f.id, chordPro: f.raw, notes: s.notes.isEmpty ? nil : s.notes, tempo: s.tempo, pdfData: pdf,
                                  recordingKey: s.recordingKey, partShifts: s.partShifts.isEmpty ? nil : s.partShifts)
        }
        return SetBundle(set: set, songs: songs)
    }

    func exportSetBundle(_ set: SetList, withTracks: Bool = false) throws -> URL {
        var bundle = makeSetBundle(set)
        let safe = set.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe).stageset")
        let files = withTracks ? practiceTracks(for: set) : []
        guard !files.isEmpty else {
            try JSONEncoder.setLists.encode(bundle).write(to: url, options: .atomic)
            return url
        }
        bundle.tracks = files.map(\.track)
        let json = try JSONEncoder.setLists.encode(bundle)
        try? FileManager.default.removeItem(at: url)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        var length = UInt64(json.count).littleEndian
        try out.write(contentsOf: SetFileFormat.magic + Data(bytes: &length, count: 8) + json)
        for f in files { try out.write(contentsOf: try Data(contentsOf: f.url, options: .alwaysMapped)) }
        return url
    }

    /// The recordings and parts of a set's songs, as they'd go into a set file.
    func practiceTracks(for set: SetList) -> [(track: SetBundle.Track, url: URL)] {
        var seen = Set<String>()
        return set.items.flatMap { item -> [(track: SetBundle.Track, url: URL)] in
            guard seen.insert(item.songID).inserted, song(id: item.songID) != nil else { return [] }
            let id = item.songID
            let files: [(String?, URL)] = (PracticeFiles.recording(for: id, base: base).map { [(nil, $0)] } ?? [])
                + PracticeFiles.parts(for: id, base: base).map { (PracticeFiles.label($0), $0) }
            return files.compactMap { part, url in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                return (SetBundle.Track(song: id, part: part, ext: url.pathExtension.lowercased(), size: size), url)
            }
        }
    }

    /// Imports a received .stageset: adds/updates its songs and adds the set (replacing an older
    /// copy of the same set). Returns the set's id.
    @discardableResult
    func importSetBundle(_ url: URL) throws -> UUID {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let m = SetFileFormat.magic
        guard data.count > m.count + 8, data.prefix(m.count) == m else {
            return try importSetBundle(JSONDecoder.setLists.decode(SetBundle.self, from: data))
        }
        let length = data[data.startIndex + m.count ..< data.startIndex + m.count + 8]
            .reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let start = m.count + 8
        guard length <= UInt64(data.count - start) else { throw CocoaError(.fileReadCorruptFile) }
        let json = data[data.startIndex + start ..< data.startIndex + start + Int(length)]
        let bundle = try JSONDecoder.setLists.decode(SetBundle.self, from: Data(json))
        var offset = start + Int(length)
        var received: [(SetBundle.Track, Data)] = []
        for t in bundle.tracks ?? [] {
            guard t.size >= 0, offset + t.size <= data.count else { throw CocoaError(.fileReadCorruptFile) }
            received.append((t, data[data.startIndex + offset ..< data.startIndex + offset + t.size]))
            offset += t.size
        }
        let id = try importSetBundle(bundle)
        for (t, bytes) in received { try importTrack(t, Data(bytes)) }
        if !received.isEmpty { onLocalChange?() }
        return id
    }

    /// Puts a received recording or part in the library, replacing the song's recording or the part with the same
    /// label (the sender's copy is the one the band is learning from). Other parts stay as they are.
    private func importTrack(_ t: SetBundle.Track, _ data: Data) throws {
        let songID = (t.song as NSString).lastPathComponent       // never write outside Recordings/
        let ext = t.ext.lowercased()
        guard !songID.isEmpty, !songID.hasPrefix("."), SetFileFormat.audioExtensions.contains(ext) else { return }
        let fm = FileManager.default
        if let part = t.part {
            let label = PracticeFiles.cleanLabel(part)
            let same = PracticeFiles.parts(for: songID, base: base).filter { PracticeFiles.label($0) == label }
            if same.count == 1, same[0].pathExtension.lowercased() == ext, (try? Data(contentsOf: same[0])) == data { return }
            same.forEach { try? fm.removeItem(at: $0) }
            let dir = PracticeFiles.partsFolder(for: songID, base: base)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent(label).appendingPathExtension(ext), options: .atomic)
        } else {
            if let old = PracticeFiles.recording(for: songID, base: base) {
                if old.pathExtension.lowercased() == ext, (try? Data(contentsOf: old)) == data { return }
                PracticeFiles.remove(for: songID, base: base)
            }
            let dir = PracticeFiles.folder(base: base)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let key = (songID as NSString).deletingPathExtension
            try data.write(to: dir.appendingPathComponent(key).appendingPathExtension(ext), options: .atomic)
        }
    }

    /// Writes the bundle's songs (only those that changed) and adds/replaces its set.
    @discardableResult
    func importSetBundle(_ bundle: SetBundle) throws -> UUID {
        for s in bundle.songs { try importShared(s) }
        reload()
        replaceOrAddSet(bundle.set)
        return bundle.set.id
    }

    /// One song from the leader / a set file (chart, original PDF, notes, tempo). Call reload() after.
    func importShared(_ s: SetBundle.Song) throws {
            let name = (s.fileName as NSString).lastPathComponent     // never write outside Songs/
            guard !name.isEmpty, !name.hasPrefix(".") else { return }
            if let data = s.pdfData, let pdfName = ChordProSong(s.chordPro).pdfFile {
                let safe = (pdfName as NSString).lastPathComponent
                let dest = pdfFolder.appendingPathComponent(safe)
                if (try? Data(contentsOf: dest)) != data {
                    try FileManager.default.createDirectory(at: pdfFolder, withIntermediateDirectories: true)
                    Self.coordinatedWrite(data, to: dest)
                }
            }
            if song(id: name)?.raw != s.chordPro {
                try s.chordPro.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            if let notes = s.notes, settings(for: name).notes != notes { update(name) { $0.notes = notes } }
            if let t = s.tempo, settings(for: name).tempo != t { update(name) { $0.tempo = t } }
            if let k = s.recordingKey, settings(for: name).recordingKey != k { update(name) { $0.recordingKey = k } }
            if let p = s.partShifts {      // the sender's parts in other keys (labels this device has kept are left)
                let merged = settings(for: name).partShifts.merging(p) { _, theirs in theirs }
                if merged != settings(for: name).partShifts { update(name) { $0.partShifts = merged } }
            }
    }

    /// A single song packaged for band sync.
    func sharedSong(_ f: SongFile) -> SetBundle.Song {
        let s = settings(for: f.id)
        return SetBundle.Song(fileName: f.id, chordPro: f.raw, notes: s.notes.isEmpty ? nil : s.notes, tempo: s.tempo,
                              pdfData: f.pdfURL.flatMap { try? Data(contentsOf: $0) })
    }
}

/// Lazily-built .stageset for ShareLink (AirDrop / Messages / Mail / Files).
@available(iOS 16, macOS 13, *)
struct SharedSetFile: Transferable {
    let name: String
    let make: @MainActor () throws -> URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .stageSet) { item in
            SentTransferredFile(try await MainActor.run { try item.make() })
        }
    }
}

/// Sends a set (charts, notes, keys and, if wanted, the songs' recordings and parts) as a file the band opens in
/// StageCharts: the main way a set reaches the band before rehearsal.
@available(iOS 17, macOS 14, *)
struct SendSetSheet: View {
    let setID: UUID
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var withTracks: Bool?

    private struct Row: Identifiable { let id: String; let title: String; let parts: [String]; let size: Int }

    var body: some View {
        NavigationStack {
            Form {
                if let set = library.setList(id: setID) {
                    let tracks = library.practiceTracks(for: set)
                    let rows = rows(tracks)
                    let total = tracks.reduce(0) { $0 + $1.track.size }
                    let include = (withTracks ?? !tracks.isEmpty) && !tracks.isEmpty
                    Section {
                        LabeledContent("Songs", value: "\(Set(set.items.map(\.songID)).count)")
                        Toggle(isOn: Binding(get: { include }, set: { withTracks = $0 })) {
                            Text("Include practice tracks")
                            Text(tracks.isEmpty ? "None of these songs has a recording or parts yet (add them in Practice)."
                                                : "\(tracks.count) track\(tracks.count == 1 ? "" : "s"), \(Self.size(total))")
                        }
                        .disabled(tracks.isEmpty)
                    }
                    if include {
                        Section {
                            ForEach(rows) { r in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.title)
                                        Text(r.parts.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Self.size(r.size)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        } header: {
                            Text("Practice tracks")
                        } footer: {
                            Text("Split instrument tracks aren't sent: each device splits a recording itself in about a minute.")
                        }
                        Section {
                            Label {
                                Text("Only send recordings your church is licensed to share for rehearsal, such as under a CCLI Rehearsal License, or a MultiTracks RehearsalPack for their tracks. Buying a song or track usually covers only your own listening.")
                            } icon: { Image(systemName: "checkmark.seal") }
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        } header: {
                            Text("Licensing")
                        }
                    }
                    Section {
                        ShareLink(item: SharedSetFile(name: set.name) { try library.exportSetBundle(set, withTracks: include) },
                                  preview: SharePreview(include ? "\(set.name) – set list and practice tracks" : "\(set.name) – set list")) {
                            Label(include ? "Send set list and tracks (\(Self.size(total)))…" : "Send set list…", systemImage: "paperplane")
                        }
                    } footer: {
                        Text(include
                             ? "Send it in Messages or Mail (Mail sends big files with Mail Drop), or save it to iCloud Drive or Google Drive and share the link, or AirDrop it. Band members open the file in StageCharts 1.9 or later: the set, charts and tracks go into their library, ready in Practice. Sending the set again later updates their copy."
                             : "Send it in Messages or Mail, AirDrop it, or save it to iCloud Drive or Google Drive and share the link. Band members open the file in StageCharts and the set goes into their library. Sending the set again later updates their copy.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Send set list")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    private func rows(_ tracks: [(track: SetBundle.Track, url: URL)]) -> [Row] {
        var order: [String] = [], bySong: [String: [SetBundle.Track]] = [:]
        for t in tracks.map(\.track) {
            if bySong[t.song] == nil { order.append(t.song) }
            bySong[t.song, default: []].append(t)
        }
        return order.map { id in
            let ts = bySong[id] ?? []
            return Row(id: id, title: library.song(id: id)?.song.title ?? id,
                       parts: ts.map { $0.part ?? "Recording" }, size: ts.reduce(0) { $0 + $1.size })
        }
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
