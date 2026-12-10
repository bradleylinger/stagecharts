import SwiftUI
import MixerKit
import StageMIDI
import ProPresenterKit

/// A mixer, switcher or ProPresenter that MIDI mappings work, by the name it was given when it was set up.
enum MappedDevice: Hashable, Identifiable {
    case mixer(String), switcher(String), proPresenter(String)
    var id: Self { self }
    var name: String {
        switch self { case .mixer(let n), .switcher(let n), .proPresenter(let n): return n }
    }
    var icon: String {
        switch self {
        case .mixer: return "slider.vertical.3"
        case .switcher: return "rectangle.on.rectangle"
        case .proPresenter: return "text.below.photo"
        }
    }

    /// Mixers, switchers, then ProPresenters: the ones set up on this device, then any mapped here that aren't
    /// (renamed or removed).
    @MainActor static var all: [MappedDevice] {
        let p = DeviceMappingStore.shared
        let mixers = MixerStore.shared.mixers.map(\.name), switchers = SwitcherStore.shared.switchers.map(\.name)
        let pros = ProPresenterStore.shared.computers.map(\.name)
        var seenM = Set<String>(), seenS = Set<String>(), seenP = Set<String>()
        return (mixers + p.mixerButtons.map(\.mixer)).filter { seenM.insert($0).inserted }.map { .mixer($0) }
            + (switchers + p.switcherButtons.map(\.switcher)).filter { seenS.insert($0).inserted }.map { .switcher($0) }
            + (pros + p.proPresenterButtons.map(\.computer)).filter { seenP.insert($0).inserted }.map { .proPresenter($0) }
    }

    @MainActor var isSetUpHere: Bool {
        switch self {
        case .mixer(let n): return MixerStore.shared.mixers.contains { $0.name == n }
        case .switcher(let n): return SwitcherStore.shared.switcher(named: n) != nil
        case .proPresenter(let n): return ProPresenterStore.shared.computer(named: n) != nil
        }
    }

    /// A new mapping on this device (no MIDI yet). Returns its id.
    @MainActor @discardableResult func addMapping() -> UUID {
        let id = UUID()
        var p = DeviceMappingStore.shared.all
        switch self {
        case .mixer(let n): p.mixerButtons.append(MixerButton(id: id, mixer: n, action: .mute(StripID(.channel, 1), .toggle)))
        case .switcher(let n): p.switcherButtons.append(SwitcherButton(id: id, switcher: n, action: .runMacro(1)))
        case .proPresenter(let n): p.proPresenterButtons.append(ProPresenterButton(computer: n, command: .next).with(id: id))
        }
        DeviceMappingStore.shared.all = p
        return id
    }
}

/// MIDI mappings that work mixers and switchers (an MC8 switch, an expression pedal, any MIDI control): Rig → MIDI
/// mapping shows a section per device; the Mixers and Video switchers pages (and Production → Setup) show theirs.
/// Pick the device, Learn, press the control, then choose what it does.
@available(iOS 17, macOS 14, *)
struct DeviceMappingsSection: View {
    enum Scope: Hashable { case mixers, switchers, proPresenters, device(MappedDevice) }
    var scope: Scope
    /// The header on a device page (Production → Setup stacks both pages, so it names the kind there).
    var title = "MIDI mapping"
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var maps = DeviceMappingStore.shared
    @ObservedObject private var switchers = SwitcherStore.shared
    @ObservedObject private var mixers = MixerStore.shared
    @ObservedObject private var remote = MixerRemote.shared
    @ObservedObject private var names = MixerStore.shared.names
    @ObservedObject private var pros = ProPresenterStore.shared
    @State private var editing: DeviceMappingTarget?

    private struct Row: Identifiable {
        let id: UUID
        let title: String
        let detail: String
        let trigger: MIDITrigger?
    }

    private func shows(_ d: MappedDevice) -> Bool {
        switch (scope, d) {
        case (.mixers, .mixer), (.switchers, .switcher), (.proPresenters, .proPresenter): return true
        case (.device(let s), _): return s == d
        default: return false
        }
    }

