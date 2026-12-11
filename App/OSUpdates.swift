import SwiftUI
#if os(iOS)
import UIKit
#endif

/// "Is it safe to update iPadOS?": which system versions StageCharts has been checked on (compat.json, shipped with
/// the app and read again each day from the public GitHub repo, so advice can change without a new release).
struct CompatFile: Codable, Equatable {
    struct System: Codable, Equatable, Identifiable {
        var os: String              // "iOS" (iPhone and iPad) or "macOS"
        var version: String         // "26", "26.6.1"
        var status: String          // ok, issue, untested
        var note: String?
        var id: String { os + version }
    }
    struct Notice: Codable, Equatable, Identifiable {
        var id: String
        var os: String?
        var text: String
    }
    var updated: String
    var systems: [System]
    var notices: [Notice] = []
}

enum CompatStatus: Equatable {
    case ok(String?), issue(String?), untested

    var title: String {
        switch self {
        case .ok: return "Checked with StageCharts"
        case .issue: return "Known problem"
        case .untested: return "Not checked yet"
        }
    }
}

@MainActor
final class OSUpdates: ObservableObject {
    static let shared = OSUpdates()
    static let remote = URL(string: "https://raw.githubusercontent.com/bradleylinger/stagecharts/main/App/Resources/compat.json")!

    @Published private(set) var file: CompatFile?
    @Published private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: "compatChecked") as? Date
    /// Messages dismissed (by id).
    @Published private var dismissed: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "compatDismissed") ?? [])

    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("compat.json")
    }

    init() {
        let bundled = Bundle.main.url(forResource: "compat", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(CompatFile.self, from: $0) }
        let cached = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(CompatFile.self, from: $0) }
        file = [bundled, cached].compactMap { $0 }.max { $0.updated < $1.updated }
    }

    // MARK: This device

    /// "iOS" or "macOS" (iPadOS has the same versions as iOS).
    nonisolated static var osKey: String {
        #if os(macOS)
        return "macOS"
        #else
        return "iOS"
        #endif
    }

    /// The name people know: iPadOS, iOS or macOS.
    static var osName: String {
        #if os(macOS)
        return "macOS"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #endif
    }

    /// The Settings page's name.
    nonisolated static var settingsTitle: String {
        #if os(macOS)
        return "macOS updates"
        #else
        return "iPadOS updates"
        #endif
    }

    nonisolated static var currentVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.patchVersion > 0 ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)" : "\(v.majorVersion).\(v.minorVersion)"
    }

    /// What's known about a version: the most specific entry that covers it ("26" covers 26.6.1).
    func status(of version: String) -> CompatStatus {
        let parts = Self.parts(version)
        let match = (file?.systems ?? [])
            .filter { $0.os == Self.osKey && Self.covers(Self.parts($0.version), parts) }
            .max { Self.parts($0.version).count < Self.parts($1.version).count }
        guard let match else { return .untested }
        switch match.status {
        case "ok": return .ok(match.note)
        case "issue": return .issue(match.note)
        default: return .untested
        }
    }

    var current: CompatStatus { status(of: Self.currentVersion) }

    /// Entries for later versions than this device has (to answer "should I update?").
    var newer: [CompatFile.System] {
        let mine = Self.parts(Self.currentVersion)
        return (file?.systems ?? []).filter { $0.os == Self.osKey && Self.isNewer(Self.parts($0.version), than: mine) }
            .sorted { Self.isNewer(Self.parts($1.version), than: Self.parts($0.version)) }
    }

    nonisolated static func parts(_ v: String) -> [Int] { v.split(separator: ".").compactMap { Int($0) } }
    nonisolated static func covers(_ prefix: [Int], _ v: [Int]) -> Bool { !prefix.isEmpty && prefix.count <= v.count && Array(v.prefix(prefix.count)) == prefix }
    /// True when `a` is a later version than `b` (an entry "27" is later than 26.6.1, but not than 27.1).
    nonisolated static func isNewer(_ a: [Int], than b: [Int]) -> Bool {
        for i in 0..<a.count {
            let y = i < b.count ? b[i] : 0
            if a[i] != y { return a[i] > y }
        }
        return false
    }

    // MARK: The notice

    /// A message to show once: a known problem with this system or a later one, a notice from the file, or (once per
    /// system version) that this version hasn't been checked yet.
    var message: (id: String, text: String)? {
        let name = Self.osName, v = Self.currentVersion
        if case .issue(let note) = current {
            let id = "issue-\(v)-\(note ?? "")"
            if !dismissed.contains(id) { return (id, "\(name) \(v) has a known problem with StageCharts: \(note ?? "see Settings → \(Self.settingsTitle)").") }
        }
        for e in newer where e.status == "issue" {
            let id = "hold-\(e.version)-\(e.note ?? "")"
            if !dismissed.contains(id) { return (id, "Hold off updating to \(name) \(e.version): \(e.note ?? "it has a known problem with StageCharts").") }
        }
        for n in file?.notices ?? [] where (n.os == nil || n.os == Self.osKey) && !dismissed.contains("notice-" + n.id) {
            return ("notice-" + n.id, n.text)
        }
        if case .untested = current {
            let id = "untested-\(v)"
            if !dismissed.contains(id) {
                return (id, "StageCharts hasn't been checked on \(name) \(v) yet. If anything misbehaves, see Settings → \(Self.settingsTitle).")
            }
        }
        return nil
    }

    func dismiss(_ id: String) {
        dismissed.insert(id)
        UserDefaults.standard.set(Array(dismissed), forKey: "compatDismissed")
    }

    // MARK: Checking

    /// Reads the latest compat.json once a day (or now, when asked).
    func refresh(force: Bool = false) async {
        if !force, let last = lastChecked, Date().timeIntervalSince(last) < 20 * 3600 { return }
        var req = URLRequest(url: Self.remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("StageCharts", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let fresh = try? JSONDecoder().decode(CompatFile.self, from: data) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        if fresh.updated >= (file?.updated ?? "") { file = fresh }
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: "compatChecked")
    }
}

