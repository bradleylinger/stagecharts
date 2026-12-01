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
    }

    private var controlRows: [ControlRow] {
        let m = midi.mapping
        var rows: [ControlRow] = []
        for a in StageAction.allCases {
            if let t = m.bindings[a.rawValue] { rows.append(.init(id: "b-" + a.rawValue, from: describe(t), to: a.title)) }
            if let t = m.extraBindings[a.rawValue] { rows.append(.init(id: "x-" + a.rawValue, from: describe(t), to: a.title)) }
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
    private func describe(_ t: MIDITrigger) -> String { t.label(showChannel: false) + channelSuffix(t.channel) }

    private var controlSection: some View {
        Section {
            if controlRows.isEmpty {
                Text("No controller is mapped to StageCharts yet.").foregroundStyle(.secondary)
            }
            ForEach(controlRows) { r in
                ConnectionRow(from: r.from, to: "StageCharts: " + r.to)
            }
            Button("Change or learn…", systemImage: "pianokeys") { open(.control) }
        } header: {
            Text("Controllers \u{2192} StageCharts")
        } footer: {
            Text("Buttons, pedals and other apps that turn pages, change songs or scroll. Learn a new one on the MIDI control page: press Learn, then the button.")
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
                ForEach(rig.kinds) { k in
                    ForEach(rig.profile.defaultRules(for: k).filter { t in !rig.profile.rules.contains { $0.sameKind(as: t) } }) { t in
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
                Button("A button or pedal \u{2192} a StageCharts action…") { open(.control) }
            }
            Section("Between devices") {
                Button("Forward an input to an output…") { editingRoute = MIDIRoute() }
            }
        } label: {
            Label("Add a connection…", systemImage: "plus.circle")
        }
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