    private var rows: [Row] {
        maps.mixerButtons.filter { shows(.mixer($0.mixer)) }.map { b in
            let what = b.action.summary { remote.name($0, on: b.mixer) }
            return Row(id: b.id, title: b.name.isEmpty ? what.capitalizedFirst : b.name, detail: "\(b.mixer): \(what)", trigger: b.trigger)
        } + maps.switcherButtons.filter { shows(.switcher($0.switcher)) }.map { b in
            let what = (b.follow == true && b.action.isOnOff ? b.action.summary + " (follows the switch)" : b.action.summary)
            return Row(id: b.id, title: b.name.isEmpty ? what.capitalizedFirst : b.name, detail: "\(b.switcher): \(what)", trigger: b.trigger)
        } + maps.proPresenterButtons.filter { shows(.proPresenter($0.computer)) }.map { b in
            Row(id: b.id, title: b.name.isEmpty ? b.command.summary : b.name, detail: "\(b.computer): \(b.command.summary)", trigger: b.trigger)
        }
    }

    /// The device a new mapping goes to: the one this section is for, or the one in use.
    private var addTarget: MappedDevice? {
        switch scope {
        case .device(let d): return d.isSetUpHere ? d : nil
        case .mixers: return (mixers.active ?? mixers.mixers.first).map { .mixer($0.name) }
        case .switchers: return (switchers.selected ?? switchers.switchers.first).map { .switcher($0.name) }
        case .proPresenters: return pros.computers.first.map { .proPresenter($0.name) }
        }
    }

    var body: some View {
        Section {
            if rows.isEmpty {
                Text("Nothing mapped yet.").foregroundStyle(.secondary)
            }
            ForEach(rows) { r in
                MappingRow(title: r.title, detail: r.detail, message: r.trigger?.description,
                           edit: { editing = DeviceMappingTarget(id: r.id) }, remove: { remove([r.id]) })
            }
            .onDelete { offsets in remove(Set(offsets.map { rows[$0].id })) }
            Button {
                if let d = addTarget { editing = DeviceMappingTarget(id: d.addMapping()) }
            } label: {
                Label(addTitle, systemImage: "plus.circle")
            }
            .disabled(addTarget == nil)
            // On one view: on the section it would be attached to every row.
            .sheet(item: $editing) { t in DeviceMappingEditor(id: t.id) }
            #if DEBUG
            .onAppear {     // testing: -footswitchEdit N opens the Nth mixer mapping
                let a = ProcessInfo.processInfo.arguments
                guard scope == .mixers, let i = a.firstIndex(of: "-footswitchEdit"), i + 1 < a.count, let n = Int(a[i + 1]) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    if n >= 1, n <= rows.count { editing = DeviceMappingTarget(id: rows[n - 1].id) }
                }
            }
            #endif
        } header: {
            switch scope {
            case .mixers, .switchers, .proPresenters: Text(title)
            case .device(let d): Label(d.name, systemImage: d.icon)
            }
        } footer: {
            footer
        }
    }

    private func remove(_ ids: Set<UUID>) { maps.remove(ids) }

    private var addTitle: String {
        if case .device(let d) = scope { return "Map a control to \(d.name)…" }
        return "Map a control…"
    }

    @ViewBuilder private var footer: some View {
        switch scope {
        case .mixers, .switchers:
            Text("Buttons, pedals and knobs on any MIDI controller StageCharts listens to. Tap Map a control, choose what it does, tap Learn and press the control. Lock on the panel blocks these. Also listed on Rig → MIDI mapping, with the controls that work StageCharts.")
        case .proPresenters:
            Text("Buttons and pedals on any MIDI controller StageCharts listens to: next or previous slide, clear, a stage message, a look or macro. Tap Map a control, choose what it does, tap Learn and press the control. Also listed on Rig → MIDI mapping.")
        case .device(let d):
            if !d.isSetUpHere { Text("\(d.name) isn't set up on this device, so these do nothing here. Add it under Devices with the same name.") }
        }
    }
}

/// One mapping on Rig → MIDI mapping (and the device pages): its name, what it does, and its message. Tap to edit.
struct MappingRow: View {
    let title: String
    let detail: String
    /// nil: nothing learned yet.
    let message: String?
    var edit: () -> Void
    var remove: () -> Void

    var body: some View {
        HStack {
            Button(action: edit) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(.primary)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(message ?? "No MIDI yet").font(.caption)
                        .foregroundStyle(message == nil ? Color.orange : Color.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Delete", systemImage: "trash", role: .destructive, action: remove)
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Delete this mapping")
        }
    }
}

/// Type in a MIDI message instead of learning it, for when the controller isn't at hand: its type, number and
/// channel. `use` gets it as the message the controller would send (a CC at 127, a note on, a Program Change).
@available(iOS 17, macOS 14, *)
struct MIDIEntryFields: View {
    /// What's mapped now, to start from.
    var initial: MIDITrigger?
    /// Knobs and pedals: only a CC will do.
    var ccOnly = false
    /// Hidden when StageCharts listens on one channel (everything follows it).
    var showsChannel = true
    var defaultChannel = 1
    /// Open from the start (a sheet that's only for typing).
    var startsOpen = false
    let use: (MIDIMessage) -> Void

