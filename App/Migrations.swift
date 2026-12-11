import SwiftUI
import UniformTypeIdentifiers

// MARK: - Moving from another app

/// Another app's library StageCharts can bring in (OnSong first). Each source knows how that app exports its
/// library and turns the export into songs, settings and set lists here. Add a source by conforming to this and
/// listing it in `Migrations.all`; the sheet, menus and progress are shared.
@MainActor
protocol MigrationSource {
    /// Stable id ("onsong").
    var id: String { get }
    /// The app's name, as its users know it.
    var name: String { get }
    var icon: String { get }
    /// What to pick: "your OnSong backup (a .backup file)".
    var fileDescription: String { get }
    /// How to make that file in the other app, one step per line.
    var exportSteps: [String] { get }
    /// What comes across, and what doesn't.
    var comesAcross: [String] { get }
    var staysBehind: [String] { get }
    /// Whether `url` looks like this app's export (so a file opened from anywhere finds its migration).
    func accepts(_ url: URL) -> Bool
    /// Brings the export into `library`. Reports progress as it goes; never changes the other app.
    func run(_ url: URL, into library: SongLibrary, progress: @escaping @MainActor (MigrationProgress) -> Void) async throws -> MigrationReport
}

enum Migrations {
    @MainActor static let all: [any MigrationSource] = [OnSongMigration()]

    @MainActor static func source(_ id: String) -> (any MigrationSource)? { all.first { $0.id == id } }

    /// The migration a file belongs to, if any.
    @MainActor static func source(for url: URL) -> (any MigrationSource)? { all.first { $0.accepts(url) } }
}

struct MigrationProgress: Equatable {
    var step: String
    var done = 0
    var total = 0
}

/// What a migration did, for the person to read: a headline and groups of songs (converted, kept as documents,
/// skipped…).
struct MigrationReport: Equatable {
    struct Group: Identifiable, Equatable {
        enum Tone { case done, note, problem }
        var id: String { title }
        var title: String
        var detail: String? = nil
        var items: [String] = []
        var tone: Tone = .done
    }
    var headline: String
    var groups: [Group] = []

    var text: String {
        ([headline] + groups.map { g in
            ([g.title] + (g.detail.map { [$0] } ?? []) + g.items.map { "• " + $0 }).joined(separator: "\n")
        }).joined(separator: "\n\n")
    }
}

/// Asks the app to start a migration (from a menu, the empty library, or a file opened from elsewhere).
struct MigrationRequest: Identifiable {
    let id = UUID()
    var source: String
    /// A file already chosen (opened in StageCharts, or picked in Import songs).
    var file: URL? = nil
}

// MARK: - Sheet

/// Move from another app: how to export there, what comes across, choose the file, progress, then what happened.
@available(iOS 17, macOS 14, *)
struct MigrationSheet: View {
    let request: MigrationRequest
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable { case intro, running(MigrationProgress), done(MigrationReport), failed(String) }
    @State private var phase = Phase.intro
    @State private var picking = false

    private var source: (any MigrationSource)? { Migrations.source(request.source) }

