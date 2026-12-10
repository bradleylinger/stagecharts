import SwiftUI
import StageMIDI

/// Rig → MIDI mapping: every control (a pedal, an MC8 switch, a knob, another app's message) and what it does, whether
/// that's in StageCharts, on a mixer or on a switcher. One Add menu picks the device first, then the action and Learn.
@available(iOS 18, macOS 14, *)
struct MIDIMappingView: View {
    @ObservedObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @ObservedObject private var mixers = MixerStore.shared
    @ObservedObject private var switchers = SwitcherStore.shared
    @State private var controlEdit: ControlEdit?
    @State private var editing: DeviceMappingTarget?

    var body: some View {
        let devices = MappedDevice.all
        Section {
            Text("What each button, pedal and knob on your MIDI controllers does: in StageCharts, on a mixer, a video switcher or ProPresenter. Choose what to control, then press Learn and the control. These belong to this device, so each iPad or Mac answers only the controllers that reach it; Rig → Export takes them to another.")
                .font(.callout).foregroundStyle(.secondary)
            Menu {
                Button("StageCharts…", systemImage: "music.note.list") { controlEdit = ControlEdit(action: .pageDown, trigger: nil) }
                let here = devices.filter(\.isSetUpHere)
                if !here.isEmpty {
                    Section("Mixers, switchers and ProPresenter") {
                        ForEach(here) { d in
                            Button(d.name + "…", systemImage: d.icon) { editing = DeviceMappingTarget(id: d.addMapping()) }
                        }
                    }
                }
            } label: {
                Label("Map a control…", systemImage: "plus.circle")
            }
            // On one view: on the section it would be attached to every row.
            .sheet(item: $controlEdit) { e in ControlConnectionEditor(midi: midi, edit: e) }
            .sheet(item: $editing) { t in DeviceMappingEditor(id: t.id) }
            #if DEBUG
            .onAppear {     // testing: -mapControlTo <device name> picks it from Map a control
                let a = ProcessInfo.processInfo.arguments
                guard let i = a.firstIndex(of: "-mapControlTo"), i + 1 < a.count,
                      let d = MappedDevice.all.first(where: { $0.name == a[i + 1] && $0.isSetUpHere }) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { editing = DeviceMappingTarget(id: d.addMapping()) }
            }
            #endif
        }
        ControllerSections(midi: midi, part: .actions)
        ForEach(devices) { d in DeviceMappingsSection(scope: .device(d)) }
        if devices.isEmpty {
            Section {
            } footer: {
                Text("To map controls to a mixer, a video switcher or ProPresenter, add it under Devices first (Add device…).")
            }
        }
        ControllerSections(midi: midi, part: .songs)
        DeviceMappingRecentSection()
    }
}

/// MIDI mapping → what controllers (pedals, MIDI controllers, other apps) make StageCharts do: the listen channel,
/// every action with its controls, set-list position CCs, Program Change and songs with their own message.
@available(iOS 18, macOS 14, *)
struct ControllerSections: View {
    @EnvironmentObject var library: SongLibrary
    @ObservedObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @State private var controlEdit: ControlEdit?
    @State private var pickingSong = false
    @State private var songSearch = ""
    @State private var pendingSongRow: String?
    @State private var typingSong: SongFile?

    private var omni: Bool { midi.mapping.listenChannel == 0 }

    /// The page puts the mixers and switchers between the actions and the songs.
    enum Part { case actions, songs }
    var part: Part

    var body: some View {
        switch part {
        case .actions: actionsSection
        case .songs:
            setSlotsSection
            songsSection
        }
    }

    // MARK: Actions

    private var actionsSection: some View {
        Section {
            Picker("Listen on", selection: $midi.mapping.listenChannel) {
                Text("All channels").tag(0)
                ForEach(1...16, id: \.self) { Text("Channel \($0)").tag($0) }
            }
            // Only what's mapped: Map a control adds one (it picks the action).
            if !StageAction.allCases.contains(where: { midi.mapping.bindings[$0.rawValue] != nil || midi.mapping.extraBindings[$0.rawValue] != nil }) {
                Text("Nothing mapped yet.").foregroundStyle(.secondary)
            }
            ForEach(StageAction.allCases) { action in
                let triggers = [(midi.mapping.bindings[action.rawValue], false), (midi.mapping.extraBindings[action.rawValue], true)]
                    .compactMap { t, extra in t.map { ($0, extra) } }
                ForEach(triggers, id: \.0) { t, extra in
                    let name = rig.profile.controlNames[t.nameKey] ?? ""
                    MappingRow(title: name.isEmpty ? action.title : name, detail: "StageCharts: " + action.title,
                               message: t.label(showChannel: omni),
                               edit: { controlEdit = ControlEdit(action: action, trigger: t) },
                               remove: { if extra { midi.mapping.extraBindings[action.rawValue] = nil } else { midi.mapping.bindings[action.rawValue] = nil } })
                }
            }
            Button("Map a control to StageCharts…", systemImage: "dot.radiowaves.left.and.right") {
                controlEdit = ControlEdit(action: .pageDown, trigger: nil)
            }
            // On one view: on the section it would be attached to every row.
            .sheet(item: $controlEdit) { e in ControlConnectionEditor(midi: midi, edit: e) }
            Menu("Start from a preset…") {
                Button("OnSong-style (Note C#-2 / C-2 page, Breath CC 2 scroll)") { midi.mapping.bindings = MIDIMapping.onSongPreset }
                Button("One CC per action (CC 20–28)") { midi.mapping.bindings = MIDIMapping.ccPreset }
            }
        } header: {
            Label("StageCharts", systemImage: "music.note.list")
        } footer: {
            Text("Buttons, pedals and other apps that turn pages, change songs or scroll. Learn: press the button after choosing what it should do, then name it after your controller's switch (e.g. “MC8 Switch A”). Each action takes up to two. "
                 + (omni ? "Listening on all channels: each control keeps the channel it was learned on."
                         : "Everything listens on channel \(midi.mapping.listenChannel); match your controller's channel."))
        }
    }

