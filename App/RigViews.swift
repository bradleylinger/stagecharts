import SwiftUI
import UniformTypeIdentifiers
import StageMIDI

// MARK: - When a song opens

/// Settings → When a song opens: every rule in the rig, in order.
@available(iOS 18, macOS 14, *)
struct SongRulesSection: View {
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    /// Only this device's rules (on a device page); nil = all.
    var device: DeviceKind? = nil
    @State private var editing: SongRule?

    private var shown: [SongRule] {
        rig.profile.rules.filter { device == nil || $0.device == device?.rawValue }
    }

    var body: some View {
        Section {
            if shown.isEmpty {
                Text(device == nil ? "Nothing is sent when a song opens." : "No rules for this device.")
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { r in
                if let b = rig.binding(for: r.id) {
                    HStack {
                        Toggle(isOn: b.enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.name)
                                Text(detail(r)).font(.caption).foregroundStyle(rig.isLive(r) ? Color.secondary : Color.orange)
                            }
                        }
                        Button("Edit") { editing = r }.buttonStyle(.borderless)
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(r) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Delete this rule")
                    }
                    .contextMenu {
                        Button("Send now", systemImage: "paperplane") { rig.run(r, midi: midi) }
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(r) }
                    }
                }
            }
            .onDelete { idx in for i in idx { delete(shown[i]) } }
            .onMove(perform: device == nil ? { from, to in rig.profile.rules.move(fromOffsets: from, toOffset: to) } : nil)
            addMenu
        } header: {
            Text(device == nil ? "Rules" : "When a song opens")
        } footer: {
            Text(device == nil
                 ? "When a song in the loaded set opens, StageCharts sends these, in order, about 0.3 s later (so flicking past songs sends nothing). A rule sends nothing when the song has no value for it, e.g. no snapshot. Right-click (or touch and hold) a rule to send it now for the song that's open; the bin deletes it."
                 : "Also listed, with every other rule, under General → When a song opens.")
        }
        .sheet(item: $editing) { r in
            if let b = rig.binding(for: r.id) { SongRuleEditor(rule: b, onDelete: { delete(r) }) }
        }
    }

    private func detail(_ r: SongRule) -> String {
        var s = r.summary
        if let o = r.output { s += " → \(o)" }
        if let k = r.device.flatMap(DeviceKind.init(rawValue:)), !rig.contains(k) { s += " · \(k.title) not added, so not sent" }
        return s
    }

    private func delete(_ r: SongRule) { rig.profile.rules.removeAll { $0.id == r.id } }

    private var addMenu: some View {
        Menu {
            let kinds = device.map { [$0] } ?? rig.kinds
            ForEach(kinds) { k in
                Section(k.title) {
                    ForEach(rig.profile.defaultRules(for: k).filter { t in !rig.profile.rules.contains { $0.sameKind(as: t) } }) { t in
                        Button(t.name) { add(t) }
                    }
                }
            }
            if device == nil {
                Section("Any MIDI device") {
                    Button("Program Change = set position") { add(SongRuleTemplates.programChange()) }
                    Button("A CC per song (song 1 = first CC)") {
                        add(SongRule(name: "Open song n", action: .controlChangePerSong(first: 101, value: 127)))
                    }
                    Button("A fixed CC") { add(SongRuleTemplates.customCC()) }
                }
            }
        } label: {
            Label("Add a rule…", systemImage: "plus.circle")
        }
    }

    private func add(_ r: SongRule) {
        var r = r
        r.id = UUID()
        rig.profile.rules.append(r)
        editing = r
    }
}

/// Edits one rule.
@available(iOS 18, macOS 14, *)
struct SongRuleEditor: View {
    @Binding var rule: SongRule
    var onDelete: (() -> Void)? = nil
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @Environment(\.dismiss) private var dismiss