    var body: some View {
        NavigationStack {
            Group {
                if let source {
                    switch phase {
                    case .intro: intro(source)
                    case .running(let p): running(p)
                    case .done(let r): done(r)
                    case .failed(let why): failed(why, source)
                    }
                } else {
                    ContentUnavailableView("Not available", systemImage: "questionmark.folder")
                }
            }
            .navigationTitle("Move from \(source?.name ?? "another app")")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                switch phase {
                case .running: ToolbarItem(placement: .cancellationAction) { EmptyView() }
                case .done: ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                default: ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(isRunning)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { start(url) }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 560)
        #endif
        #if DEBUG
        .onAppear {     // testing: -migrateFile <path> starts with that file
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-migrateFile"), i + 1 < a.count, phase == .intro { start(URL(fileURLWithPath: a[i + 1])) }
        }
        #endif
    }

    private var isRunning: Bool { if case .running = phase { return true }; return false }

    private func intro(_ s: any MigrationSource) -> some View {
        Form {
            Section {
                ForEach(Array(s.exportSteps.enumerated()), id: \.offset) { i, step in
                    Label { Text(step) } icon: {
                        Text("\(i + 1)").font(.callout.monospacedDigit().weight(.semibold))
                            .frame(width: 24, height: 24).background(Circle().fill(Color.accentColor.opacity(0.15)))
                    }
                }
            } header: {
                Text("In \(s.name)")
            }
            Section("Comes across") {
                ForEach(s.comesAcross, id: \.self) { Label($0, systemImage: "checkmark.circle").foregroundStyle(.primary) }
            }
            if !s.staysBehind.isEmpty {
                Section("Doesn't come across") {
                    ForEach(s.staysBehind, id: \.self) { Label($0, systemImage: "minus.circle").foregroundStyle(.secondary) }
                }
            }
            Section {
                if let file = request.file {
                    Button("Bring in “\(file.lastPathComponent)”", systemImage: "square.and.arrow.down") { start(file) }
                    Button("Choose a different file…") { picking = true }
                } else {
                    Button("Choose \(s.fileDescription)…", systemImage: "square.and.arrow.down") { picking = true }
                }
            } footer: {
                Text("\(s.name) isn't changed. Songs already brought in from this backup, or already in your library with the same CCLI number, are skipped, so you can run it again after adding songs in \(s.name).")
            }
        }
        .formStyle(.grouped)
    }

    private func running(_ p: MigrationProgress) -> some View {
        VStack(spacing: 16) {
            Spacer()
            if p.total > 0 {
                ProgressView(value: Double(p.done), total: Double(p.total)) {
                    Text(p.step).lineLimit(2)
                } currentValueLabel: {
                    Text("\(p.done) of \(p.total)")
                }
            } else {
                ProgressView(p.step)
            }
            Text("Keep StageCharts open until this finishes.").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(32)
        .frame(maxWidth: 520)
    }

    private func done(_ r: MigrationReport) -> some View {
        Form {
            Section {
                Label(r.headline, systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.headline)
            }
            // What needs attention first; long lists of what went fine are folded away.
            ForEach(r.groups.sorted { rank($0.tone) < rank($1.tone) }) { g in
                Section {
                    if g.items.isEmpty, let d = g.detail { Text(d).foregroundStyle(.secondary) }
                    if g.tone == .problem || g.items.count <= 6 {
                        ForEach(Array(g.items.enumerated()), id: \.offset) { Text($0.element) }
                    } else if !g.items.isEmpty {
                        DisclosureGroup("Show all \(g.items.count)") {
                            ForEach(Array(g.items.enumerated()), id: \.offset) { Text($0.element) }
                        }
                    }
                } header: {
                    Label(g.title, systemImage: g.tone == .done ? "checkmark.circle" : g.tone == .note ? "info.circle" : "exclamationmark.triangle")
                        .foregroundStyle(g.tone == .problem ? Color.orange : Color.secondary)
                } footer: {
                    if !g.items.isEmpty, let d = g.detail { Text(d) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func rank(_ t: MigrationReport.Group.Tone) -> Int {
        switch t { case .problem: return 0; case .note: return 2; case .done: return 1 }
    }

    private func failed(_ why: String, _ s: any MigrationSource) -> some View {
        Form {
            Section {
                Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } footer: {
                Text("Nothing was added. Check that it's \(s.fileDescription), then try again.")
            }
            Section { Button("Choose a file…") { picking = true } }
        }
        .formStyle(.grouped)
    }

    private func start(_ url: URL) {
        guard let source else { return }
        phase = .running(MigrationProgress(step: "Opening \(url.lastPathComponent)…"))
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                // Whatever it brings in, the library as it was is a backup away.
                LibraryBackups.shared.backUpNow(reason: "Before moving from \(source.name)")
                let report = try await source.run(url, into: library) { p in phase = .running(p) }
                phase = .done(report)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-migrateFile") {      // testing: the report, for reading
                    let out = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("migration-report.txt")
                    try? report.text.write(to: out, atomically: true, encoding: .utf8)
                }
                #endif
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