/// A strip at the top of the screen with the update notice (until it's dismissed).
struct OSUpdateBanner: View {
    @ObservedObject private var updates = OSUpdates.shared

    var body: some View {
        if let m = updates.message {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(.blue)
                Text(m.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("OK") { updates.dismiss(m.id) }.buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 4)
            .padding(.horizontal, 20).padding(.top, 6)
            .frame(maxWidth: 640)
        }
    }
}

/// Settings → iPadOS updates (macOS updates on a Mac).
@available(iOS 18, macOS 14, *)
struct OSUpdateSettingsSections: View {
    @ObservedObject private var updates = OSUpdates.shared
    @State private var checking = false

    var body: some View {
        let name = OSUpdates.osName
        Section {
            LabeledContent("This \(deviceWord)", value: "\(name) \(OSUpdates.currentVersion)")
            row(updates.current)
        } header: {
            Text("Now")
        }
        Section {
            if updates.newer.isEmpty {
                Text("No newer \(name) has been checked yet. Until one is, it's safest to wait a week or two after a big update, and not to update right before a service or gig.")
                    .foregroundStyle(.secondary)
            }
            ForEach(updates.newer) { e in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) \(e.version)").font(.headline)
                    row(updates.status(of: e.version))
                }
            }
        } header: {
            Text("Should I update?")
        } footer: {
            Text("StageCharts checks this list each day, so a warning about a new \(name) can reach you before you update.")
        }
        Section {
            #if os(iOS)
            Text("1. Turn off automatic updates during your busy season: Settings app → General → Software Update → Automatic Updates.")
            #else
            Text("1. Turn off automatic updates during your busy season: System Settings → General → Software Update → Automatic updates.")
            #endif
            Text("2. Back up first: Settings → Library & sync → Back up now (your library is backed up each day anyway).")
            Text("3. Update on a quiet day, not right before a service or gig, and open your set once afterwards.")
        } header: {
            Text("Before you update")
        }
        Section {
            if let f = updates.file { LabeledContent("List updated", value: f.updated) }
            if let d = updates.lastChecked { LabeledContent("Last checked", value: d.formatted(date: .abbreviated, time: .shortened)) }
            Button(checking ? "Checking…" : "Check now") {
                checking = true
                Task { await updates.refresh(force: true); checking = false }
            }
            .disabled(checking)
        }
    }

    private var deviceWord: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    @ViewBuilder private func row(_ s: CompatStatus) -> some View {
        switch s {
        case .ok(let note):
            Label(note ?? s.title, systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .issue(let note):
            Label(note ?? s.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .untested:
            Label("Not checked with StageCharts yet. It will probably be fine, but if you rely on it every week, wait until it's checked or until others have tried it.", systemImage: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
    }
}
