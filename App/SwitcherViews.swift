import SwiftUI
import SwitcherKit

/// The video switcher panel: a tab per switcher, then program / preview, transitions, keys, macros and,
/// on switchers that stream, the stream and recording.
@available(iOS 17, macOS 14, *)
struct SwitcherPanel: View {
    @ObservedObject private var store = SwitcherStore.shared
    var showsDone = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.switchers.isEmpty {
                Form { SwitcherSetupSections() }.formStyle(.grouped)
            } else if let s = store.selected {
                SwitcherControls(switcher: s)
                    .id(s.id)
            }
        }
        .onAppear { store.panelOpened() }
        .onDisappear { store.panelClosed() }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 460)
        #endif
    }

    private var header: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(store.switchers) { s in tab(s) }
                }
            }
            if !store.switchers.isEmpty {
                Button { store.locked.toggle() } label: {
                    Label(store.locked ? "Unlock" : "Lock", systemImage: store.locked ? "lock.fill" : "lock.open")
                        .foregroundStyle(store.locked ? Color.orange : Color.primary)
                }
                .labelStyle(.iconOnly)
                .help(store.locked ? "Unlock the controls" : "Lock the panel and MIDI mappings so nothing goes to air by accident (song rules still run)")
            }
            if showsDone {
                Button("Done") { dismiss() }.fontWeight(.semibold)
            }
        }
        .padding(.horizontal).padding(.vertical, 10)
    }

    private func tab(_ s: SavedSwitcher) -> some View {
        let state = store.state(s.id)
        let selected = s.id == store.selectedID
        return Button { store.selectedID = s.id } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(store.isConnected(s.id) ? Color.green : store.statuses[s.id] == .connecting ? Color.yellow : Color.red)
                    .frame(width: 8, height: 8)
                Text(s.name).font(.subheadline.weight(selected ? .semibold : .regular)).lineLimit(1)
                if state?.streaming == .streaming { badge("LIVE", .red) }
                if state?.recording == .recording { badge("REC", .red) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(store.statusText(s.id))
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
            .background(color, in: Capsule()).foregroundStyle(.white)
    }
}

/// One switcher's controls.
@available(iOS 17, macOS 14, *)
private struct SwitcherControls: View {
    let switcher: SavedSwitcher
    @ObservedObject private var store = SwitcherStore.shared
    @State private var confirmStream: Bool?
    @State private var confirmStopRecording = false

    private var id: UUID { switcher.id }

