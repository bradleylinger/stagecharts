#if canImport(PDFKit)
import Foundation
import PDFKit
#if canImport(Vision)
import Vision
#endif
#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
#else
import UIKit
private typealias PlatformFont = UIFont
#endif

/// Converts a SongSelect-style PDF chord sheet into ChordPro text.
public enum PDFChordSheetImporter {
    public enum ImportError: Error, CustomStringConvertible {
        case unreadable, noText
        public var description: String {
            switch self {
            case .unreadable: return "Couldn't open the PDF."
            case .noText: return "This PDF has no text layer (it may be a scan), so it can't be converted."
            }
        }
    }

    public static func chordPro(fromPDF url: URL) throws -> String {
        guard let doc = PDFDocument(url: url) else { throw ImportError.unreadable }
        return try chordPro(from: doc)
    }

    public static func chordPro(from doc: PDFDocument, relaxed: Bool = false) throws -> String {
        var pages: [[PDFGlyph]] = []
        var width: CGFloat = 612
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            width = page.bounds(for: .mediaBox).width
            pages.append(glyphs(on: page))
        }
        guard pages.contains(where: { !$0.isEmpty }) else { throw ImportError.noText }
        return resolveLigatures(ChordSheetLayout.chordPro(pages: pages, pageWidth: width, relaxed: relaxed))
    }

    /// A chords-over-lyrics PDF as a transposable chart, or nil when too few chords land over words to trust it:
    /// SongSelect's layout (bold chords) first, then any layout (PraiseCharts, Word and other publishers).
    /// The relaxed reading wins when it places clearly more chords: a few stray bold chords mustn't keep a
    /// PraiseCharts chart's chords on lines of their own.
    public static func chart(from doc: PDFDocument, readImages: Bool = true) -> String? {
        let strict = try? chordPro(from: doc)
        let relaxed = try? chordPro(from: doc, relaxed: true)
        let s = strict.map(inlineChords) ?? 0, r = relaxed.map(inlineChords) ?? 0
        if let relaxed, r >= 6, Double(r) > Double(s) * 1.5 {
            return ConversionStamp.stamped(relaxed.replacingOccurrences(of: "{x_source: songselect-pdf}", with: "{x_source: chord-chart}"))
        }
        if let strict, s >= 6 { return ConversionStamp.stamped(strict) }
        // No usable text (a scan, or a PDF that draws its words as shapes, like older SongSelect charts):
        // read the page pictures with on-device text recognition.
        if readImages, let read = chartFromImages(doc), inlineChords(read) >= 6 { return ConversionStamp.stamped(read) }
        return nil
    }

    /// The chart read from the pages' pictures (text recognition on this device; nothing is sent anywhere).
    public static func chartFromImages(_ doc: PDFDocument) -> String? {
        #if canImport(Vision)
        var pages: [[PDFGlyph]] = []
        var width: CGFloat = 612
        for i in 0..<min(doc.pageCount, 6) {
            guard let page = doc.page(at: i) else { continue }
            width = page.bounds(for: .mediaBox).width
            pages.append(recognizedGlyphs(on: page))
        }
        guard pages.contains(where: { $0.count > 20 }) else { return nil }
        let text = ChordSheetLayout.chordPro(pages: pages, pageWidth: width, fromImage: true)
        return text.replacingOccurrences(of: "{x_source: songselect-pdf}", with: "{x_source: chord-chart-image}")
        #else
        return nil
        #endif
    }

    /// Bar lines that text recognition read as I, 1 or l (next to a slash or another bar) as "|".
    static func barLinesFixed(_ chars: [Character]) -> [Character] {
        var out = chars
        var changed = true
        while changed {
            changed = false
            for n in out.indices where "I1l".contains(out[n]) {
                let prev = n > 0 ? out[n - 1] : " ", next = n + 1 < out.count ? out[n + 1] : " "
                if "/|".contains(prev) || "/|".contains(next) { out[n] = "|"; changed = true }
            }
        }
        return out
    }

    /// A word split into chord and bar-line pieces (offsets): "D///|" → "D", "///|"; "C2/D" stays whole.
    static func barSplit(_ w: String) -> [Range<Int>] {
        let c = Array(w)
        func isBar(_ n: Int) -> Bool {
            if c[n] == "|" { return true }
            guard c[n] == "/" else { return false }
            let prev: Character = n > 0 ? c[n - 1] : " ", next: Character = n + 1 < c.count ? c[n + 1] : " "
            return "/| ".contains(prev) || "/| ".contains(next)
        }
        var out: [Range<Int>] = [], start = 0
        for n in 1..<max(1, c.count) where isBar(n) != isBar(n - 1) { out.append(start..<n); start = n }
        if !c.isEmpty { out.append(start..<c.count) }
        return out
    }

    /// Where to split two chords read as one word ("D/F#G" → 4), if it is two chords.
    static func splitChords(_ s: String) -> Int? {
        guard s.count >= 2, !ChordSheetLayout.isChord(s) else { return nil }
        for k in stride(from: s.count - 1, through: 1, by: -1) {
            let a = String(s.prefix(k)), b = String(s.dropFirst(k))
            if ChordSheetLayout.isChord(a), ChordSheetLayout.isChord(b) { return k }
        }
        return nil
    }

    #if canImport(Vision)
    /// The page drawn at `scale` × and read with text recognition.
    /// `region`: part of the page to read (0–1, origin bottom left); results are still in whole-page coordinates.
    static func recognizedLines(on page: PDFPage, scale: CGFloat, region: CGRect? = nil) -> [VNRecognizedTextObservation] {
        let box = page.bounds(for: .mediaBox)
        let w = Int(box.width * scale), h = Int(box.height * scale)
        guard w > 0, h > 0, let ref = page.pageRef,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.minX, y: -box.minY)
        ctx.drawPDFPage(ref)
        guard let image = ctx.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false        // it would "correct" chords into words
        request.minimumTextHeight = 0.006
        if let region { request.regionOfInterest = region }
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results ?? []
    }

    /// Characters read from a page's picture, placed like PDF glyphs (each word's box shared out between its letters).
    static func recognizedGlyphs(on page: PDFPage) -> [PDFGlyph] {
        let box = page.bounds(for: .mediaBox)
        // Two readings at different sizes: each one now and then misses a short line (a lone chord), so a line
        // found by only one of them is kept too.
        // Vision gives boxes within the part of the page it read; this maps them onto the whole page (0–1).
        func onPage(_ b: CGRect, _ region: CGRect) -> CGRect {
            CGRect(x: region.minX + b.minX * region.width, y: region.minY + b.minY * region.height,
                   width: b.width * region.width, height: b.height * region.height)
        }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        var found = recognizedLines(on: page, scale: 3).map { ($0, whole) }
        for y in stride(from: 0.0, to: 1.0, by: 0.2) {
            let region = CGRect(x: 0, y: y, width: 1, height: min(0.25, 1 - y))
            for extra in recognizedLines(on: page, scale: 3, region: region) {
                let e = onPage(extra.boundingBox, region)
                let overlaps = found.contains { o, r in
                    let b = onPage(o.boundingBox, r), i = b.intersection(e)
                    return !i.isNull && i.width * i.height > 0.3 * min(b.width * b.height, e.width * e.height)
                }
                if !overlaps { found.append((extra, region)) }
            }
        }

        var glyphs: [PDFGlyph] = []
        for (obs, region) in found {
            func place(_ b: CGRect) -> CGRect {
                let p = onPage(b, region)
                return CGRect(x: box.minX + p.minX * box.width, y: box.minY + p.minY * box.height,
                              width: p.width * box.width, height: p.height * box.height)
            }
            guard let cand = obs.topCandidates(1).first else { continue }
            let line = cand.string
            let size = ((onPage(obs.boundingBox, region).height * box.height * 0.8) * 2).rounded() / 2
            // Words of the line. On a line of chords, bar lines read as I, 1 or l become "|", slashes and bars are
            // split from the chord before them ("D///|"), and two chords read as one ("D/F#G") are split apart.
            var words: [(Range<String.Index>, [Range<String.Index>])] = []
            var i = line.startIndex
            while i < line.endIndex {
                if line[i] == " " { i = line.index(after: i); continue }
                let end = line[i...].firstIndex(of: " ") ?? line.endIndex
                words.append((i..<end, [i..<end])); i = end
            }
            var barFixed = Self.barLinesFixed(Array(line))
            // A slash chord's slash read as I, l, 1 or | ("DIA" → "D/A").
            for (r, _) in words {
                let a = line.distance(from: line.startIndex, to: r.lowerBound), b = line.distance(from: line.startIndex, to: r.upperBound)
                let w = Array(barFixed[a..<b])
                guard !ChordSheetLayout.isChord(String(w)) else { continue }
                for k in w.indices where k > 0 && k < w.count - 1 && "Il1|".contains(w[k]) {
                    var t = w; t[k] = "/"
                    if ChordSheetLayout.isChord(String(t)) { barFixed[a + k] = "/"; break }
                }
            }
            func fixedText(_ r: Range<String.Index>) -> String {
                String(barFixed[line.distance(from: line.startIndex, to: r.lowerBound)..<line.distance(from: line.startIndex, to: r.upperBound)])
            }
            var chordParts: [[Range<String.Index>]] = []
            var chordLine = !words.isEmpty
            for (r, _) in words {
                var parts: [Range<String.Index>] = []
                for piece in Self.barSplit(fixedText(r)) {
                    let a = line.index(r.lowerBound, offsetBy: piece.lowerBound), b = line.index(r.lowerBound, offsetBy: piece.upperBound)
                    let t = fixedText(a..<b)
                    if ChordSheetLayout.isChord(t) || ChordSheetLayout.isChordRowExtra(t) { parts.append(a..<b) }
                    else if let k = splitChords(t) { let m = line.index(a, offsetBy: k); parts += [a..<m, m..<b] }
                    else { chordLine = false }
                }
                chordParts.append(parts)
            }
            if chordLine { for n in words.indices { words[n].1 = chordParts[n] } }
            let texts = words.map { chordLine ? fixedText($0.0) : String(line[$0.0]) }
            var prevWordMax = -CGFloat.infinity
            for (n, (whole, parts)) in words.enumerated() {
              let wholeBox = parts.count > 1 ? (try? cand.boundingBox(for: whole)?.boundingBox).map(place) : nil
              let wholeCount = CGFloat(line.distance(from: whole.lowerBound, to: whole.upperBound))
              for part in parts {
                let i = part.lowerBound, end = part.upperBound
                // "1" in a line of words is the word "I" (and "1'm" is "I'm").
                var fixI = false
                if !chordLine, line[i] == "1" || line[i] == "|", texts.filter({ $0.first?.isLetter == true }).count >= 2 {
                    let after = line[i..<end].dropFirst()
                    let next = n + 1 < texts.count ? texts[n + 1] : ""
                    fixI = (after.isEmpty && next.first?.isLowercase == true) || after.first == "'" || after.first == "’"
                }
                // A piece of a word: its share of the word's box (Vision's boxes for pieces are rough).
                let pieceBox = wholeBox.map { b -> CGRect in
                    let a = CGFloat(line.distance(from: whole.lowerBound, to: i)), c = CGFloat(line.distance(from: i, to: end))
                    return CGRect(x: b.minX + b.width * a / wholeCount, y: b.minY, width: b.width * c / wholeCount, height: b.height)
                }
                guard var wordBox = pieceBox ?? (try? cand.boundingBox(for: i..<end)?.boundingBox).map(place) else { continue }
                // A box that runs back over the word before it is wrong: put the word just after that one.
                let letters = CGFloat(line.distance(from: i, to: end))
                if wordBox.minX < prevWordMax - 1 {
                    let w = min(wordBox.width, letters * size * 0.7)
                    wordBox = CGRect(x: prevWordMax + size * 0.5, y: wordBox.minY, width: w, height: wordBox.height)
                }
                // Keep a clear gap after each word, so words don't run together.
                wordBox.size.width = max(wordBox.width - size * 0.35, wordBox.width * 0.75)
                prevWordMax = wordBox.maxX
                // Each letter's own box where Vision gives a sensible one (inside the word, left to right),
                // else an even share of the word.
                let chars = Array(line[i..<end].indices)
                let step = wordBox.width / CGFloat(max(1, chars.count))
                var lastMax = wordBox.minX
                for (n, ci) in chars.enumerated() {
                    var ch = chordLine ? barFixed[line.distance(from: line.startIndex, to: ci)] : line[ci]
                    if ch == "♯" { ch = "#" } else if ch == "♭" { ch = "b" }
                    if fixI, n == 0 { ch = "I" }
                    if "•·●".contains(ch) { continue }
                    var r = CGRect(x: wordBox.minX + CGFloat(n) * step, y: wordBox.minY, width: step * 0.9, height: wordBox.height)
                    if let own = (try? cand.boundingBox(for: ci..<line.index(after: ci))?.boundingBox).map(place),
                       own.minX >= lastMax - 0.5, own.maxX <= wordBox.maxX + 1, own.width > 0.3, own.width < wordBox.width {
                        r = CGRect(x: own.minX, y: wordBox.minY, width: own.width, height: wordBox.height)
                    }
                    lastMax = r.maxX
                    glyphs.append(PDFGlyph(char: ch, rect: r, bold: false, size: size))
                }
              }
            }
        }
        return glyphs
    }
    #endif

    /// Chords placed over words (not counting chord-only lines like an intro).
    public static func inlineChords(_ chordPro: String) -> Int {
        ChordProSong(chordPro).sections.flatMap(\.lines).reduce(0) { n, line in
            guard case .lyrics(let segs) = line, segs.contains(where: { !$0.lyric.trimmingCharacters(in: .whitespaces).isEmpty }) else { return n }
            return n + segs.filter { $0.chord != nil }.count
        }
    }

    static let ligaturePlaceholder: Character = "\u{FFFD}"

    /// Replaces ligature placeholders with whichever of fi/fl/ff/ffi/ffl makes a real word.
    static func resolveLigatures(_ text: String) -> String {
        guard text.contains(ligaturePlaceholder) else { return text }
        let options = ["fi", "fl", "ff", "ffi", "ffl"]
        // Include syllable continuations ("af?ec - tion") and chord markers inside the word, so the
        // spell check sees the whole word ("affection").
        let regex = try! NSRegularExpression(pattern: "[\\p{L}\u{FFFD}'’]*\u{FFFD}[\\p{L}\u{FFFD}'’]*(?:\\s+-\\s+(?:\\[[^\\]]*\\])?[\\p{L}'’]+)*")
        var result = text
        let ns = text as NSString
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let word = ns.substring(with: m.range)
            let whole = word.replacingOccurrences(of: #"\s+-\s+|\[[^\]]*\]"#, with: "", options: .regularExpression)
            let choice = options.first { isWord(whole.replacingOccurrences(of: "\u{FFFD}", with: $0)) } ?? "fi"
            let fixed = word.replacingOccurrences(of: "\u{FFFD}", with: choice)
            result = (result as NSString).replacingCharacters(in: m.range, with: fixed)
        }
        return result
    }

    static func isWord(_ word: String) -> Bool {
        let w = word.trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
        #if os(macOS)
        let r = NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: "en", wrap: false,
                                                    inSpellDocumentWithTag: 0, wordCount: nil)
        return r.location == NSNotFound
        #else
        let r = UITextChecker().rangeOfMisspelledWord(in: w, range: NSRange(location: 0, length: (w as NSString).length),
                                                      startingAt: 0, wrap: false, language: "en")
        return r.location == NSNotFound
        #endif
    }

    static func glyphs(on page: PDFPage) -> [PDFGlyph] {
        guard let text = page.string else { return [] }
        let ns = text as NSString
        let attr = page.attributedString
        let fontsAligned = attr?.length == ns.length
        var result: [PDFGlyph] = []
        result.reserveCapacity(ns.length)
        for i in 0..<ns.length {
            let piece = ns.substring(with: NSRange(location: i, length: 1))
            guard var ch = piece.first, !ch.isWhitespace else { continue }
            // SongSelect PDFs map the "fi"/"fl" ligature glyph to U+0000. Keep a placeholder
            // and resolve the spelling afterwards; drop any other control characters.
            if ch == "\u{0}" { ch = ligaturePlaceholder }
            else if ch.unicodeScalars.first.map({ CharacterSet.controlCharacters.contains($0) }) ?? true { continue }
            // Note: page.characterBounds(at:) drifts by one index after each line break,
            // so use a one-character selection, which is accurate.
            guard let rect = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) else { continue }
            guard rect.width > 0, rect.height > 0 else { continue }
            var bold = false
            var size = rect.height
            if fontsAligned, let font = attr?.attribute(.font, at: i, effectiveRange: nil) as? PlatformFont {
                let name = font.fontName.lowercased()
                bold = name.contains("bold") || name.contains("black") || name.contains("heavy")
                size = font.pointSize
            }
            result.append(PDFGlyph(char: ch, rect: rect, bold: bold, size: size))
        }
        return result
    }
}
#endif