    @State private var open = false
    @State private var kind = MIDITrigger.Kind.controlChange
    @State private var number = 20
    @State private var channel = 1

    private var range: ClosedRange<Int> { kind == .programChange ? 1...128 : 0...127 }
    private var message: MIDIMessage {
        let n = min(max(number, range.lowerBound), range.upperBound)
        switch kind {
        case .controlChange: return .controlChange(channel: channel, controller: n, value: 127)
        case .note: return .noteOn(channel: channel, note: n, velocity: 100)
        case .programChange: return .programChange(channel: channel, program: n)
        }
    }
    private var preview: String {
        MIDITrigger(learningForSong: message)?.label(showChannel: showsChannel) ?? ""
    }

    var body: some View {
        DisclosureGroup("Type it in instead", isExpanded: $open) {
            Picker("Type", selection: $kind) {
                Text("Control Change (CC)").tag(MIDITrigger.Kind.controlChange)
                if !ccOnly {
                    Text("Note").tag(MIDITrigger.Kind.note)
                    Text("Program Change").tag(MIDITrigger.Kind.programChange)
                }
            }
            LabeledContent(kind == .note ? "Note number" : kind == .programChange ? "Program (1–128)" : "CC number") {
                HStack {
                    if kind == .note { Text(MIDITrigger.noteName(number)).foregroundStyle(.secondary) }
                    TextField("Number", value: $number, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 70)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    Stepper("Number", value: $number, in: range).labelsHidden()
                }
            }
            if showsChannel {
                Picker("Channel", selection: $channel) {
                    ForEach(1...16, id: \.self) { Text("\($0)").tag($0) }
                }
            }
            Button("Use \(preview)", systemImage: "checkmark.circle") { use(message) }
                .disabled(!range.contains(number))
        }
        .onAppear(perform: start)
        .onChange(of: kind) { _, _ in number = min(max(number, range.lowerBound), range.upperBound) }
        .onChange(of: ccOnly) { _, cc in if cc { kind = .controlChange } }
    }

    private func start() {
        if startsOpen { open = true }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-typeOpen") { open = true }     // testing: screenshots
        #endif
        channel = initial?.channel ?? defaultChannel
        if let t = initial, !(ccOnly && t.kind != .controlChange) {
            kind = t.kind
            number = t.number
        } else if ccOnly {
            kind = .controlChange
        }
    }
}

/// What a mapping editor opens.
struct DeviceMappingTarget: Identifiable { let id: UUID }

/// What mixer and switcher mappings recently sent (and switcher song rules).
@available(iOS 17, macOS 14, *)
struct DeviceMappingRecentSection: View {
    var mixers = true
    var switchers = true
    @ObservedObject private var remote = MixerRemote.shared
    @ObservedObject private var switcherStore = SwitcherStore.shared

    var body: some View {
        let recent = (mixers ? remote.recent : []) + (switchers ? switcherStore.recent : [])
        if !recent.isEmpty {
            Section(switchers ? "Recently sent by MIDI mappings and song rules" : "Recently sent by MIDI mappings") {
                ForEach(Array(recent.prefix(12).enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()) }
            }
        }
    }
}

/// One MIDI mapping for a mixer or switcher: the device, its MIDI, and what it does.
@available(iOS 17, macOS 14, *)
struct DeviceMappingEditor: View {
    let id: UUID
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var maps = DeviceMappingStore.shared
    @ObservedObject private var switchers = SwitcherStore.shared
    @ObservedObject private var mixers = MixerStore.shared
    @Environment(\.dismiss) private var dismiss

    typealias Device = MappedDevice
    /// Editors showing each mapping (normally one).
    @MainActor static var openEditors: [UUID: Int] = [:]