    enum Kind: String, CaseIterable, Identifiable {
        case ccFixed, ccSnapshot, ccPosition, ccPerSong, pcPosition, pcFixed, guitarEQ, labels
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ccFixed: return "CC with a fixed value"
            case .ccSnapshot: return "CC = the song's Helix snapshot"
            case .ccPosition: return "CC = the song's set position"
            case .ccPerSong: return "A CC per song (song 1 = first CC)"
            case .pcPosition: return "Program Change = set position"
            case .pcFixed: return "Program Change, fixed number"
            case .guitarEQ: return "Guitar EQ (level, low, high)"
            case .labels: return "Morningstar switch names"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding(get: {
            switch rule.action {
            case .controlChange(_, .fixed): return .ccFixed
            case .controlChange(_, .snapshot): return .ccSnapshot
            case .controlChange(_, .position): return .ccPosition
            case .controlChangePerSong: return .ccPerSong
            case .programChange(.fixed): return .pcFixed
            case .programChange: return .pcPosition
            case .guitarEQ: return .guitarEQ
            case .switchLabels: return .labels
            }
        }, set: { k in
            switch k {
            case .ccFixed: rule.action = .controlChange(number: number, value: .fixed(value))
            case .ccSnapshot: rule.action = .controlChange(number: number, value: .snapshot)
            case .ccPosition: rule.action = .controlChange(number: number, value: .position(offset: 0))
            case .ccPerSong: rule.action = .controlChangePerSong(first: number, value: 127)
            case .pcPosition: rule.action = .programChange(.position(offset: 0))
            case .pcFixed: rule.action = .programChange(.fixed(1))
            case .guitarEQ: rule.action = .guitarEQ(ccs: rig.profile.helix.guitarCCs)
            case .labels: rule.action = .switchLabels
            }
        })
    }

    /// The CC number (first CC for per-song rules).
    private var number: Int {
        switch rule.action {
        case .controlChange(let n, _): return n
        case .controlChangePerSong(let f, _): return f
        default: return 20
        }
    }
    private var value: Int {
        switch rule.action {
        case .controlChange(_, .fixed(let v)): return v
        case .controlChangePerSong(_, let v): return v
        case .programChange(.fixed(let p)): return p
        default: return 127
        }
    }

