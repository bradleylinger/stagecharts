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
    /// Or a device made from a profile.
    var custom: UUID? = nil
    /// Or the video switchers' rules (Rig → Video switchers).
    var switchersOnly = false
    /// Header on the all-rules list (Connections names it by its source).
    var title: String? = nil
    @State private var editing: SongRule?

    private var shown: [SongRule] {
        rig.profile.rules.filter { r in
            if switchersOnly { if case .switcher = r.action { return true }; return false }
            if let custom { return CustomDevice.id(from: r.device) == custom }
            return device == nil || r.device == device?.rawValue
        }
    }
    private var isAll: Bool { device == nil && custom == nil && !switchersOnly }

    var body: some View {
        Section {
            if shown.isEmpty {
                Text(isAll ? "Nothing is sent when a song opens." : "No rules for this device.")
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
            .onMove(perform: isAll ? { from, to in rig.profile.rules.move(fromOffsets: from, toOffset: to) } : nil)
            addMenu
        } header: {
            Text(title ?? (isAll ? "Rules" : "Sent when a song opens"))
        } footer: {
            Text(isAll
                 ? "When a song in the loaded set opens, StageCharts sends these, in order, about 0.3 s later (so flicking past songs sends nothing). Rules set to a section run when the chart goes to that section instead. A rule sends nothing when the song has no value for it, e.g. no snapshot. Right-click (or touch and hold) a rule to send it now for the song that's open; the bin deletes it."
                 : "Also listed with every other device's rules on Rig → When a song opens.")
        }
        .sheet(item: $editing) { r in
            if let b = rig.binding(for: r.id) { SongRuleEditor(rule: b, onDelete: { delete(r) }) }
        }
    }

    private func detail(_ r: SongRule) -> String {
        var s = r.summary
        if let sec = r.section { s = "At “\(sec)”: " + s }
        if case .switcher(let name, _) = r.action, SwitcherStore.shared.switcher(named: name) == nil {
            s += " · no switcher named “\(name)” on this device"
        }
        if let o = r.output { s += " → \(o)" }
        if let k = r.device.flatMap(DeviceKind.init(rawValue:)), !rig.contains(k) { s += " · \(k.title) not added, so not sent" }
        if CustomDevice.id(from: r.device) != nil, rig.customDevice(r.device) == nil { s += " · device removed, so not sent" }
        return s
    }

    private func delete(_ r: SongRule) { rig.profile.rules.removeAll { $0.id == r.id } }

    private var addMenu: some View {
        Menu {
            let kinds = custom != nil || switchersOnly ? [] : device.map { [$0] } ?? rig.kinds
            ForEach(rig.profile.customDevices.filter { !switchersOnly && (custom == nil ? device == nil : $0.id == custom) }) { d in
                Section(d.name) {
                    ForEach(d.offeredRules.filter { t in !rig.profile.rules.contains { $0.device == t.device && $0.name == t.name } }) { t in
                        Button(t.name) { add(t) }
                    }
                }
            }
            ForEach(kinds) { k in
                Section(k.title) {
                    ForEach(rig.profile.offeredRules(for: k).filter { t in !rig.profile.rules.contains { $0.sameKind(as: t) } }) { t in
                        Button(t.name) { add(t) }
                    }
                }
            }
            if isAll {
                Section("Any MIDI device") {
                    Button("Program Change = set position") { add(SongRuleTemplates.programChange()) }
                    Button("A CC per song (song 1 = first CC)") {
                        add(SongRule(name: "Open song n", action: .controlChangePerSong(first: 101, value: 127)))
                    }
                    Button("A fixed CC") { add(SongRuleTemplates.customCC()) }
                }
            }
            if isAll || switchersOnly {
                if !SwitcherStore.shared.switchers.isEmpty {
                    Section("Video switcher") {
                        Button("Run a macro") { addSwitcher(.runMacro(1), "Run a switcher macro") }
                        Button("Put a camera on preview") { addSwitcher(.preview(me: 1, input: 1), "Camera to preview") }
                        Button("Turn a key on or off") { addSwitcher(.downstreamKey(key: 1, on: true), "Lyrics key on") }
                        Button("At a section: run a macro") { addSwitcher(.runMacro(1), "Chorus macro", section: "Chorus") }
                    }
                }
            }
        } label: {
            Label("Add a rule…", systemImage: "plus.circle")
        }
    }

    private func addSwitcher(_ a: SwitcherAction, _ name: String, section: String? = nil) {
        let store = SwitcherStore.shared
        add(SongRule(name: name, action: .switcher(name: store.selected?.name ?? store.switchers.first?.name ?? "", action: a), section: section))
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
    /// The editor connected the switchers (to show their inputs and macros).
    @State private var openedSwitchers = false

    enum Kind: String, CaseIterable, Identifiable {
        case ccFixed, ccSnapshot, ccPosition, ccPerSong, pcPosition, pcFixed, pcPreset, guitarEQ, labels, switcher
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ccFixed: return "CC with a fixed value"
            case .ccSnapshot: return "CC = the song's Helix snapshot"
            case .ccPosition: return "CC = the song's set position"
            case .ccPerSong: return "A CC per song (song 1 = first CC)"
            case .pcPosition: return "Program Change = set position"
            case .pcFixed: return "Program Change, fixed number"
            case .pcPreset: return "Program Change = the song's preset"
            case .guitarEQ: return "Guitar EQ (level, low, high)"
            case .labels: return "Morningstar switch names"
            case .switcher: return "Video switcher (ATEM)"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding(get: {
            switch rule.action {
            case .controlChange(_, .fixed): return .ccFixed
            case .controlChange(_, .snapshot): return .ccSnapshot
            case .controlChange(_, .position): return .ccPosition
            case .controlChange(_, .songValue): return .ccFixed
            case .controlChangePerSong: return .ccPerSong
            case .programChange(.fixed): return .pcFixed
            case .programChange(.songValue): return .pcPreset
            case .programChange: return .pcPosition
            case .guitarEQ: return .guitarEQ
            case .switchLabels: return .labels
            case .switcher: return .switcher
            }
        }, set: { k in
            switch k {
            case .ccFixed: rule.action = .controlChange(number: number, value: .fixed(value))
            case .ccSnapshot: rule.action = .controlChange(number: number, value: .snapshot)
            case .ccPosition: rule.action = .controlChange(number: number, value: .position(offset: 0))
            case .ccPerSong: rule.action = .controlChangePerSong(first: number, value: 127)
            case .pcPosition: rule.action = .programChange(.position(offset: 0))
            case .pcFixed: rule.action = .programChange(.fixed(1))
            case .pcPreset: rule.action = .programChange(.songValue(SongValueKey.preset))
            case .guitarEQ: rule.action = .guitarEQ(ccs: rig.profile.helix.guitarCCs)
            case .labels: rule.action = .switchLabels
            case .switcher:
                let store = SwitcherStore.shared
                rule.action = .switcher(name: store.selected?.name ?? store.switchers.first?.name ?? "", action: .runMacro(1))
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

    private var switcherName: Binding<String> {
        Binding(get: { if case .switcher(let n, _) = rule.action { return n }; return "" },
                set: { n in if case .switcher(_, let a) = rule.action { rule.action = .switcher(name: n, action: a) } })
    }
    private var switcherAction: Binding<SwitcherAction> {
        Binding(get: { if case .switcher(_, let a) = rule.action { return a }; return .runMacro(1) },
                set: { a in if case .switcher(let n, _) = rule.action { rule.action = .switcher(name: n, action: a) } })
    }

    private var whenSection: some View {
        Section {
            Picker("When", selection: Binding(get: { rule.section != nil }, set: { rule.section = $0 ? (rule.section ?? "Chorus") : nil })) {
                Text("A song opens").tag(false)
                Text("The chart goes to a section").tag(true)
            }
            if rule.section != nil {
                TextField("Section name (e.g. Chorus)", text: Binding(get: { rule.section ?? "" }, set: { rule.section = $0 }))
            }
        } footer: {
            if rule.section != nil {
                Text("Runs when a pedal, the keyboard or a Playback cue moves the chart to a section whose name starts with this, in any song: “Chorus” also matches “Chorus 2”, not “Pre-Chorus”. Scrolling by hand doesn't run it.")
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                aboutSection
                whenSection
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
            .onAppear { if case .switcher = rule.action { SwitcherStore.shared.panelOpened(); openedSwitchers = true } }
            .onChange(of: kind.wrappedValue) { _, k in
                if k == .switcher && !openedSwitchers { SwitcherStore.shared.panelOpened(); openedSwitchers = true }
            }
            .onDisappear { if openedSwitchers { SwitcherStore.shared.panelClosed(); openedSwitchers = false } }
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
                ForEach(rig.profile.customDevices) { Text($0.name).tag(String?.some($0.key)) }
            }
        }
    }

    private var sendSection: some View {
        Section {
            Picker("Message", selection: kind) {
                ForEach(Kind.allCases) { Text($0.title).tag($0) }
            }
            numbers
            if kind.wrappedValue == .switcher {
                SwitcherActionFields(switcher: switcherName, action: switcherAction)
            } else if kind.wrappedValue != .labels {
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
            Text("CC " + ccs.map(String.init).joined(separator: ", ") + " (from Rig → Helix)")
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

/// Rig → Helix: the MIDI numbers StageCharts uses for Helix (sending, and Stadium presets' MIDI CCs),
/// drawn from the Helix profile, plus the song-open toggles.
@available(iOS 18, macOS 14, *)
struct HelixNumbersSection: View {
    var body: some View {
        DeviceNumbersSection(kind: .helix, footer: "The numbers your Helix is mapped to. Defaults: channel 1, snapshot CC 69 (0 = snapshot 1), guitar EQ CC 14–16 (Knobs 14–16), Switches 1–6 on CC 49–54. Changing a number updates the song-open rules; Stadium presets made with MIDI CCs use these too.")
        Section {
            SongRuleToggle(title: "Recall the song's snapshot when it opens", snapshot: true)
            SongRuleToggle(title: "Send the guitar EQ when a song opens", snapshot: false)
        }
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

/// Rig → Morningstar: which controller and which presets StageCharts names.
@available(iOS 18, macOS 14, *)
struct MorningstarSettingsSection: View {
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @AppStorage(MC8Link.outputKey) private var output = 0

    var body: some View {
        Section {
            Picker("Controller is on", selection: $output) {
                Text("Choose…").tag(0)
                ForEach(midi.outputs) { o in Text(o.name).tag(Int(o.id)) }
            }
            Stepper("Model ID: \(rig.profile.morningstar.model)\(rig.profile.morningstar.model == 4 ? " (MC8)" : "")",
                    value: $rig.profile.morningstar.model, in: 0...127)
        } header: {
            Text("Connection")
        } footer: {
            Text("The MIDI output your controller is plugged into (for switch names), and Morningstar's number for it in its SysEx API (MC8 = 4; see Morningstar's documentation for others).")
        }
        MC8Section()
        Section {
            ForEach(0..<MC8Link.namedSwitches, id: \.self) { i in
                Picker("Helix Switch \(i + 1)", selection: preset(i)) {
                    Text("Not shown").tag("-")
                    ForEach(MC8Link.presetLetters, id: \.self) { Text("Preset \($0)").tag($0) }
                }
            }
        } header: {
            Text("Which presets show the Helix switches")
        } footer: {
            Text("The presets on your controller that carry Helix Switches 1–\(MC8Link.namedSwitches). When a song opens, StageCharts names each one after the effect the song's Helix preset put on that switch. Presets not listed here are left alone, so you can keep some for paging, tap tempo or anything else.")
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
            let n = MC8Link.namedSwitches
            while chars.count < n { chars.append("-") }
            chars[i] = letter
            rig.profile.morningstar.switchPresets = chars.prefix(n).joined()
        })
    }
}

/// Settings → Backing tracks.
@available(iOS 18, macOS 14, *)
struct BackingTracksSection: View {
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        DeviceNumbersSection(kind: .backingTracks, footer: "When a song in the loaded set opens, StageCharts sends CC \(rig.profile.backingTracks.firstCC) + (position − 1) = 127 on channel \(rig.profile.backingTracks.channel): song 1 → CC \(rig.profile.backingTracks.firstCC), song 2 → CC \(rig.profile.backingTracks.firstCC + 1)… In \(rig.profile.backingTracks.name), map those CCs to setlist items 1, 2, 3… in the same order as the StageCharts set. It goes out over the network session and the “StageCharts” output, unless the rule names another output.",
                             name: ("App", $rig.profile.backingTracks.name))
        SongRulesSection(device: .backingTracks)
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
                if let r = b.routes { midi.routes = r; midi.rebindRoutes() }   // this computer's ports, by name
                if let map = b.map { try? map.save(to: library.base) }
                if let d = b.deviceMappings { DeviceMappingStore.shared.all = d }
                else if !b.rig.mixerButtons.isEmpty || !b.rig.switcherButtons.isEmpty {
                    DeviceMappingStore.shared.all = DeviceMappings(mixerButtons: b.rig.mixerButtons, switcherButtons: b.rig.switcherButtons)
                }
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
        RigBundle(rig: rig.profile, mapping: midi.mapping, routes: midi.routes, map: RigMIDIMap.load(from: library.base),
                  deviceMappings: DeviceMappingStore.shared.all)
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
                    Text("StageCharts works on its own: charts, set lists and page turns need nothing here. Pick what else you play with and its settings appear under Rig → Devices. You can change this any time.")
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

/// A per-song value in the set list (e.g. the Helix preset number): a compact menu, shown as the device shows it.
@available(iOS 18, macOS 14, *)
struct SongValuePicker: View {
    let field: SongValueField
    let value: Int?
    let set: (Int?) -> Void

    private func shown(_ v: Int) -> Int { v + field.shownFrom }
    private var short: String { field.title.replacingOccurrences(of: "Select ", with: "").capitalized }

    var body: some View {
        Menu {
            Picker(field.title, selection: Binding(get: { value }, set: set)) {
                Text("None").tag(Int?.none)
                ForEach(field.lo...field.hi, id: \.self) { v in Text("\(short) \(shown(v))").tag(Int?.some(v)) }
            }
            .pickerStyle(.inline)
        } label: {
            if let value {
                Text("\(short) \(shown(value))")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(field.color.opacity(0.18), in: Capsule())
            } else {
                Image(systemName: "number").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(field.deviceName): \(field.title.lowercased()) sent when this song opens in this set")
    }
}
