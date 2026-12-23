#if canImport(PDFKit)
import XCTest
import PDFKit
@testable import ChordProKit

/// Regression check against a private folder of real chord-chart PDFs (never in the public repo: the charts are
/// copyrighted). Each "Name.pdf" has an approved conversion beside it: "Name.chordpro", or "Name.none" when the
/// converter should leave it as a PDF. A PDF whose conversion differs gets "Name.actual.chordpro" (or
/// "Name.actual.none") written next to it for review, and the test fails.
///
///   CUES_PDF_CORPUS=/path/to/folder swift test --filter PDFCorpusTests          check
///   CUES_PDF_CORPUS=/path/to/folder CUES_PDF_CORPUS_RECORD=1 swift test …        approve what it makes now
/// (tools/pdf-corpus.sh does both.) New PDFs without an approved file are recorded the first time.
final class PDFCorpusTests: XCTestCase {
    func testCorpus() throws {
        guard let path = ProcessInfo.processInfo.environment["CUES_PDF_CORPUS"] else {
            throw XCTSkip("Set CUES_PDF_CORPUS to a folder of chord-chart PDFs")
        }
        let record = ProcessInfo.processInfo.environment["CUES_PDF_CORPUS_RECORD"] == "1"
        let dir = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let pdfs = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(pdfs.isEmpty, "No PDFs in \(path)")
        var changed: [String] = [], added: [String] = []
        for pdf in pdfs {
            let base = pdf.deletingPathExtension()
            let made = PDFDocument(url: pdf).flatMap { PDFChordSheetImporter.chart(from: $0) }
                .map { PraiseChartsTitle.completed($0, fileName: base.lastPathComponent) }
            let approvedChart = base.appendingPathExtension("chordpro"), approvedNone = base.appendingPathExtension("none")
            let actualChart = URL(fileURLWithPath: base.path + ".actual.chordpro"), actualNone = URL(fileURLWithPath: base.path + ".actual.none")
            try? fm.removeItem(at: actualChart); try? fm.removeItem(at: actualNone)
            let hasApproved = fm.fileExists(atPath: approvedChart.path) || fm.fileExists(atPath: approvedNone.path)
            if record || !hasApproved {
                try? fm.removeItem(at: approvedChart); try? fm.removeItem(at: approvedNone)
                if let made { try made.write(to: approvedChart, atomically: true, encoding: .utf8) }
                else { try Data().write(to: approvedNone) }
                if !hasApproved { added.append(pdf.lastPathComponent) }
                continue
            }
            let approved = try? String(contentsOf: approvedChart, encoding: .utf8)
            if Self.comparable(approved) == Self.comparable(made) { continue }
            changed.append(pdf.lastPathComponent)
            if let made { try made.write(to: actualChart, atomically: true, encoding: .utf8) } else { try Data().write(to: actualNone) }
        }
        if !added.isEmpty { print("PDF corpus: recorded \(added.count) new: \(added.joined(separator: ", "))") }
        XCTAssertTrue(changed.isEmpty, "Conversion changed for \(changed.count) of \(pdfs.count) PDFs (see the .actual files): \(changed.joined(separator: ", "))")
    }

    /// Without the converter stamp, which changes with every converter version.
    static func comparable(_ s: String?) -> String? {
        s?.components(separatedBy: "\n").filter { !$0.hasPrefix("{x_converter:") && !$0.hasPrefix("{x_converted:") }.joined(separator: "\n")
    }
}
#endif
