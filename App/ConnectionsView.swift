import SwiftUI
import StageMIDI

/// Settings → Connections: every link in the rig as "from → to", in one place.
/// Song-open rules are edited here; controller mappings, routes and the hand-written MIDI map open their own
/// pages to change, but all of them show here.
@available(iOS 18, macOS 14, *)
struct ConnectionsView: View {
    @EnvironmentObject var library: SongLibrary
    @ObservedObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    /// Opens another Settings page (where that kind of connection is changed).
    var open: (SettingsView.Category) -> Void
    @State private var map = RigMIDIMap()
    @State private var editingRoute: MIDIRoute?
    @State private var controlEdit: ControlEdit?

    var body: some View {
        Group {
            Section {
                Text("Everything that's linked in your rig: what StageCharts sends when a song opens, what your controllers make StageCharts do, what it forwards between devices, and what your gear does on its own.")
                    .font(.callout).foregroundStyle(.secondary)
                addMenu
            }
            SongRulesSection(title: "StageCharts: song opened \u{2192}")
            controlSection
            routesSection
            directSection
        }
        .onAppear { map = RigMIDIMap.load(from: library.base) }
        .sheet(item: $controlEdit) { e in ControlConnectionEditor(midi: midi, edit: e) }
        .sheet(item: $editingRoute) { r in
            MIDIRouteEditor(route: r, inputs: midi.inputs, outputs: midi.outputs) { saved in
                if let i = midi.routes.firstIndex(where: { $0.id == saved.id }) { midi.routes[i] = saved } else { midi.routes.append(saved) }
            }
        }
    }

    // MARK: Controllers → StageCharts

    private var listenChannel: Int { midi.mapping.listenChannel }

    private struct ControlRow: Identifiable {
        let id: String
        let from: String
        let to: String
        var action: StageAction? = nil
        var extra = false
        var trigger: MIDITrigger? = nil
    }

    private var controlRows: [ControlRow] {
        let m = midi.mapping
        var rows: [ControlRow] = []
        for a in StageAction.allCases {
            if let t = m.bindings[a.rawValue] {
                rows.append(.init(id: "b-" + a.rawValue, from: describe(t), to: a.title, action: a, trigger: t))
            }
            if let t = m.extraBindings[a.rawValue] {
                rows.append(.init(id: "x-" + a.rawValue, from: describe(t), to: a.title, action: a, extra: true, trigger: t))
            }
        }
        if m.setSlotsEnabled, m.setSlotCount > 0 {
            let last = min(127, m.setSlotFirstCC + m.setSlotCount - 1)
            rows.append(.init(id: "slots", from: "CC \(m.setSlotFirstCC)–\(last)\(channelSuffix(nil))",
                              to: "Open song 1–\(m.setSlotCount) of the set"))
        }
        if m.programChangeSelectsSong {
            rows.append(.init(id: "pc", from: "Program Change n\(channelSuffix(nil))", to: "Open song n of the set"))
        }
        let songs = library.songs.filter { library.settings(for: $0.id).midiTrigger != nil }.count
        if songs > 0 {
            rows.append(.init(id: "songs", from: "\(songs) song trigger\(songs == 1 ? "" : "s")", to: "Open that song"))
        }
        return rows
    }

    private func channelSuffix(_ c: Int?) -> String {
        let ch = c ?? listenChannel
        return ch == 0 ? " · any channel" : " · ch \(ch)"
    }
    private func describe(_ t: MIDITrigger) -> String {
        let message = t.label(showChannel: false) + channelSuffix(t.channel)
        guard let name = rig.profile.controlNames[t.nameKey], !name.isEmpty else { return message }
        return "\(name) (\(message))"
    }