    var body: some View {
        if let state = store.state(id), store.isConnected(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(0..<max(1, state.mixEffects), id: \.self) { me in mixEffect(me, state) }
                    if !state.usedMacros.isEmpty { macros(state) }
                    if state.streaming != nil || state.recording != nil { streamAndRecord(state) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(store.locked)
            .overlay(alignment: .top) {
                if store.locked {
                    Label("Locked", systemImage: "lock.fill")
                        .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(.orange, in: Capsule()).foregroundStyle(.white).padding(6)
                }
            }
            .confirmationDialog(confirmStream == true ? "Start streaming from \(switcher.name)?" : "End the stream on \(switcher.name)?",
                                isPresented: Binding(get: { confirmStream != nil }, set: { if !$0 { confirmStream = nil } }),
                                titleVisibility: .visible) {
                if confirmStream == true {
                    Button("Go live") { store.setStreaming(id, true) }
                } else {
                    Button("End stream", role: .destructive) { store.setStreaming(id, false) }
                }
            } message: {
                Text(confirmStream == true ? "It streams to the service and key set up in ATEM Software Control." : "Viewers will see the stream end.")
            }
            .confirmationDialog("Stop recording on \(switcher.name)?", isPresented: $confirmStopRecording, titleVisibility: .visible) {
                Button("Stop recording", role: .destructive) { store.setRecording(id, false) }
            }
        } else {
            VStack(spacing: 12) {
                if store.statuses[id] == .connecting || store.statuses[id] == .connected {
                    ProgressView()
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").font(.title).foregroundStyle(.orange)
                }
                Text(store.statusText(id)).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Text(switcher.host).font(.caption).foregroundStyle(.secondary)
                if let note = store.movedNote { Text(note).font(.caption).multilineTextAlignment(.center).foregroundStyle(.orange) }
                Button("Retry") { store.reconnect(id) }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Program / preview and transitions

    private func mixEffect(_ me: Int, _ s: ATEMState) -> some View {
        let inputs = s.switchableInputs(me: me)
        return VStack(alignment: .leading, spacing: 8) {
            if s.mixEffects > 1 { Text("M/E \(me + 1)").font(.headline) }
            bus("Program", inputs, active: s.program[me], color: .red) { store.program(id, me: me, source: $0) }
            bus("Preview", inputs, active: s.preview[me], color: .green) { store.preview(id, me: me, source: $0) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    control("CUT") { store.cut(id, me: me) }
                    control("AUTO") { store.auto(id, me: me) }
                    let ftb = s.fadeToBlack[me]
                    control("FTB", lit: ftb?.fullyBlack == true || ftb?.inTransition == true, color: .red) { store.fadeToBlack(id, me: me) }
                        .help("Fade to black, or back up from black")
                    ForEach(0..<(s.keyers[me] ?? 0), id: \.self) { k in
                        control("KEY \(k + 1)", lit: s.upstreamKeys[.init(me: me, key: k)] == true, color: .red) {
                            store.toggleUpstreamKey(id, me: me, key: k)
                        }
                        .help("Upstream key \(k + 1) on / off air")
                    }
                    if me == 0 {
                        ForEach(0..<s.downstreamKeyers, id: \.self) { k in
                            let dsk = s.downstreamKeys[k]
                            control("DSK \(k + 1)", lit: dsk?.onAir == true || dsk?.inTransition == true, color: .red) {
                                store.autoDownstreamKey(id, k)
                            }
                            .help("Downstream key \(k + 1): mixes on / off at its own rate")
                        }
                    }
                }
            }
        }
    }

    private func bus(_ title: String, _ inputs: [ATEMState.Input], active: Int?, color: Color, pick: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(inputs) { i in
                        Button { pick(i.id) } label: {
                            Text(i.name)
                                .font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                                .frame(width: 92, height: 44)
                                .background(i.id == active ? color : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                                .foregroundStyle(i.id == active ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(i.id == active ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func control(_ title: String, lit: Bool = false, color: Color = .accentColor, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout.bold())
                .frame(minWidth: 64, minHeight: 40)
                .padding(.horizontal, 6)
                .background(lit ? color : Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(lit ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: Macros

    private func macros(_ s: ATEMState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Macros").font(.headline)
                Spacer()
                if s.macroWaiting { Button("Continue") { store.continueMacro(id) } }
                if s.runningMacro != nil { Button("Stop", role: .destructive) { store.stopMacro(id) } }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(s.usedMacros, id: \.index) { m in
                    let running = s.runningMacro == m.index
                    Button { store.runMacro(id, m.index) } label: {
                        VStack(spacing: 2) {
                            Text(m.macro.name.isEmpty ? "Macro \(m.index + 1)" : m.macro.name).font(.callout.weight(.medium)).lineLimit(2)
                            Text("\(m.index + 1)").font(.caption2).foregroundStyle(running ? Color.white.opacity(0.8) : Color.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 6)
                        .background(running ? Color.orange : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(running ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .help(m.macro.description)
                }
            }
        }
    }

    // MARK: Stream and record

    private func streamAndRecord(_ s: ATEMState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stream & record").font(.headline)
            if let st = s.streaming {
                HStack {
                    Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(st == .streaming ? Color.red : Color.secondary)
                    Text(streamText(st, error: s.streamingError))
                    Spacer()
                    switch st {
                    case .idle: Button("Go live…") { confirmStream = true }.buttonStyle(.borderedProminent).tint(.red)
                    case .streaming, .connecting: Button("End stream…", role: .destructive) { confirmStream = false }.buttonStyle(.bordered)
                    case .stopping: ProgressView().controlSize(.small)
                    }
                }
            }
            if let rec = s.recording {
                HStack {
                    Image(systemName: "record.circle").foregroundStyle(rec == .recording ? Color.red : Color.secondary)
                    Text(recordText(rec, problem: s.recordingProblem))
                    Spacer()
                    switch rec {
                    case .idle: Button("Record") { store.setRecording(id, true) }.buttonStyle(.bordered)
                            .disabled(s.recordingProblem == "No disk")
                    case .recording: Button("Stop recording…", role: .destructive) { confirmStopRecording = true }.buttonStyle(.bordered)
                    case .stopping: ProgressView().controlSize(.small)
                    }
                }
            }
        }
    }

    private func streamText(_ s: ATEMState.Streaming, error: Bool) -> String {
        let t: String
        switch s {
        case .idle: t = "Not streaming"
        case .connecting: t = "Connecting to the streaming service…"
        case .streaming: t = "Live"
        case .stopping: t = "Ending the stream…"
        }
        return error ? t + " (the switcher reports a problem)" : t
    }

    private func recordText(_ r: ATEMState.Recording, problem: String?) -> String {
        switch r {
        case .idle: return problem.map { "Not recording · \($0)" } ?? "Not recording"
        case .recording: return problem.map { "Recording · \($0)" } ?? "Recording"
        case .stopping: return "Stopping…"
        }
    }
}

// MARK: - Settings

/// Settings → Video switchers.
@available(iOS 17, macOS 14, *)
struct SwitcherSettingsSections: View {
    /// Production → Setup shows the switchers and their MIDI mappings, then adding: in parts.
    var part: SettingsPart = .all
    @ObservedObject private var store = SwitcherStore.shared
    @ObservedObject private var maps = DeviceMappingStore.shared
    @State private var renaming: RenameTarget?

    var body: some View {
        if part != .adding, !store.switchers.isEmpty {
            Section {
                ForEach(store.switchers) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name)
                            Text(store.state(s.id).map { "\(s.host) · \($0.productName)" } ?? s.host)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { renaming = RenameTarget(id: s.id, name: s.name, kind: "switcher", isNew: false) } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Rename")
                        .accessibilityLabel("Rename \(s.name)")
                        Button(role: .destructive) { store.remove(s.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(s.name)")
                    }
                }
                .onMove { store.move(from: $0, to: $1) }
            } header: {
                // The prompt hangs on one view (on the section it would be attached to every row).
                Text(part == .all ? "Connection" : "Switchers").renamePrompt($renaming) { store.rename($0, to: $1) }
            } footer: {
                Text("Open the switcher panel from the chart's toolbar (Video switchers). Each switcher gets a tab, in this order. Name them for their job, e.g. “Cameras”, “Stream: YouTube”.")
            }
        }
        if part != .adding, !store.switchers.isEmpty {
            if #available(iOS 18, macOS 14, *) {
                SongRulesSection(switchersOnly: true, title: part == .all ? nil : "Switchers: sent when a song opens")
            }
        }
        if part != .adding, !store.switchers.isEmpty || !maps.switcherButtons.isEmpty {
            DeviceMappingsSection(scope: .switchers, title: part == .all ? "MIDI mapping" : "Switcher MIDI mapping")
            DeviceMappingRecentSection(mixers: false)
        }
        if part != .devices {
            SwitcherSetupSections()
            Section {
            } footer: {
                Text("Works with Blackmagic ATEM switchers (ATEM Mini family, Television Studio, Production Studio, Constellation, SDI). Changes happen live, alongside ATEM Software Control and anyone else at the switcher. Use Lock on the panel when you only want to watch: it blocks the panel and MIDI mappings, not song rules.")
            }
        }
    }
}

/// Find switchers on the network, or add one by address.
@available(iOS 17, macOS 14, *)
struct SwitcherSetupSections: View {
    @ObservedObject private var store = SwitcherStore.shared
    @State private var searching = false
    @State private var found: [ATEMDiscovery.Found]?
    @State private var name = ""
    @State private var host = ""
    @State private var naming: RenameTarget?

    var body: some View {
        Section {
            Button {
                searching = true
                Task {
                    found = await ATEMDiscovery.search()
                    searching = false
                }
            } label: {
                HStack {
                    Label("Find switchers on this network", systemImage: "magnifyingglass")
                    if searching { Spacer(); ProgressView().controlSize(.small) }
                }
            }
            .disabled(searching)
            .renamePrompt($naming) { store.rename($0, to: $1) }
            if let found {
                if found.isEmpty {
                    Text("None answered. Check this device is on the same network as the switchers, or add one by address below.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(found) { f in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(f.product)
                            Text(f.host).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.switchers.contains(where: { $0.host == f.host }) {
                            Text("Added").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Add") {
                                store.add(name: f.product, host: f.host)
                                if let s = store.switchers.first(where: { $0.host == f.host }) {
                                    naming = RenameTarget(id: s.id, name: s.name, kind: "switcher", isNew: true)
                                }
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Add a switcher")
        } footer: {
            Text("You're asked for a name when you add one. Rename it any time with the pencil.")
        }
        Section {
            TextField("Name (e.g. Cameras)", text: $name)
            TextField("IP address (ATEM Setup → Configure)", text: $host)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("Add") {
                store.add(name: name, host: host)
                name = ""; host = ""
            }
            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("Add by address")
        }
    }
}

/// Toolbar button, shown once a switcher is added: a sheet on iPad / iPhone, its own window on the Mac.
@available(iOS 17, macOS 14, *)
struct SwitcherToolbarButton: View {
    @Binding var showing: Bool
    @ObservedObject private var store = SwitcherStore.shared
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        if !store.switchers.isEmpty {
            Button {
                #if os(macOS)
                openWindow(id: "switcher")
                #else
                showing = true
                #endif
            } label: {
                Label("Video switchers", systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(store.anyLive ? Color.red : Color.primary)
            }
            .help("Video switchers: cameras, keys, macros and streaming on your ATEM switchers")
        }
    }
}

extension View {
    /// iPad: a page-sized sheet, room for eight inputs a row.
    @available(iOS 17, macOS 14, *)
    @ViewBuilder func switcherSheetSizing() -> some View {
        #if os(iOS)
        if #available(iOS 18, *) { self.presentationSizing(.page) } else { self.presentationDetents([.large]) }
        #else
        self
        #endif
    }
}