    private var mixerIndex: Int? { maps.mixerButtons.firstIndex { $0.id == id } }
    private var switcherIndex: Int? { maps.switcherButtons.firstIndex { $0.id == id } }
    private var proIndex: Int? { maps.proPresenterButtons.firstIndex { $0.id == id } }
    private var learnTarget: LearnTarget { maps.learnTarget(id) ?? .mixerButton(id) }
    private var isLearning: Bool { midi.learning == .mixerButton(id) || midi.learning == .switcherButton(id) || midi.learning == .proPresenterButton(id) }
    /// This footswitch learned a message something else already uses.
    private var conflict: LearnConflict? { midi.learnConflict.flatMap { $0.footswitch == id ? $0 : nil } }
    private var trigger: MIDITrigger? {
        maps.everyMapping.first { $0.id == id }?.trigger
    }
    private var usesValue: Bool {
        mixerIndex.map { maps.mixerButtons[$0].action.usesValue } ?? switcherIndex.map { maps.switcherButtons[$0].usesValue } ?? false
    }

    private var name: Binding<String> {
        Binding(get: {
            maps.everyMapping.first { $0.id == id }?.name ?? ""
        }, set: { n in
            if let i = mixerIndex { maps.mixerButtons[i].name = n }
            else if let i = switcherIndex { maps.switcherButtons[i].name = n }
            else if let i = proIndex { maps.proPresenterButtons[i].name = n }
        })
    }

    /// Moving to another device keeps the name and MIDI; moving to another kind of device starts the action over.
    private var device: Binding<Device> {
        Binding(get: {
            if let i = mixerIndex { return .mixer(maps.mixerButtons[i].mixer) }
            if let i = switcherIndex { return .switcher(maps.switcherButtons[i].switcher) }
            if let i = proIndex { return .proPresenter(maps.proPresenterButtons[i].computer) }
            return .mixer("")
        }, set: setDevice)
    }

