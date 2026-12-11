import UIKit
import UniformTypeIdentifiers

/// "Add to StageCharts" in the share sheet: keeps the shared charts (PDFs, Word, Pages, photos, text, ChordPro) for
/// StageCharts, which brings them into the library the next time it opens.
final class ActionViewController: UIViewController {
    private let titleLabel = UILabel()
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let done = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        titleLabel.text = "Add to StageCharts"
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        status.text = "Getting the chart…"
        status.numberOfLines = 0
        status.textAlignment = .center
        status.font = .preferredFont(forTextStyle: .body)
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        done.isHidden = true
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [titleLabel, spinner, status, done])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])
        preferredContentSize = CGSize(width: 420, height: 260)
        Task { await collect() }
    }

    @objc private func finish() { extensionContext?.completeRequest(returningItems: nil) }

    private func collect() async {
        var added: [String] = [], skipped: [String] = []
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        for item in items {
            for p in item.attachments ?? [] {
                do {
                    if let name = try await save(p, title: item.attributedContentText?.string) { added.append(name) }
                    else { skipped.append(p.suggestedName ?? "a link") }
                } catch {
                    skipped.append(p.suggestedName ?? "an item")
                }
            }
        }
        spinner.stopAnimating()
        done.isHidden = false
        if added.isEmpty {
            status.text = "There was no chart to add. Share a PDF, a Word or Pages document, a photo, or a chart's text."
        } else {
            let list = added.map { "“\($0)”" }.joined(separator: ", ")
            status.text = "\(list) will be in your StageCharts library the next time you open StageCharts."
                + (skipped.isEmpty ? "" : "\n\nNot added: \(skipped.joined(separator: ", ")).")
        }
    }

    /// Saves one shared thing for StageCharts; returns its name, or nil when it isn't a chart (a web link).
    private func save(_ p: NSItemProvider, title: String?) async throws -> String? {
        // A file: the most specific type it offers that's a document (PDF, Word, Pages, image, text, ChordPro).
        let fileTypes = p.registeredTypeIdentifiers.compactMap(UTType.init)
            .filter { $0.conforms(to: .data) && !$0.conforms(to: .url) }
        if let type = fileTypes.first(where: { $0.conforms(to: .pdf) }) ?? fileTypes.first(where: { !$0.conforms(to: .plainText) }) ?? fileTypes.first,
           type != .plainText || p.suggestedName != nil {
            let name = Self.name(p.suggestedName, type: type)
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    // The file only exists until this returns: copy it now.
                    if let url { c.resume(with: Result { try SharedInbox.add(url, name: name); () }) }
                    else { c.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                }
            }
            return (name as NSString).deletingPathExtension
        }
        // Text (a chart copied from a web page or a notes app).
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let item = try await p.loadItem(forTypeIdentifier: UTType.plainText.identifier)
            let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                ?? (item as? URL).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let first = title ?? text.split(separator: "\n").first.map(String.init) ?? "Shared chart"
            let name = SharedInbox.clean(String(first.prefix(60))) + ".txt"
            try SharedInbox.add(Data(text.utf8), name: name)
            return (name as NSString).deletingPathExtension
        }
        return nil
    }

    private static func name(_ suggested: String?, type: UTType) -> String {
        let base = SharedInbox.clean(suggested ?? "Shared chart")
        let ext = type.preferredFilenameExtension ?? "dat"
        return (base as NSString).pathExtension.isEmpty ? base + "." + ext : base
    }
}