    private var numberBinding: Binding<Int> {
        Binding(get: { number }, set: { n in
            switch rule.action {
            case .controlChange(_, let v): rule.action = .controlChange(number: n, value: v)
            case .controlChangePerSong(_, let v): rule.action = .controlChangePerSong(first: n, value: v)
            default: break
            }
        })
    }
    private var valueBinding: Binding<Int> {
        Binding(get: { value }, set: { v in
            switch rule.action {
            case .controlChange(let n, .fixed): rule.action = .controlChange(number: n, value: .fixed(v))
            case .controlChangePerSong(let f, _): rule.action = .controlChangePerSong(first: f, value: v)
            case .programChange(.fixed): rule.action = .programChange(.fixed(v))
            default: break
            }
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                aboutSection
                sendSection
                Section {
                    Button("Send now for the open song", systemImage: "paperplane") { rig.run(rule, midi: midi) }
                    if let onDelete {
                        Button("Delete this rule", systemImage: "trash", role: .destructive) { dismiss(); onDelete() }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Rule")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
    }

    private var aboutSection: some View {
        Section {
            TextField("Name", text: $rule.name)
            Toggle("On", isOn: $rule.enabled)
            Picker("Device", selection: $rule.device) {
                Text("None").tag(String?.none)
                ForEach(DeviceKind.allCases) { Text($0.title).tag(String?.some($0.rawValue)) }
            }
        }
    }

    private var sendSection: some View {
        Section {
            Picker("Message", selection: kind) {
                ForEach(Kind.allCases) { Text($0.title).tag($0) }
            }
            numbers
            if kind.wrappedValue != .labels {
                Stepper("Channel: \(rule.channel)", value: $rule.channel, in: 1...16)
                outputPicker
            }
        } header: {
            Text("Send")
        } footer: {
            Text(rule.summary)
        }
    }

    @ViewBuilder private var numbers: some View {
        let k = kind.wrappedValue
        if [.ccFixed, .ccSnapshot, .ccPosition, .ccPerSong].contains(k) {
            Stepper("\(k == .ccPerSong ? "First CC" : "CC"): \(number)", value: numberBinding, in: 0...127)
        }
        if k == .ccFixed || k == .ccPerSong {
            Stepper("Value: \(value)", value: valueBinding, in: 0...127)
        }
        if k == .pcFixed {
            Stepper("Program: \(value)", value: valueBinding, in: 1...128)
        }
        if case .guitarEQ(let ccs) = rule.action {
            Text("CC " + ccs.map(String.init).joined(separator: ", ") + " (from Settings → Helix)")
                .foregroundStyle(.secondary)
        }
    }

    private var outputPicker: some View {
        Picker("To", selection: $rule.output) {
            Text("Network session + StageCharts output").tag(String?.none)
            ForEach(midi.outputs) { o in Text(o.name).tag(String?.some(o.name)) }
            if let o = rule.output, !midi.outputs.contains(where: { $0.name == o }) {
                Text("\(o) (not connected)").tag(String?.some(o))
            }
        }
    }
}

// MARK: - Device pages

/// Settings → Helix: the MIDI numbers StageCharts uses for Helix (sending, and Stadium presets' MIDI CCs).
@available(iOS 18, macOS 14, *)
struct HelixNumbersSection: View {
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        Section {
            Stepper("Channel: \(rig.profile.helix.channel)", value: channel, in: 1...16)
            Stepper("Snapshot CC: \(rig.profile.helix.snapshotCC)", value: snapshotCC, in: 0...127)
            Stepper("Guitar level CC: \(guitar(0).wrappedValue)", value: guitar(0), in: 0...127)
            Stepper("Guitar low CC: \(guitar(1).wrappedValue)", value: guitar(1), in: 0...127)
            Stepper("Guitar high CC: \(guitar(2).wrappedValue)", value: guitar(2), in: 0...127)
            Stepper("Switch 1 CC: \(rig.profile.helix.switchFirstCC) (Switches 1–6 = \(rig.profile.helix.switchFirstCC)–\(rig.profile.helix.switchFirstCC + 5))",
                    value: $rig.profile.helix.switchFirstCC, in: 0...122)
            SongRuleToggle(title: "Recall the song's snapshot when it opens", snapshot: true)
            SongRuleToggle(title: "Send the guitar EQ when a song opens", snapshot: false)
        } header: {
            Text("MIDI")
        } footer: {
            Text("The numbers your Helix is mapped to. Defaults: channel 1, snapshot CC 69 (0 = snapshot 1), guitar EQ CC 14–16 (Knobs 14–16), Switches 1–6 on CC 49–54. Changing a number updates the song-open rules; Stadium presets made with MIDI CCs use these too.")
        }
    }

    private var channel: Binding<Int> {
        Binding(get: { rig.profile.helix.channel }, set: { c in
            var p = rig.profile
            p.helix.channel = c
            for i in p.rules.indices where p.rules[i].device == DeviceKind.helix.rawValue { p.rules[i].channel = c }
            rig.profile = p
        })
    }
    private var snapshotCC: Binding<Int> {
        Binding(get: { rig.profile.helix.snapshotCC }, set: { n in
            var p = rig.profile
            p.helix.snapshotCC = n
            for i in p.rules.indices where p.rules[i].device == DeviceKind.helix.rawValue {
                if case .controlChange(_, .snapshot) = p.rules[i].action { p.rules[i].action = .controlChange(number: n, value: .snapshot) }
            }
            rig.profile = p
        })
    }
    private func guitar(_ i: Int) -> Binding<Int> {
        Binding(get: { rig.profile.helix.guitarCCs.indices.contains(i) ? rig.profile.helix.guitarCCs[i] : 14 + i },
                set: { n in
            var p = rig.profile
            while p.helix.guitarCCs.count < 3 { p.helix.guitarCCs.append(14 + p.helix.guitarCCs.count) }
            p.helix.guitarCCs[i] = n
            for j in p.rules.indices where p.rules[j].device == DeviceKind.helix.rawValue {
                if case .guitarEQ = p.rules[j].action { p.rules[j].action = .guitarEQ(ccs: p.helix.guitarCCs) }
            }
            rig.profile = p
        })
    }
}

/// A toggle for the Helix snapshot or guitar EQ rule (adds the rule if the rig has none).
@available(iOS 18, macOS 14, *)
struct SongRuleToggle: View {
    let title: String
    let snapshot: Bool
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        Toggle(title, isOn: Binding(get: { rig.rule(.helix, snapshot: snapshot)?.enabled ?? false }, set: { on in
            let h = rig.profile.helix
            if let r = rig.rule(.helix, snapshot: snapshot), let b = rig.binding(for: r.id) { b.wrappedValue.enabled = on }
            else if on {
                rig.profile.rules.append(snapshot ? SongRuleTemplates.helixSnapshot(channel: h.channel, cc: h.snapshotCC)
                                                  : SongRuleTemplates.helixGuitar(channel: h.channel, ccs: h.guitarCCs))
            }
        }))
    }
}

/// Settings → Morningstar: which controller and which presets StageCharts names.
@available(iOS 18, macOS 14, *)
struct MorningstarSettingsSection: View {
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        Section {
            Stepper("Model ID: \(rig.profile.morningstar.model)\(rig.profile.morningstar.model == 4 ? " (MC8)" : "")",
                    value: $rig.profile.morningstar.model, in: 0...127)
        } header: {
            Text("Controller")
        } footer: {
            Text("Morningstar's number for your controller in its SysEx API (MC8 = 4; see Morningstar's documentation for others).")
        }
        Section {
            ForEach(0..<6, id: \.self) { i in
                Picker("Helix Switch \(i + 1)", selection: preset(i)) {
                    Text("Not shown").tag("-")
                    ForEach(MC8Link.presetLetters, id: \.self) { Text("Preset \($0)").tag($0) }
                }
            }
        } header: {
            Text("Which presets show the Helix switches")
        } footer: {
            Text("The presets on your controller that carry Helix Switches 1–6. When a song opens, StageCharts names each one after the effect the song's Helix preset put on that switch. Presets not listed here are left alone, so you can keep some for paging, tap tempo or anything else.")
        }
    }

    /// The preset letter for Switch i+1 ("-" = not shown).
    private func preset(_ i: Int) -> Binding<String> {
        Binding(get: {
            let chars = Array(rig.profile.morningstar.switchPresets.uppercased())
            guard i < chars.count, MC8Link.presetLetters.contains(String(chars[i])) else { return "-" }
            return String(chars[i])
        }, set: { letter in
            var chars = Array(rig.profile.morningstar.switchPresets.uppercased()).map(String.init)
            while chars.count < 6 { chars.append("-") }
            chars[i] = letter
            rig.profile.morningstar.switchPresets = chars.prefix(6).joined()
        })
    }
}

/// Settings → Backing tracks.
@available(iOS 18, macOS 14, *)
struct BackingTracksSection: View {
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        Section {
            TextField("App", text: $rig.profile.backingTracks.name)
            Stepper("Channel: \(rig.profile.backingTracks.channel)", value: setting(\.channel), in: 1...16)
            Stepper("Song 1 CC: \(rig.profile.backingTracks.firstCC)", value: setting(\.firstCC), in: 0...127)
        } header: {
            Text(rig.profile.backingTracks.name)
        } footer: {
            Text("When a song in the loaded set opens, StageCharts sends CC \(rig.profile.backingTracks.firstCC) + (position − 1) = 127 on channel \(rig.profile.backingTracks.channel): song 1 → CC \(rig.profile.backingTracks.firstCC), song 2 → CC \(rig.profile.backingTracks.firstCC + 1)… In \(rig.profile.backingTracks.name), map those CCs to setlist items 1, 2, 3… in the same order as the StageCharts set. It goes out over the network session and the “StageCharts” output, unless the rule names another output.")
        }
        SongRulesSection(device: .backingTracks)
    }