    private func setDevice(_ d: Device) {
        var p = maps.all
        switch d {           // The same kind: only the device changes.
        case .mixer(let n):
            if let i = p.mixerButtons.firstIndex(where: { $0.id == id }) { p.mixerButtons[i].mixer = n; maps.all = p; return }
        case .switcher(let n):
            if let i = p.switcherButtons.firstIndex(where: { $0.id == id }) { p.switcherButtons[i].switcher = n; maps.all = p; return }
        case .proPresenter(let n):
            if let i = p.proPresenterButtons.firstIndex(where: { $0.id == id }) { p.proPresenterButtons[i].computer = n; maps.all = p; return }
        }
        let old = maps.everyMapping.first { $0.id == id }
        let wasLearning = isLearning
        p.mixerButtons.removeAll { $0.id == id }
        p.switcherButtons.removeAll { $0.id == id }
        p.proPresenterButtons.removeAll { $0.id == id }
        let name = old?.name ?? "", trigger = old?.trigger
        switch d {
        case .mixer(let n):
            p.mixerButtons.append(MixerButton(id: id, name: name, trigger: trigger, mixer: n, action: .mute(StripID(.channel, 1), .toggle)))
        case .switcher(let n):
            p.switcherButtons.append(SwitcherButton(id: id, name: name, trigger: trigger, switcher: n, action: .runMacro(1)))
        case .proPresenter(let n):
            p.proPresenterButtons.append(ProPresenterButton(id: id, name: name, trigger: trigger, computer: n, command: .next))
        }
        maps.all = p
        if wasLearning { midi.learning = maps.learnTarget(id) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Device", selection: device) {
                        ForEach(mixers.mixers) { m in Label(m.name, systemImage: "slider.vertical.3").tag(Device.mixer(m.name)) }
                        ForEach(switchers.switchers) { s in Label(s.name, systemImage: "video").tag(Device.switcher(s.name)) }
                        ForEach(ProPresenterStore.shared.computers) { c in
                            Label(c.name, systemImage: Device.proPresenter(c.name).icon).tag(Device.proPresenter(c.name))
                        }
                        if case .proPresenter(let n) = device.wrappedValue, ProPresenterStore.shared.computer(named: n) == nil {
                            Text("\(n) (not set up on this device)").tag(device.wrappedValue)
                        }
                        if case .mixer(let n) = device.wrappedValue, MixerRemote.shared.mixer(named: n) == nil {
                            Text("\(n) (not set up on this device)").tag(device.wrappedValue)
                        }
                        if case .switcher(let n) = device.wrappedValue, switchers.switcher(named: n) == nil {
                            Text("\(n) (not set up on this device)").tag(device.wrappedValue)
                        }
                    }
                    HStack {
                        Text("MIDI")
                        Spacer()
                        Text(isLearning ? (usesValue ? "Move the pedal or press the switch…" : "Press the switch…") : trigger?.description ?? "None")
                            .foregroundStyle(isLearning ? Color.accentColor : .secondary)
                        Button(isLearning ? "Cancel" : "Learn") {
                            midi.startLearning(learnTarget)
                        }
                    }
                    if let n = midi.learnNotice, !isLearning, trigger != nil { Text(n).font(.caption).foregroundStyle(.secondary) }
                    MIDIEntryFields(initial: trigger) { m in midi.enter(m, for: learnTarget) }
                    TextField("Name (optional, e.g. Band mute)", text: name)
                } footer: {
                    Text("Learn, then press the switch, move the pedal or turn the knob: a CC, note or Program Change on any channel. Controller not here? Type in what it sends instead. If it already does something else, you're asked whether to move it here or do both. A switch's release (CC value 0) is ignored, except by a pedal or an action set to follow the switch.")
                }
                Section("Does") {
                    if let i = mixerIndex {
                        MixerActionFields(mixer: maps.mixerButtons[i].mixer, action: $maps.mixerButtons[i].action)
                    } else if let i = switcherIndex {
                        SwitcherActionFields(switcher: $maps.switcherButtons[i].switcher, action: $maps.switcherButtons[i].action,
                                             follow: $maps.switcherButtons[i].follow, showsSwitcher: false)
                    } else if let i = proIndex {
                        ProPresenterCommandFields(computer: maps.proPresenterButtons[i].computer, command: $maps.proPresenterButtons[i].command)
                    }
                }
                Section {
                    if !usesValue {
                        Button("Do it now", systemImage: "play", action: tryIt)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        dismiss()
                        maps.remove([id])
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("MIDI mapping")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .learnConflictAlert(midi) { $0.footswitch == id }
        .onAppear {
            switchers.panelOpened()
            Self.openEditors[id, default: 0] += 1
        }
        .onDisappear {
            switchers.panelClosed()
            if isLearning { midi.learning = nil }
            if conflict != nil { midi.resolveConflict(.cancel) }
            // Closed before anything was learned: don't leave an empty mapping behind. A moment later, and only if no
            // editor for it is open: SwiftUI can rebuild a sheet (closing one copy as it opens the next).
            Self.openEditors[id, default: 1] -= 1
            let id = id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let maps = DeviceMappingStore.shared
                guard (Self.openEditors[id] ?? 0) <= 0, let m = maps.everyMapping.first(where: { $0.id == id }), m.trigger == nil else { return }
                Self.openEditors[id] = nil
                maps.remove([id])
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 540)
        #endif
    }

    private func tryIt() {
        let label = name.wrappedValue.isEmpty ? "MIDI mapping" : name.wrappedValue
        if let i = mixerIndex {
            let b = maps.mixerButtons[i]
            MixerRemote.shared.perform(b.action, on: b.mixer, manual: true, label: label)
        } else if let i = switcherIndex {
            let b = maps.switcherButtons[i]
            switchers.perform(b.action(for: 127), on: b.switcher, manual: true, label: label)
        } else if let i = proIndex {
            let b = maps.proPresenterButtons[i]
            ProPresenterStore.shared.perform(b.command, on: b.computer, label: label)
        }
    }
}

/// What a MIDI mapping does on a mixer.
@available(iOS 17, macOS 14, *)
struct MixerActionFields: View {
    let mixer: String
    @Binding var action: MixerAction
    @ObservedObject private var remote = MixerRemote.shared
    @ObservedObject private var names = MixerStore.shared.names

    enum Kind: String, CaseIterable, Identifiable {
        case mute, fader, sendOn, send, pan, gain, muteGroup, scene, snippet, cue, assistant, osc
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mute: return "Mute / unmute"
            case .fader: return "Fader level"
            case .sendOn: return "Send to a mix bus on / off"
            case .send: return "Send level to a mix bus"
            case .pan: return "Pan"
            case .gain: return "Gain up / down"
            case .muteGroup: return "Mute group"
            case .scene: return "Load a scene"
            case .snippet: return "Load a snippet"
            case .cue: return "Go to a cue"
            case .assistant: return "Mix assistant on / off"
            case .osc: return "Custom OSC command"
            }
        }
    }

    private var family: MixerFamily { remote.mixer(named: mixer)?.family ?? .x32 }

