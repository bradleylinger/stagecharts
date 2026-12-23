import SwiftUI
import PDFKit
import ChordProKit

// PDF-only songs: a small ChordPro "stub" (title, key, CCLI… plus {x_pdf: file.pdf}) whose original
// document lives in Songs/PDF/. They work in set lists, MIDI, notes and band sync, but can't change key.

extension SongFile {
    /// The original document for PDF-only songs.
    var pdfURL: URL? {
        song.pdfFile.map { url.deletingLastPathComponent().appendingPathComponent("PDF", isDirectory: true).appendingPathComponent($0) }
    }
    /// The document a converted chart was made from, if it was kept.
    var originalURL: URL? {
        song.originalFile.map { url.deletingLastPathComponent().appendingPathComponent("PDF", isDirectory: true).appendingPathComponent($0) }
    }

    /// Where the chart came from, in words (shown under the chart).
    var sourceDescription: String {
        let s = song
        switch s.meta["x_source"] {
        case "ai":
            let kind = s.originalKind.map { $0 == "Image" ? "a photo" : "a \($0) document" } ?? "a document"
            return "Chart: converted with AI from \(kind)"
        case "songselect-pdf": return "Chart: converted from a SongSelect PDF"
        case "chord-chart": return "Chart: converted from a PDF chord chart"
        case "chord-chart-image": return "Chart: read from a PDF's pages on this device (check it against the original)"
        case "onsong-songselect": return "Chart: from OnSong's SongSelect import"
        case "planning-center": return "Chart: from Planning Center"
        default:
            switch s.source {
            case .songSelectChordPro: return "Chart: SongSelect ChordPro"
            case .otherChordPro: return "Chart: ChordPro"
            case .convertedPDF, .onSongSongSelect: return "Chart: converted from a PDF"
            case .pdfDocument: return "Chart: original \(s.documentKind ?? "PDF")"
            }
        }
    }
}