    private func setting(_ key: WritableKeyPath<RigProfile.BackingTracks, Int>) -> Binding<Int> {
        Binding(get: { rig.profile.backingTracks[keyPath: key] }, set: { v in
            var p = rig.profile
            p.backingTracks[keyPath: key] = v
            for i in p.rules.indices where p.rules[i].device == DeviceKind.backingTracks.rawValue {
                p.rules[i].channel = p.backingTracks.channel
                if case .controlChangePerSong(_, let val) = p.rules[i].action {
                    p.rules[i].action = .controlChangePerSong(first: p.backingTracks.firstCC, value: val)
                }
            }
            rig.profile = p
        })
    }
}

// MARK: - Rig file

struct RigDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var bundle: RigBundle
    init(bundle: RigBundle) { self.bundle = bundle }
    init(configuration: ReadConfiguration) throws {
        guard let d = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bundle = try JSONDecoder().decode(RigBundle.self, from: d)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try enc.encode(bundle))
    }
}

/// Settings → Advanced → Rig: export, import, start from a template, and whether this device sends.
@available(iOS 18, macOS 14, *)
struct RigSection: View {
    @EnvironmentObject var midi: MIDIController
    @EnvironmentObject var library: SongLibrary
    @ObservedObject private var rig = RigStore.shared
    @State private var exporting = false
    @State private var importing = false
    @State private var template: RigProfile.Template?
    @State private var message: String?