    private var kind: Kind {
        switch action {
        case .mute: return .mute
        case .fader: return .fader
        case .sendOn: return .sendOn
        case .send: return .send
        case .pan: return .pan
        case .gain: return .gain
        case .muteGroup: return .muteGroup
        case .scene: return .scene
        case .snippet: return .snippet
        case .cue: return .cue
        case .assistant: return .assistant
        case .osc: return .osc
        }
    }

    // The parts, with defaults when the kind changes.
    private var strip: StripID { action.strip ?? StripID(.channel, 1) }
    private var bus: Int {
        switch action { case .sendOn(_, let b, _), .send(_, let b, _): return b; default: return 1 }
    }
    private var sw: ButtonSwitch {
        switch action {
        case .mute(_, let s), .sendOn(_, _, let s), .muteGroup(_, let s), .assistant(let s): return s
        default: return .toggle
        }
    }
    private var move: LevelMove {
        switch action { case .fader(_, let m), .send(_, _, let m): return m; default: return .to(0) }
    }
    private var number: Int {
        switch action {
        case .muteGroup(let n, _), .scene(let n), .snippet(let n), .cue(let n): return n
        default: return 1
        }
    }

    private func make(_ k: Kind) -> MixerAction {
        let s = strip
        let input = s.kind.isInput ? s : StripID(.channel, 1)
        switch k {
        case .mute: return .mute(s, sw)
        case .fader: return .fader(s, move)
        case .sendOn: return .sendOn(input, bus: bus, sw)
        case .send: return .send(input, bus: bus, move)
        case .pan: return .pan(s.kind == .dca ? StripID(.channel, 1) : s, .to(0))
        case .gain: return .gain(s.kind == .channel || s.kind == .auxIn ? s : StripID(.channel, 1), by: 1)
        case .muteGroup: return .muteGroup(min(max(1, number), family.muteGroups), sw)
        case .scene: return .scene(family == .x32 ? 0 : 1)
        case .snippet: return .snippet(0)
        case .cue: return .cue(0)
        case .assistant: return .assistant(.toggle)
        case .osc: return .osc(address: "/", value: .int(1))
        }
    }

    private func with(strip s: StripID) -> MixerAction {
        switch action {
        case .mute(_, let x): return .mute(s, x)
        case .fader(_, let m): return .fader(s, m)
        case .sendOn(_, let b, let x): return .sendOn(s, bus: b, x)
        case .send(_, let b, let m): return .send(s, bus: b, m)
        case .pan(_, let m): return .pan(s, m)
        case .gain(_, let d): return .gain(s, by: d)
        default: return action
        }
    }

    var body: some View {
        Picker("Do", selection: Binding(get: { kind }, set: { action = make($0) })) {
            ForEach(Kind.allCases.filter { family == .x32 || ($0 != .snippet && $0 != .cue) }) { Text($0.title).tag($0) }
        }
        switch kind {
        case .mute, .fader, .pan, .gain:
            stripPicker
        case .sendOn, .send:
            stripPicker
            busPicker
        default:
            EmptyView()
        }
        detail
            .onAppear { remote.loadNames(mixer) }
    }

    @ViewBuilder private var detail: some View {
        switch action {
        case .mute(let s, _): switchPicker(on: "Mute", off: "Unmute") { .mute(s, $0) }
        case .sendOn(let s, let b, _): switchPicker(on: "Send", off: "Stop sending") { .sendOn(s, bus: b, $0) }
        case .muteGroup(let n, let x):
            Picker("Group", selection: Binding(get: { n }, set: { action = .muteGroup($0, x) })) {
                ForEach(1...family.muteGroups, id: \.self) { Text("Mute group \($0)").tag($0) }
            }
            switchPicker(on: "Mute the group", off: "Unmute the group") { .muteGroup(n, $0) }
        case .assistant: switchPicker(on: "Start", off: "Stop") { .assistant($0) }
        case .fader(let s, _): moveFields { .fader(s, $0) }
        case .send(let s, let b, _): moveFields { .send(s, bus: b, $0) }
        case .pan(let s, let m):
            Picker("How", selection: Binding(get: { m == .pedal }, set: { action = .pan(s, $0 ? .pedal : .to(0)) })) {
                Text("Set to").tag(false)
                Text("Follow an expression pedal").tag(true)
            }
            if case .to(let x) = m {
                LabeledContent("Pan") {
                    Slider(value: Binding(get: { x }, set: { action = .pan(s, .to(($0 / 5).rounded() * 5)) }), in: -100...100)
                        .frame(maxWidth: 260)
                    Text(x == 0 ? "C" : x < 0 ? "L\(Int(-x))" : "R\(Int(x))").monospacedDigit().frame(width: 44)
                }
            }
        case .gain(let s, let d):
            Stepper("\(d >= 0 ? "Up" : "Down") \(String(format: "%g", abs(d))) dB each press",
                    value: Binding(get: { d }, set: { action = .gain(s, by: $0 == 0 ? (d > 0 ? -0.5 : 0.5) : $0) }), in: -12...12, step: 0.5)
            Text("The preamp's gain, or the digital trim for an input with no preamp (e.g. a USB source).")
                .font(.caption).foregroundStyle(.secondary)
        case .scene(let n):
            Stepper(family == .x32 ? "Scene \(String(format: "%02d", n))" : "Snapshot \(n)",
                    value: Binding(get: { n }, set: { action = .scene($0) }), in: family == .x32 ? 0...99 : 1...64)
        case .snippet(let n):
            Stepper("Snippet \(String(format: "%02d", n))", value: Binding(get: { n }, set: { action = .snippet($0) }), in: 0...99)
        case .cue(let n):
            Stepper("Cue \(String(format: "%02d", n))", value: Binding(get: { n }, set: { action = .cue($0) }), in: 0...99)
        case .osc(let address, let value): oscFields(address, value)
        }
    }

