import SwiftUI

/// The in-app help (Resources/Help.md): articles found by searching, and answers from Claude that use only them.
struct HelpArticle: Identifiable, Hashable {
    var title: String
    var keywords: [String]
    var body: String
    var id: String { title }
}

enum HelpLibrary {
    static let articles: [HelpArticle] = {
        guard let url = Bundle.main.url(forResource: "Help", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text)
    }()

    /// "## Title" / "Keywords: a, b" / body … for each article.
    static func parse(_ text: String) -> [HelpArticle] {
        var out: [HelpArticle] = []
        var title: String?, keywords: [String] = [], body: [String] = []
        func flush() {
            if let t = title {
                out.append(HelpArticle(title: t, keywords: keywords,
                                       body: body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            title = nil; keywords = []; body = []
        }
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("## ") { flush(); title = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            else if title != nil, body.isEmpty, line.lowercased().hasPrefix("keywords:") {
                keywords = line.dropFirst(9).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if title != nil { body.append(line) }
        }
        flush()
        return out
    }

    /// Articles for a question or search, best first.
    static func search(_ query: String, in articles: [HelpArticle] = articles) -> [HelpArticle] {
        let stop: Set<String> = ["how", "do", "i", "a", "an", "the", "to", "my", "can", "is", "it", "in", "on", "of", "for",
                                 "and", "or", "with", "what", "why", "when", "does", "you", "me", "get", "make", "use"]
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { !stop.contains($0) }
            .map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
        guard !words.isEmpty else { return [] }
        let scored = articles.map { a -> (HelpArticle, Int) in
            let title = a.title.lowercased(), keys = a.keywords.joined(separator: " "), body = a.body.lowercased()
            var score = 0
            for w in words {
                if title.contains(w) { score += 6 }
                if keys.contains(w) { score += 4 }
                score += min(3, body.components(separatedBy: w).count - 1)
            }
            return (a, score)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    /// Every article, as Claude reads them.
    static var corpus: String {
        articles.map { "## \($0.title)\n\($0.body)" }.joined(separator: "\n\n")
    }

    static func ask(_ question: String) async throws -> String {
        #if os(macOS)
        let device = "a Mac"
        #else
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "an iPad" : "an iPhone"
        #endif
        let system = """
        You answer questions about Cues, an app for chord charts, set lists and running a band's gear, using only \
        the Cues help articles below. Use the exact names of screens, buttons and settings from the articles. \
        Answer briefly: a sentence or two, or a few numbered steps. If the articles don't cover the question, say you \
        don't know and name the closest article; never guess at features or settings. Plain text with numbered steps; \
        no headings. Finish with a line "See: " and the titles of the articles you used.

        \(corpus)
        """
        return try await Claude.ask(system: system,
                                    content: [["type": "text", "text": "I'm using Cues on \(device). \(question)"]],
                                    effort: "low", maxTokens: 1500, model: "claude-sonnet-5-5", cacheSystem: true)
    }
}

/// Settings → Help & questions.
@available(iOS 18, macOS 14, *)
struct HelpSections: View {
    @State private var query = ""
    @State private var reading: HelpArticle?
    @State private var answer: String?
    @State private var asking = false
    @State private var problem: String?

    private var results: [HelpArticle] { query.trimmingCharacters(in: .whitespaces).isEmpty ? HelpLibrary.articles : HelpLibrary.search(query) }

    var body: some View {
        Section {
            TextField("Ask a question or search, e.g. “turn pages with a pedal”", text: $query)
                .onSubmit { if AIKey.isSet && query.count > 12 { ask() } }
            if AIKey.isSet {
                Button(asking ? "Asking…" : "Ask AI", systemImage: "sparkles") { ask() }
                    .disabled(asking || query.trimmingCharacters(in: .whitespaces).count < 4)
            }
            if let answer {
                Text(HelpLibrary.markdown(answer)).textSelection(.enabled)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        } header: {
            Text("Help")
        } footer: {
            Text(AIKey.isSet
                 ? "Ask AI answers from these help articles only, using your AI API key (each question uses a little of your API credit)."
                 : "Searching works on its own. With an AI API key (Settings → AI), Ask AI answers in your own words from these articles.")
        }
        Section {
            Text("Something not working, or an idea? Settings → Feedback sends it to us.").font(.callout).foregroundStyle(.secondary)
        }
        Section(query.isEmpty ? "All articles" : "Articles") {
            if results.isEmpty { Text("Nothing found. Try other words.").foregroundStyle(.secondary) }
            ForEach(results) { a in
                Button { reading = a } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.title).foregroundStyle(.primary)
                        Text(Self.snippet(a.body)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .sheet(item: $reading) { a in HelpArticleSheet(article: a) }
        AboutSection()
    }

    private static func snippet(_ body: String) -> String {
        let plain = body.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "\n", with: " ")
        return plain.count > 110 ? plain.prefix(110) + "…" : plain
    }

    private func ask() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        asking = true; problem = nil
        Task {
            do { answer = try await HelpLibrary.ask(q) } catch { problem = error.localizedDescription }
            asking = false
        }
    }

}

struct HelpArticleSheet: View {
    let article: HelpArticle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(HelpLibrary.markdown(article.body))
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(article.title)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }
}


/// Settings → Help, at the end: the version and third-party notices.
struct AboutSection: View {
    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        Section {
            LabeledContent("Version", value: version)
            VStack(alignment: .leading, spacing: 6) {
                Text("Cues is free software under the GNU General Public License, version 2 or later.")
                Text("Ableton Link: Copyright Ableton AG, GPL-2.0-or-later (Mac); LinkKit, licensed by Ableton (iPhone and iPad).")
                Text("NDI® video uses the NDI® SDK, Copyright Vizrt NDI AB. NDI® is a registered trademark of Vizrt NDI AB.")
                HStack(spacing: 12) {
                    Link("ndi.video", destination: NDI.homeURL)
                    Link("Licence and terms", destination: URL(string: "https://github.com/bradleylinger/stagecharts/blob/main/EULA.md")!)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } header: {
            Text("About Cues")
        }
    }
}