    private var controlSection: some View {
        Section {
            if controlRows.isEmpty {
                Text("No controller is mapped to StageCharts yet.").foregroundStyle(.secondary)
            }
            ForEach(controlRows) { r in
                HStack {
                    ConnectionRow(from: r.from, to: "StageCharts: " + r.to)
                    Spacer()
                    if let a = r.action, let t = r.trigger {
                        Button("Edit") { controlEdit = ControlEdit(action: a, trigger: t) }.buttonStyle(.borderless)
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(a, extra: r.extra) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove this connection")
                    }
                }
            }
            Button("Learn a button or pedal…", systemImage: "dot.radiowaves.left.and.right") { controlEdit = ControlEdit(action: .pageDown, trigger: nil) }
            Button("Channel, set slots and song triggers…", systemImage: "pianokeys") { open(.control) }
        } header: {
            Text("Controllers \u{2192} StageCharts")
        } footer: {
            Text("Buttons, pedals and other apps that turn pages, change songs or scroll. Learn one: pick what it should do, press Learn, then press the button, and give it a name such as “MC8 Switch A”. Each action takes up to two.")
        }
    }

    // MARK: Routes

    private var routesSection: some View {
        Section {
            if midi.routes.isEmpty {
                Text("StageCharts doesn't forward anything between devices.").foregroundStyle(.secondary)
            }
            ForEach($midi.routes) { $r in
                HStack {
                    Toggle(isOn: $r.enabled) {
                        ConnectionRow(from: r.fromTitle + (r.inChannel == 0 ? "" : " · ch \(r.inChannel)"),
                                      to: r.toTitle + (r.outChannel == 0 ? "" : " · ch \(r.outChannel)"))
                    }
                    Button("Edit") { editingRoute = r }.buttonStyle(.borderless)
                }
            }
            Button("Ports and routes…", systemImage: "cable.connector") { open(.connections) }
        } header: {
            Text("Forwarded by StageCharts")
        } footer: {
            Text("Messages StageCharts passes from one device to another. These only work while StageCharts is running; for links that must never drop, connect the devices directly.")
        }
    }

    // MARK: Direct (documented)

    private var directSection: some View {
        Section {
            let apps = map.apps.filter { !$0.rows.isEmpty }
            if apps.isEmpty {
                Text("Nothing written down yet.").foregroundStyle(.secondary)
            }
            ForEach(apps) { app in
                ForEach(app.rows) { row in
                    ConnectionRow(from: "\(app.name): \(row.message) · ch \(row.channel)", to: row.target, note: row.detail)
                }
            }
            Button("Edit the MIDI map…", systemImage: "tablecells") { open(.map) }
        } header: {
            Text("Handled by your gear directly")
        } footer: {
            Text("Links between your devices that don't go through StageCharts, written down in the MIDI map so the whole rig is in one place. StageCharts doesn't send or check these.")
        }
    }

    // MARK: Add

    private var addMenu: some View {
        Menu {
            Section("When a song opens") {
                ForEach(rig.profile.customDevices) { d in
                    ForEach(d.offeredRules.filter { t in !rig.profile.rules.contains { $0.device == t.device && $0.name == t.name } }) { t in
                        Button(t.name) { add(t) }
                    }
                }
                ForEach(rig.kinds) { k in
                    ForEach(rig.profile.offeredRules(for: k).filter { t in !rig.profile.rules.contains { $0.sameKind(as: t) } }) { t in
                        Button("\(k.title): \(t.name)") { add(t) }
                    }
                }
                Button("Program Change = set position") { add(SongRuleTemplates.programChange()) }
                Button("A CC per song (song 1 = first CC)") {
                    add(SongRule(name: "Open song n", action: .controlChangePerSong(first: 101, value: 127)))
                }
                Button("A fixed CC") { add(SongRuleTemplates.customCC()) }
            }
            Section("From a controller") {
                Button("A button or pedal \u{2192} a StageCharts action…") { controlEdit = ControlEdit(action: .pageDown, trigger: nil) }
            }
            Section("Between devices") {
                Button("Forward an input to an output…") { editingRoute = MIDIRoute() }
            }
        } label: {
            Label("Add a connection…", systemImage: "plus.circle")
        }
    }

    private func remove(_ a: StageAction, extra: Bool) {
        if extra { midi.mapping.extraBindings[a.rawValue] = nil } else { midi.mapping.bindings[a.rawValue] = nil }
    }

    private func add(_ r: SongRule) {
        var r = r
        r.id = UUID()
        rig.profile.rules.append(r)
    }
}