    // MARK: Pieces

    private var stripPicker: some View {
        let kinds: [StripKind]
        switch kind {
        case .sendOn, .send: kinds = [.channel, .auxIn, .fxReturn]
        case .gain: kinds = family == .x32 ? [.channel, .auxIn] : [.channel]
        case .pan: kinds = StripKind.allCases.filter { $0 != .dca }
        default: kinds = StripKind.allCases
        }
        return Picker("Strip", selection: Binding(get: { strip }, set: { action = with(strip: $0) })) {
            ForEach(kinds.filter { family.count($0) > 0 }, id: \.self) { k in
                Section(k.title) {
                    ForEach(1...family.count(k), id: \.self) { n in
                        let s = StripID(k, n)
                        let name = remote.name(s, on: mixer)
                        Text(name == s.label ? s.label : "\(s.label) · \(name)").tag(s)
                    }
                }
            }
        }
    }

    private var busPicker: some View {
        Picker("Mix bus", selection: Binding(get: { bus }, set: { b in
            switch action {
            case .sendOn(let s, _, let x): action = .sendOn(s, bus: b, x)
            case .send(let s, _, let m): action = .send(s, bus: b, m)
            default: break
            }
        })) {
            ForEach(1...max(1, family.count(.bus)), id: \.self) { b in
                let name = remote.name(StripID(.bus, b), on: mixer)
                Text(name == "Bus \(b)" ? name : "Bus \(b) · \(name)").tag(b)
            }
        }
    }

    private func switchPicker(on: String, off: String, _ make: @escaping (ButtonSwitch) -> MixerAction) -> some View {
        Picker("Turn", selection: Binding(get: { sw }, set: { action = make($0) })) {
            Text(on).tag(ButtonSwitch.on)
            Text(off).tag(ButtonSwitch.off)
            Text("\(on) / \(off.lowercased()) (toggle)").tag(ButtonSwitch.toggle)
            Text("\(on) while the switch is on").tag(ButtonSwitch.follow)
        }
    }

    private enum MoveKind: Hashable { case to, by, pedal }

    @ViewBuilder private func moveFields(_ make: @escaping (LevelMove) -> MixerAction) -> some View {
        let m = move
        let k: MoveKind = { switch m { case .to: return .to; case .by: return .by; case .pedal: return .pedal } }()
        Picker("How", selection: Binding(get: { k }, set: { n in
            switch n {
            case .to: action = make(.to(0))
            case .by: action = make(.by(3))
            case .pedal: action = make(.pedal(low: -90, high: 0))
            }
        })) {
            Text("Set to a level").tag(MoveKind.to)
            Text("Up or down by").tag(MoveKind.by)
            Text("Follow an expression pedal").tag(MoveKind.pedal)
        }
        switch m {
        case .to(let x):
            Stepper("Level: \(dbText(x))", value: Binding(get: { x }, set: { action = make(.to($0)) }), in: -90...10, step: 1)
        case .by(let x):
            Stepper("\(x >= 0 ? "Up" : "Down") \(String(format: "%g", abs(x))) dB each press",
                    value: Binding(get: { x }, set: { action = make(.by($0 == 0 ? (x > 0 ? -1 : 1) : $0)) }), in: -20...20, step: 1)
        case .pedal(let lo, let hi):
            Stepper("Heel: \(dbText(lo))", value: Binding(get: { lo }, set: { action = make(.pedal(low: $0, high: hi)) }), in: -90...10, step: 1)
            Stepper("Toe: \(dbText(hi))", value: Binding(get: { hi }, set: { action = make(.pedal(low: lo, high: $0)) }), in: -90...10, step: 1)
        }
    }

