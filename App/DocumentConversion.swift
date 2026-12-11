import Foundation
import PDFKit
import MigrationKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Turns the documents other apps keep charts in (Word, RTF, plain text, Pages, photos) into a PDF StageCharts
/// can show and read chords from. Used by migrations; works on the Mac and iPad (old binary .doc files only on
/// the Mac, which can read them).
enum DocumentConversion {
    /// File types a chart can be in that this reads as text (OnSong or ChordPro), not as a document.
    static let chartTextExtensions: Set<String> = ["onsong", "chordpro", "chopro", "cho", "crd", "pro", "cpm", "txt", "text"]
    /// Documents shown as they are (made into a PDF): Word, RTF, Pages and photos.
    static let documentExtensions: Set<String> = ["doc", "docx", "rtf", "rtfd", "pages", "png", "jpg", "jpeg", "heic", "gif", "tif", "tiff"]

    /// A PDF of `url`, or nil (with why) when it can't be made here.
    @MainActor
    static func pdf(from url: URL) -> (data: Data?, kind: String, why: String?) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            return ((try? Data(contentsOf: url)), "PDF", nil)
        case "doc", "docx", "rtf", "rtfd":
            #if os(macOS)
            return (documentToPDF(url), "Word", nil)
            #else
            if ext == "doc" { return (nil, "Word", "an old Word .doc: import this backup on a Mac to bring it in") }
            guard let text = documentText(url) else { return (nil, "Word", "couldn't read the document") }
            return (textToPDF(text), "Word", nil)
            #endif
        case "pages":
            return (pagesToPDF(url), "Pages", nil)
        case "png", "jpg", "jpeg", "heic", "gif", "tif", "tiff":
            return (imageToPDF(url), "Image", nil)
        default:
            return (nil, ext.uppercased(), "a .\(ext) file")
        }
    }

    /// Text in any of the usual encodings.
    static func readText(_ url: URL) -> String? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        for enc in [String.Encoding.utf8, .utf16, .windowsCP1252, .macOSRoman] {
            if let s = String(data: d, encoding: enc) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        }
        return nil
    }

    /// .pages: the preview Pages embeds (a PDF if there is one, else its preview image). A .pages document is a zip
    /// file, or a folder package.
    static func pagesToPDF(_ url: URL) -> Data? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            for p in ["QuickLook/Preview.pdf", "preview.pdf"] {
                if let d = try? Data(contentsOf: url.appendingPathComponent(p)) { return d }
            }
            for p in ["preview.jpg", "QuickLook/Thumbnail.jpg", "preview-web.jpg"] {
                if let d = try? Data(contentsOf: url.appendingPathComponent(p)) { return imageToPDF(d) }
            }
            return nil
        }
        guard let z = try? ZipArchive(url: url) else { return nil }
        for p in ["QuickLook/Preview.pdf", "preview.pdf"] {
            if let e = z.entry(p), let d = try? z.contents(of: e) { return d }
        }
        for p in ["preview.jpg", "QuickLook/Thumbnail.jpg", "preview-web.jpg"] {
            if let e = z.entry(p), let d = try? z.contents(of: e) { return imageToPDF(d) }
        }
        return nil
    }

    static func imageToPDF(_ url: URL) -> Data? {
        (try? Data(contentsOf: url)).flatMap(imageToPDF)
    }

    static func imageToPDF(_ data: Data) -> Data? {
        #if os(macOS)
        guard let image = NSImage(data: data), let page = PDFPage(image: image) else { return nil }
        #else
        guard let image = UIImage(data: data), let page = PDFPage(image: image) else { return nil }
        #endif
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        return doc.dataRepresentation()
    }

    // MARK: Word and RTF

    #if os(macOS)
    /// Word / RTF / text → paginated US Letter PDF, with the document's own fonts.
    @MainActor
    static func documentToPDF(_ url: URL) -> Data? {
        var opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        switch url.pathExtension.lowercased() {
        case "docx": opts[.documentType] = NSAttributedString.DocumentType.officeOpenXML
        case "doc": opts[.documentType] = NSAttributedString.DocumentType.docFormat
        case "rtf": opts[.documentType] = NSAttributedString.DocumentType.rtf
        case "rtfd": opts[.documentType] = NSAttributedString.DocumentType.rtfd
        default: opts[.documentType] = NSAttributedString.DocumentType.plain
        }
        guard let text = try? NSAttributedString(url: url, options: opts, documentAttributes: nil) else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: out) }
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 612, height: 792)
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        view.textStorage?.setAttributedString(text)
        view.isVerticallyResizable = true
        view.sizeToFit()
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run() else { return nil }
        return try? Data(contentsOf: out)
    }

    /// The text of a Word / RTF document (fonts dropped: charts are set in a fixed-width font afterwards).
    static func documentText(_ url: URL) -> String? {
        var opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
        switch url.pathExtension.lowercased() {
        case "docx": opts[.documentType] = NSAttributedString.DocumentType.officeOpenXML
        case "doc": opts[.documentType] = NSAttributedString.DocumentType.docFormat
        case "rtf": opts[.documentType] = NSAttributedString.DocumentType.rtf
        case "rtfd": opts[.documentType] = NSAttributedString.DocumentType.rtfd
        default: return readText(url)
        }
        return (try? NSAttributedString(url: url, options: opts, documentAttributes: nil))?.string
    }
    #else
    /// The text of a .docx (its paragraphs, tabs and line breaks) or an RTF. Fonts are dropped: charts are set in
    /// a fixed-width font afterwards so chords stay over their syllables.
    static func documentText(_ url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "docx":
            guard let z = try? ZipArchive(url: url), let e = z.entry("word/document.xml"),
                  let xml = try? z.contents(of: e) else { return nil }
            let reader = DocxText()
            let parser = XMLParser(data: xml)
            parser.delegate = reader
            return parser.parse() ? reader.text : nil
        case "rtf", "rtfd":
            let type: NSAttributedString.DocumentType = url.pathExtension.lowercased() == "rtfd" ? .rtfd : .rtf
            return (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil))?.string
        default:
            return readText(url)
        }
    }

    /// Text → paginated US Letter PDF in a fixed-width font.
    @MainActor
    static func textToPDF(_ text: String) -> Data? {
        let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let formatter = UISimpleTextPrintFormatter(attributedText: attributed)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        renderer.setValue(paper, forKey: "paperRect")
        renderer.setValue(paper.insetBy(dx: 36, dy: 36), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: max(1, renderer.numberOfPages)))
        for i in 0..<max(1, renderer.numberOfPages) {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }
    #endif
}

#if !os(macOS)
/// Collects a .docx's text: w:t runs, w:tab, w:br and a line per paragraph.
private final class DocxText: NSObject, XMLParserDelegate {
    var text = ""
    private var inText = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch name {
        case "w:t": inText = true
        case "w:tab": text += "\t"
        case "w:br", "w:cr": text += "\n"
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "w:t" { inText = false }
        if name == "w:p" { text += "\n" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { text += string }
    }
}
#endif