/// "from → to" with an optional note under it.
@available(iOS 18, macOS 14, *)
struct ConnectionRow: View {
    let from: String
    let to: String
    var note: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(from)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Text(to)
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// A controller → StageCharts connection being learned or renamed.
struct ControlEdit: Identifiable {
    let id = UUID()
    var action: StageAction
    var trigger: MIDITrigger?           // nil = new: learn one
}

/// Learn a button or pedal for a StageCharts action, and name it after the controller part.
@available(iOS 18, macOS 14, *)
struct ControlConnectionEditor: View {
    @ObservedObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var action: StageAction
    @State private var trigger: MIDITrigger?
    @State private var name = ""
    private let isNew: Bool
    /// The mapping before anything was learned here, for Cancel.
    @State private var before: MIDIMapping?

    init(midi: MIDIController, edit: ControlEdit) {
        self.midi = midi
        _action = State(initialValue: edit.action)
        _trigger = State(initialValue: edit.trigger)
        isNew = edit.trigger == nil
    }

    /// "Morningstar MC8 Switch A"… for each controller in the rig.
    private var partNames: [(device: String, names: [String])] {
        rig.kinds.compactMap { k -> (String, [String])? in
            guard let p = rig.profile.deviceProfile(k), p.kind == .controller else { return nil }
            let names = p.outputs.flatMap { port in (1...port.count).map { "\(p.name) \(port.name($0))" } }
            return (p.name, names)
        } + rig.profile.customDevices.filter { !$0.profile.outputs.isEmpty }.map { ($0.name, $0.partNames) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        Picker("StageCharts action", selection: $action) {
                            ForEach(StageAction.allCases) { Text($0.title).tag($0) }
                        }
                        HStack {
                            Text(trigger.map { "Message: \($0)" } ?? "Press Learn, then the button or pedal")
                                .foregroundStyle(trigger == nil ? .secondary : .primary)
                            Spacer()
                            Button(midi.learning == .addAction(action) ? "Listening…" : "Learn") {
                                midi.lastLearned = nil
                                midi.startLearning(.addAction(action))
                            }
                        }
                        if let n = midi.learnNotice, trigger != nil { Text(n).font(.caption).foregroundStyle(.secondary) }
                    } else {
                        LabeledContent("StageCharts action", value: action.title)
                        LabeledContent("Message", value: trigger.map { "\($0)" } ?? "")
                    }
                } footer: {
                    if isNew { Text("Scroll position and Go to section need a knob or pedal (a CC); the others take any button.") }
                }
                if trigger != nil {
                    Section {
                        TextField("Name", text: $name, prompt: Text("e.g. MC8 Switch A"))
                        ForEach(partNames, id: \.device) { d in
                            Picker("\(d.device) part", selection: Binding(get: { d.names.contains(name) ? name : "" },
                                                                          set: { if !$0.isEmpty { name = $0 } })) {
                                Text("Choose…").tag("")
                                ForEach(d.names, id: \.self) { Text($0).tag($0) }
                            }
                        }
                    } header: {
                        Text("What is it?")
                    } footer: {
                        Text("Shown in Connections in place of the bare message. Names are saved with your rig, so every device sharing the library sees them.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Learn a control" : "Control")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }.disabled(trigger == nil)
                }
            }
            .onAppear {
                before = midi.mapping
                if let t = trigger { name = rig.profile.controlNames[t.nameKey] ?? "" }
            }
            .onChange(of: midi.lastLearned) { _, t in
                guard let t, isNew else { return }
                trigger = t
                name = rig.profile.controlNames[t.nameKey] ?? name
            }
            .onChange(of: action) { _, _ in if midi.learning != nil { midi.learning = nil } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    /// A control learned here is already live: Cancel takes it back out.
    private func cancel() {
        midi.learning = nil
        if isNew, trigger != nil, let before { midi.mapping = before }
    }

    private func save() {
        midi.learning = nil
        guard let t = trigger else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        rig.profile.controlNames[t.nameKey] = n.isEmpty ? nil : n
    }
}