    private func describe(_ t: MIDITrigger) -> String {
        let message = t.label(showChannel: omni)
        guard let name = rig.profile.controlNames[t.nameKey], !name.isEmpty else { return message }
        return "\(name) (\(message))"
    }

    // MARK: Set list positions

    private var setSlotsSection: some View {
        Section {
            Toggle("CCs open songs by set position", isOn: $midi.mapping.setSlotsEnabled)
            if midi.mapping.setSlotsEnabled {
                Stepper(value: $midi.mapping.setSlotFirstCC, in: 0...(128 - midi.mapping.setSlotCount)) {
                    LabeledContent("Song 1", value: "CC \(midi.mapping.setSlotFirstCC)")
                }
                Stepper(value: $midi.mapping.setSlotCount, in: 1...30) {
                    LabeledContent("Number of songs", value: "\(midi.mapping.setSlotCount)")
                }
            }
            Toggle("Program Change n opens song n of the set", isOn: $midi.mapping.programChangeSelectsSong)
        } header: {
            Text("StageCharts: songs by set position")
        } footer: {
            let m = midi.mapping
            Text("With a set loaded, CC \(m.setSlotFirstCC)–\(min(127, m.setSlotFirstCC + m.setSlotCount - 1)) open songs 1–\(m.setSlotCount) of that set, so your controller or DAW never needs remapping week to week. These come before songs' own messages below.")
        }
    }

    // MARK: Songs with their own message

    private var songsSection: some View {
        Section {
            let mapped = library.songs.filter {
                library.settings(for: $0.id).midiTrigger != nil || midi.learning == .song(id: $0.id) || pendingSongRow == $0.id
            }
            ForEach(mapped) { file in songRow(file) }
            Button("Give a song its own message…", systemImage: "plus.circle") { pickingSong = true }
                .sheet(isPresented: $pickingSong) { songPicker }
                .sheet(item: $typingSong) { file in songTyping(file) }
                .learnConflictAlert(midi) { if case .song = $0.target { return true }; return false }
        } header: {
            Text("StageCharts: songs with their own message")
        } footer: {
            Text("For a song another app always opens with the same message (e.g. a backing-track app's song cue). Learn: pick the song, then fire the cue. Any CC, note or Program Change works.")
        }
    }

    private func songRow(_ file: SongFile) -> some View {
        let trigger = library.settings(for: file.id).midiTrigger
        return HStack {
            ConnectionRow(from: trigger.map(describe) ?? (midi.learning == .song(id: file.id) ? "Waiting for MIDI…" : "No MIDI yet"),
                          to: "Open " + file.song.title)
            Spacer()
            Button(midi.learning == .song(id: file.id) ? "Listening…" : "Learn") { midi.startLearning(.song(id: file.id)) }
                .buttonStyle(.borderless)
            Button("Type…") { typingSong = file }.buttonStyle(.borderless).help("Type in the message instead of learning it")
            Button("Remove", systemImage: "trash", role: .destructive) { library.setTrigger(nil, for: file.id) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove this song's message")
        }
    }

    /// Type in a song's message (its cue app isn't here to fire it).
    private func songTyping(_ file: SongFile) -> some View {
        NavigationStack {
            Form {
                Section {
                    MIDIEntryFields(initial: library.settings(for: file.id).midiTrigger, showsChannel: omni,
                                    defaultChannel: max(1, midi.mapping.listenChannel), startsOpen: true) { m in
                        typingSong = nil
                        // After the sheet has gone, so a "this is already used" question can show.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { midi.enter(m, for: .song(id: file.id)) }
                    }
                } footer: {
                    Text("The message another app sends to open this song, e.g. a backing-track app's song cue.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(file.song.title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { typingSong = nil } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #endif
    }

    private var songPicker: some View {
        NavigationStack {
            List(library.songs.filter { songSearch.isEmpty || $0.song.title.localizedCaseInsensitiveContains(songSearch) }) { file in
                Button {
                    pickingSong = false
                    songSearch = ""
                    midi.startLearning(.song(id: file.id))
                    pendingSongRow = file.id
                } label: {
                    HStack {
                        Text(file.song.title).foregroundStyle(.primary)
                        Spacer()
                        if let t = library.settings(for: file.id).midiTrigger {
                            Text(t.label(showChannel: omni)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .searchable(text: $songSearch, prompt: "Search songs")
            .navigationTitle("Pick a song, then fire its message")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pickingSong = false } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}
