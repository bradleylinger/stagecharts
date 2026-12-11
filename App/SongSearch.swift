import SwiftUI
import PDFKit
import Vision
import ImageIO
import ChordProKit

/// Library search: title, author and CCLI number, then the words — a chart's lyrics, or the text of a PDF-only
/// song's document (read with PDFKit; scans and photos are read with on-device text recognition). Document text
/// is worked out once per file and kept in this device's caches.
@MainActor
final class SongSearchIndex: ObservableObject {
    static let shared = SongSearchIndex()

    /// Bumped when more documents have been read, so open searches update.
    @Published private(set) var revision = 0

    private struct Document: Codable { let stamp: String; let lines: [String] }
    private struct Words { let lines: [String]; let spaced: String; let compact: String }

    private var documents: [String: Document] = [:]      // document file name → its text
    private var words: [String: (raw: String, words: Words)] = [:]   // song id → searchable words
    private var documentWords: [String: (stamp: String, words: Words)] = [:]
    private var reading: Task<Void, Never>?
    private var again = false

    private nonisolated static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts/document-text.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.cacheURL),
           let saved = try? JSONDecoder().decode([String: Document].self, from: data) { documents = saved }
    }

    // MARK: Reading documents

    /// Reads (in the background) any PDF-only song's document that's new or changed since it was last read.
    func update(_ songs: [SongFile]) {
        if reading != nil { again = true; return }
        let todo: [(name: String, url: URL, stamp: String)] = songs.compactMap { f in
            guard let url = f.pdfURL, let stamp = Self.stamp(url), documents[url.lastPathComponent]?.stamp != stamp else { return nil }
            return (url.lastPathComponent, url, stamp)
        }
        guard !todo.isEmpty else { return }
        reading = Task { [weak self] in
            for item in todo {
                let lines = await Task.detached(priority: .utility) { Self.readText(item.url) }.value
                guard let self else { return }
                documents[item.name] = Document(stamp: item.stamp, lines: lines)
                revision += 1
            }
            guard let self else { return }
            let snapshot = documents
            Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(snapshot).write(to: Self.cacheURL, options: .atomic)
            }
            reading = nil
            if again { again = false; update(songs) }
        }
    }

    private nonisolated static func stamp(_ url: URL) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let date = v.contentModificationDate else { return nil }
        return "\(size)-\(date.timeIntervalSince1970)"
    }

    /// A document's lines of text: the PDF's own text, or recognised text for scans and photos.
    nonisolated static func readText(_ url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return [] }
            let text = doc.string ?? ""
            if text.filter({ $0.isLetter }).count >= 20 { return lines(text) }
            var out: [String] = []                                  // a scan: recognise the first few pages
            for i in 0..<min(doc.pageCount, 6) {
                if let page = doc.page(at: i), let image = render(page) { out += recognise(image) }
            }
            return out
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
        return recognise(image)
    }

    private nonisolated static func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private nonisolated static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let scale = 2000 / max(bounds.width, bounds.height, 1)
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let thumbnail = page.thumbnail(of: size, for: .mediaBox)
        #if os(iOS)
        return thumbnail.cgImage
        #else
        return thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    private nonisolated static func recognise(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        // Top to bottom, then left to right (Vision's origin is the bottom left).
        return (request.results ?? [])
            .sorted { abs($0.boundingBox.midY - $1.boundingBox.midY) > 0.01 ? $0.boundingBox.midY > $1.boundingBox.midY
                                                                           : $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }
    }

    /// The text of a PDF-only song's document, if it's been read.
    func documentLines(for file: SongFile) -> [String]? {
        file.pdfURL.flatMap { documents[$0.lastPathComponent]?.lines }
    }

    // MARK: Matching

    enum Match {
        case details            // title, author or CCLI number
        case words(String?)     // the lyrics or document text, with the matching line if there's a clear one
    }

    /// The songs that match `query`: title, author and CCLI matches first, then songs whose words match.
    func filter(_ songs: [SongFile], _ query: String) -> [SongFile] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return songs }
        var details: [SongFile] = [], byWords: [SongFile] = []
        for f in songs {
            switch match(f, q) {
            case .details: details.append(f)
            case .words: byWords.append(f)
            case nil: break
            }
        }
        return details + byWords
    }

    func match(_ file: SongFile, _ query: String) -> Match? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        if file.song.title.localizedStandardContains(q)
            || file.song.artists.joined(separator: " ").localizedStandardContains(q)
            || (file.song.ccli ?? "") == q { return .details }
        let keywords = file.song.meta["keywords"] ?? ""
        if keywords.localizedStandardContains(q) { return .details }
        // Several words ("70s upbeat", "grace hymn"): each must be in the title, author, keywords or words.
        let terms = q.split(separator: " ").map(String.init).filter { $0.count >= 2 }
        if terms.count > 1 {
            let details = file.song.title + " " + file.song.artists.joined(separator: " ") + " " + keywords
            if terms.allSatisfy({ details.localizedStandardContains($0) }) { return .details }
            if let w = words(for: file), terms.allSatisfy({ details.localizedStandardContains($0) || w.spaced.contains(Self.spaced($0)) }),
               !w.spaced.contains(Self.spaced(q)) {
                return .words(nil)
            }
        }
        let spacedQuery = Self.spaced(q), compactQuery = Self.compact(q)
        guard compactQuery.count >= 3, let w = words(for: file) else { return nil }
        // Spaced: whole words in order. Compact (no spaces or punctuation): lyrics split into syllables
        // ("A - maz - ing") or across lines still match.
        guard w.spaced.contains(spacedQuery) || (compactQuery.count >= 6 && w.compact.contains(compactQuery)) else { return nil }
        return .words(line(in: w.lines, for: compactQuery))
    }

    /// The matching line (or pair of lines) to show under the song.
    private func line(in lines: [String], for compactQuery: String) -> String? {
        for l in lines where Self.compact(l).contains(compactQuery) { return l }
        for i in lines.indices.dropLast() where Self.compact(lines[i] + lines[i + 1]).contains(compactQuery) {
            return lines[i] + " / " + lines[i + 1]
        }
        return nil
    }

    private func words(for file: SongFile) -> Words? {
        if let url = file.pdfURL {
            guard let doc = documents[url.lastPathComponent] else { return nil }
            if let cached = documentWords[url.lastPathComponent], cached.stamp == doc.stamp { return cached.words }
            let w = Self.words(doc.lines)
            documentWords[url.lastPathComponent] = (doc.stamp, w)
            return w
        }
        if let cached = words[file.id], cached.raw == file.raw { return cached.words }
        let lyrics: [String] = file.song.sections.flatMap { section in
            section.lines.compactMap { line -> String? in
                guard case .lyrics(let segments) = line else { return nil }
                let text = segments.map(\.lyric).joined().trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }
        let w = Self.words(lyrics)
        words[file.id] = (file.raw, w)
        return w
    }

    private static func words(_ lines: [String]) -> Words {
        Words(lines: lines, spaced: " " + lines.map(spaced).joined(separator: " ") + " ", compact: lines.map(compact).joined())
    }

    /// Lowercase, no accents, punctuation as spaces, single spaces.
    nonisolated static func spaced(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    nonisolated static func compact(_ s: String) -> String { spaced(s).replacingOccurrences(of: " ", with: "") }
}