    var body: some View {
        Section {
            Toggle("Send song-open messages from this device", isOn: $rig.sendsHere)
        } footer: {
            Text("Turn off on devices that shouldn't send (e.g. a second iPad following along), so each message goes out once. A band follower never sends.")
        }
        Section {
            Button("Export rig…", systemImage: "square.and.arrow.up") { exporting = true }
            Button("Import rig…", systemImage: "square.and.arrow.down") { importing = true }
            Menu {
                ForEach(RigProfile.Template.allCases) { t in
                    Button(t.title) { template = t }
                }
            } label: {
                Label("Start from a template…", systemImage: "square.grid.2x2")
            }
            Button("What's in your rig?…", systemImage: "checklist") { rig.needsSetup = true }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Rig")
        } footer: {
            Text("Your rig (devices, their numbers and the song-open rules) is saved in the library as rig.json, so every device sharing the library has it. Export saves it with your MIDI control settings, routes and MIDI map in one file: a backup, or a way to set up another Mac or iPad.")
        }
        .fileExporter(isPresented: $exporting, document: RigDocument(bundle: bundle), contentType: .json,
                      defaultFilename: "StageCharts rig") { result in
            if case .failure(let e) = result { message = e.localizedDescription } else { message = "Exported." }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let b = try JSONDecoder().decode(RigBundle.self, from: Data(contentsOf: url))
                rig.profile = b.rig
                if let m = b.mapping { midi.mapping = m }
                if let r = b.routes { midi.routes = r }
                if let map = b.map { try? map.save(to: library.base) }
                message = "Imported \(b.rig.devices.count) device\(b.rig.devices.count == 1 ? "" : "s") and \(b.rig.rules.count) rule\(b.rig.rules.count == 1 ? "" : "s")."
            } catch {
                message = "That file isn't a StageCharts rig (\(error.localizedDescription))."
            }
        }
        .confirmationDialog("Start from “\(template?.title ?? "")”?", isPresented: Binding(get: { template != nil }, set: { if !$0 { template = nil } })) {
            Button("Replace devices and rules") { if let t = template { rig.apply(t); message = "Now using “\(t.title)”." } }
        } message: {
            Text("Your devices and song-open rules are replaced. Export first if you want to keep them. MIDI control, routes and the MIDI map aren't changed.")
        }
    }

    private var bundle: RigBundle {
        RigBundle(rig: rig.profile, mapping: midi.mapping, routes: midi.routes, map: RigMIDIMap.load(from: library.base))
    }
}

// MARK: - First run

@available(iOS 18, macOS 14, *)
struct RigSetupView: View {
    @ObservedObject private var rig = RigStore.shared
    @State private var picked: Set<DeviceKind> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(DeviceKind.allCases) { k in
                        Toggle(isOn: Binding(get: { picked.contains(k) || rig.contains(k) },
                                             set: { on in if on { picked.insert(k) } else { picked.remove(k) } })) {
                            Label {
                                VStack(alignment: .leading) {
                                    Text(k.title)
                                    Text(k.blurb).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: k.icon) }
                        }
                        .disabled(rig.contains(k))
                    }
                } header: {
                    Text("What's in your rig?")
                } footer: {
                    Text("StageCharts works on its own: charts, set lists and page turns need nothing here. Pick what else you play with and its settings appear under Settings → Devices. You can change this any time.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Welcome to StageCharts")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { rig.finishSetup(with: []); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { rig.finishSetup(with: DeviceKind.allCases.filter(picked.contains)); dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 360)
        #endif
    }
}
