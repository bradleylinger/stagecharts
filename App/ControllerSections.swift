import SwiftUI
import StageMIDI

/// Connections → what controllers (pedals, MIDI controllers, other apps) make StageCharts do: the listen channel,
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

    private var omni: Bool { midi.mapping.listenChannel == 0 }

    var body: some View {
        actionsSection
        setSlotsSection
        songsSection
    }

    // MARK: Actions

    private var actionsSection: some View {
        Section {
            Picker("Listen on", selection: $midi.mapping.listenChannel) {
                Text("All channels").tag(0)
                ForEach(1...16, id: \.self) { Text("Channel \($0)").tag($0) }
            }
            ForEach(StageAction.allCases) { action in
                let triggers = [(midi.mapping.bindings[action.rawValue], false), (midi.mapping.extraBindings[action.rawValue], true)]
                    .compactMap { t, extra in t.map { ($0, extra) } }
                if triggers.isEmpty {
                    HStack {
                        ConnectionRow(from: "Not mapped", to: "StageCharts: " + action.title)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Learn") { controlEdit = ControlEdit(action: action, trigger: nil) }.buttonStyle(.borderless)
                    }
                }
                ForEach(triggers, id: \.0) { t, extra in
                    HStack {
                        ConnectionRow(from: describe(t), to: "StageCharts: " + action.title)
                        Spacer()
                        Button("Edit") { controlEdit = ControlEdit(action: action, trigger: t) }.buttonStyle(.borderless)
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            if extra { midi.mapping.extraBindings[action.rawValue] = nil } else { midi.mapping.bindings[action.rawValue] = nil }
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove this connection")
                    }
                }
            }
            Button("Learn a button or pedal…", systemImage: "dot.radiowaves.left.and.right") {
                controlEdit = ControlEdit(action: .pageDown, trigger: nil)
            }
            Menu("Start from a preset…") {
                Button("OnSong-style (Note C#-2 / C-2 page, Breath CC 2 scroll)") { midi.mapping.bindings = MIDIMapping.onSongPreset }
                Button("One CC per action (CC 20–28)") { midi.mapping.bindings = MIDIMapping.ccPreset }
            }
        } header: {
            Text("Controllers \u{2192} StageCharts")
        } footer: {
            Text("Buttons, pedals and other apps that turn pages, change songs or scroll. Learn: press the button after choosing what it should do, then name it after your controller's switch (e.g. “MC8 Switch A”). Each action takes up to two. "
                 + (omni ? "Listening on all channels: each control keeps the channel it was learned on."
                         : "Everything listens on channel \(midi.mapping.listenChannel); match your controller's channel."))
        }
        .sheet(item: $controlEdit) { e in ControlConnectionEditor(midi: midi, edit: e) }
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
            Text("Controllers \u{2192} StageCharts: songs by position")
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
        } header: {
            Text("Controllers \u{2192} StageCharts: one song")
        } footer: {
            Text("For a song another app always opens with the same message (e.g. a backing-track app's song cue). Learn: pick the song, then fire the cue. Any CC, note or Program Change works.")
        }
    }

    private func songRow(_ file: SongFile) -> some View {
        let trigger = library.settings(for: file.id).midiTrigger
        return HStack {
            ConnectionRow(from: trigger.map(describe) ?? (midi.learning == .song(id: file.id) ? "Waiting for MIDI…" : "Not mapped"),
                          to: "Open " + file.song.title)
            Spacer()
            Button(midi.learning == .song(id: file.id) ? "Listening…" : "Learn") { midi.startLearning(.song(id: file.id)) }
                .buttonStyle(.borderless)
            Button("Remove", systemImage: "trash", role: .destructive) { library.setTrigger(nil, for: file.id) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove this song's message")
        }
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