    private func dbText(_ x: Double) -> String { x <= -90 ? "-∞" : (x > 0 ? "+" : "") + String(format: "%g", x) + " dB" }

    private enum OSCKind: Hashable { case int, float, string, toggle, pedal }

    @ViewBuilder private func oscFields(_ address: String, _ value: OSCSetting) -> some View {
        TextField("Address, e.g. /ch/01/mix/on", text: Binding(get: { address }, set: { action = .osc(address: $0, value: value) }))
            .font(.body.monospaced())
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
        let k: OSCKind = {
            switch value { case .int: return .int; case .float: return .float; case .string: return .string; case .toggle: return .toggle; case .pedal: return .pedal }
        }()
        Picker("Send", selection: Binding(get: { k }, set: { n in
            let v: OSCSetting
            switch n {
            case .int: v = .int(1)
            case .float: v = .float(0.75)
            case .string: v = .string("")
            case .toggle: v = .toggle
            case .pedal: v = .pedal(low: 0, high: 1)
            }
            action = .osc(address: address, value: v)
        })) {
            Text("A whole number").tag(OSCKind.int)
            Text("A decimal number").tag(OSCKind.float)
            Text("Text").tag(OSCKind.string)
            Text("0 / 1 (toggle)").tag(OSCKind.toggle)
            Text("An expression pedal").tag(OSCKind.pedal)
        }
        switch value {
        case .int(let n):
            TextField("Value", value: Binding(get: { n }, set: { action = .osc(address: address, value: .int($0)) }), format: .number)
        case .float(let f):
            TextField("Value", value: Binding(get: { f }, set: { action = .osc(address: address, value: .float($0)) }), format: .number)
        case .string(let t):
            TextField("Value", text: Binding(get: { t }, set: { action = .osc(address: address, value: .string($0)) }))
        case .toggle:
            EmptyView()
        case .pedal(let lo, let hi):
            TextField("Heel", value: Binding(get: { lo }, set: { action = .osc(address: address, value: .pedal(low: $0, high: hi)) }), format: .number)
            TextField("Toe", value: Binding(get: { hi }, set: { action = .osc(address: address, value: .pedal(low: lo, high: $0)) }), format: .number)
        }
        Text("Any setting in the console's OSC (Behringer's X32 / X Air OSC lists). Faders and levels take 0–1.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Asks what to do when Learn picks up a message that already does something else: use it only here (taking it off
/// the others), do both, or cancel. Put it on one view of the screen that started learning.
struct LearnConflictAlert: ViewModifier {
    @ObservedObject var midi: MIDIController
    let mine: (LearnConflict) -> Bool

    func body(content: Content) -> some View {
        let c = midi.learnConflict.flatMap { mine($0) ? $0 : nil }
        let title = c.map { "\($0.title) is already used" } ?? ""
        content.alert(title, isPresented: Binding(
            get: { c != nil }, set: { if !$0, c != nil { midi.resolveConflict(.cancel) } }
        ), presenting: c) { _ in
            Button("Use it only here") { midi.resolveConflict(.onlyHere) }
            Button((c?.uses.count ?? 0) > 1 ? "Do all of them" : "Do both") { midi.resolveConflict(.both) }
            Button("Cancel", role: .cancel) { midi.resolveConflict(.cancel) }
        } message: { c in
            Text(Self.question(c))
        }
    }

    static func question(_ c: LearnConflict) -> String {
        let many = c.uses.count > 1
        let uses = c.uses.joined(separator: "; ")
        let off = many ? "the others" : "that"
        let all = many ? "all of them" : "both"
        return "It already does: \(uses).\n\nUse it only here (taking it off \(off)), or have one press do \(all)?"
    }
}

extension View {
    func learnConflictAlert(_ midi: MIDIController, mine: @escaping (LearnConflict) -> Bool) -> some View {
        modifier(LearnConflictAlert(midi: midi, mine: mine))
    }
}