/// Shows a chart's original document (PDF or photo) as-is.
struct OriginalDocumentSheet: View {
    let url: URL
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetNavigation {
            Group {
                if url.pathExtension.lowercased() == "pdf" {
                    PDFKitView(url: url, command: nil)
                } else if let data = SongLibrary.coordinatedData(url), let image = platformImage(data) {
                    ScrollView { image.resizable().scaledToFit().padding() }
                } else {
                    Text("The original file isn't available on this device.").foregroundColor(.secondary).padding()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
            .navigationTitle("Original – \(title)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 700, minHeight: 800)
        #endif
    }

    private func platformImage(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }
}

/// PDFKit view that also follows page / scroll / section commands (MIDI, pedals, band leader).
struct PDFKitView {
    let url: URL
    let command: MIDIController.Command?
    /// Autoscroll: seconds for the whole document, and when to begin (nil: not scrolling).
    var scroll: (seconds: Double, startsAt: Date)? = nil
    var onScrolledToEnd: () -> Void = {}
    /// Page down on the last page (opens the next song, when that's turned on).
    var onPastEnd: (() -> Void)? = nil

    final class Coordinator {
        var lastSeq = -1
        var timer: Timer?
        var lastTick = Date()
        var scroll: (seconds: Double, startsAt: Date)?
        var onEnd: () -> Void = {}
        weak var view: PDFView?

        /// Moves the document down a little each frame while autoscroll is on.
        func update(_ v: PDFView, scroll: (seconds: Double, startsAt: Date)?, onEnd: @escaping () -> Void) {
            view = v
            self.scroll = scroll
            self.onEnd = onEnd
            if scroll == nil { timer?.invalidate(); timer = nil; return }
            guard timer == nil else { return }
            lastTick = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        }

        private func tick() {
            let now = Date(), dt = min(0.1, now.timeIntervalSince(lastTick))
            lastTick = now
            guard let scroll, let v = view, now >= scroll.startsAt else { return }
            #if os(iOS)
            guard let sv = v.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
            let end = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
            guard end > 0 else { onEnd(); return }
            let y = min(end, sv.contentOffset.y + end / max(10, scroll.seconds) * dt)
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
            if y >= end - 0.5 { onEnd() }
            #else
            guard let sv = v.documentView?.enclosingScrollView, let doc = sv.documentView else { return }
            let clip = sv.contentView
            let end = doc.frame.height - clip.bounds.height
            guard end > 0 else { onEnd(); return }
            // Flipped document views count down from the top; others from the bottom.
            let fromTop = doc.isFlipped ? clip.bounds.origin.y : end - clip.bounds.origin.y
            let next = min(end, fromTop + end / max(10, scroll.seconds) * dt)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: doc.isFlipped ? next : end - next))
            sv.reflectScrolledClipView(clip)
            if next >= end - 0.5 { onEnd() }
            #endif
        }

        deinit { timer?.invalidate() }
    }
    /// Starts past the command already showing, so a PDF opens on its first page instead of replaying the last turn.
    func makeCoordinator() -> Coordinator { let c = Coordinator(); c.lastSeq = command?.seq ?? -1; return c }

    private func configure(_ v: PDFView) {
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        if v.document?.documentURL != url {
            // Cloud folders may not have the file locally yet: a coordinated read downloads it.
            v.document = PDFDocument(url: url) ?? SongLibrary.coordinatedData(url).flatMap { PDFDocument(data: $0) }
        }
    }

    private func apply(_ v: PDFView, _ c: Coordinator) {
        guard let command, command.seq != c.lastSeq, let doc = v.document, doc.pageCount > 0 else { return }
        c.lastSeq = command.seq
        func go(_ i: Int) { if let p = doc.page(at: max(0, min(doc.pageCount - 1, i))) { v.go(to: p) } }
        let current = v.currentPage.map { doc.index(for: $0) } ?? 0
        switch command.action {
        case .pageDown, .nextSection:
            if current >= doc.pageCount - 1, let onPastEnd { onPastEnd(); return }
            go(current + 1)
        case .pageUp, .previousSection: go(current - 1)
        case .scrollTo(let f): go(Int((Double(doc.pageCount - 1) * f).rounded()))
        case .goToSection(let n): go(n - 1)
        default: break
        }
    }
}

#if os(iOS)
extension PDFKitView: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView { let v = PDFView(); configure(v); return v }
    func updateUIView(_ v: PDFView, context: Context) {
        configure(v); apply(v, context.coordinator)
        context.coordinator.update(v, scroll: scroll, onEnd: onScrolledToEnd)
    }
}
#else
extension PDFKitView: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView { let v = PDFView(); configure(v); return v }
    func updateNSView(_ v: PDFView, context: Context) {
        configure(v); apply(v, context.coordinator)
        context.coordinator.update(v, scroll: scroll, onEnd: onScrolledToEnd)
    }
}
#endif

/// Compact title bar shown above a PDF-only song (the PDF has its own header).
struct PDFSongBar: View {
    let file: SongFile
    let key: Key?
    let tempo: Int?
    let capo: Int
    let notes: [SongNote]
    var onTapNote: (SongNote) -> Void = { _ in }
    var onGetFromSongSelect: (() -> Void)? = nil
    var onConvertWithAI: (() -> Void)? = nil
    /// Read the PDF as a chart on this device (no AI).
    var onConvert: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text(file.song.title).font(.headline)
                if let key { Text("Key \(key.description)").font(.subheadline.bold()) }
                if let tempo { Text("\(tempo) BPM").font(.subheadline).foregroundColor(.secondary) }
                if capo > 0 {
                    Text("CAPO \(capo)").font(.caption.bold()).foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
                }
                FormatTag(song: file.song)
                Spacer()
                if let onConvert {
                    Button(action: onConvert) { Label("Convert to a chart", systemImage: "music.note.list") }
                        .font(.caption)
                        .help("Read this PDF as a chart you can transpose, on this device")
                }
                if let onConvertWithAI {
                    Button(action: onConvertWithAI) { Label("Convert with AI", systemImage: "sparkles") }
                        .font(.caption)
                        .help("Have AI turn this document into a transposable chart")
                }
                if let onGetFromSongSelect, file.song.ccli != nil {
                    Button(action: onGetFromSongSelect) { Label("Get transposable version from SongSelect", systemImage: "arrow.up.circle") }
                        .font(.caption)
                } else {
                    Text("Original document – key can't be changed").font(.caption).foregroundColor(.secondary)
                }
            }
            if !notes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(notes) { n in StickyNoteView(note: n, size: 15) { onTapNote(n) } }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
