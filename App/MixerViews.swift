import SwiftUI
import MixerKit

/// The hands-on board: a row of strips (name, gain, meter, fader, mute) for the chosen console,
/// on the main mix or one mix bus.
@available(iOS 17, macOS 14, *)
struct MixerPanel: View {
    @ObservedObject private var store = MixerStore.shared
    @ObservedObject private var names = MixerStore.shared.names        // the bus picker shows bus names
    var showsDone = true
    /// Docked panels close themselves through this instead of dismissing a sheet.
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var editingStrips = false
    @State private var showingAssistant = ProcessInfo.processInfo.arguments.contains("-openAssistant")   // testing
    @ObservedObject private var assistant = StreamAssistant.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.mixers.isEmpty {
                Form { MixerSetupSections() }.formStyle(.grouped)
            } else {
                if !store.isConnected {
                    HStack {
                        Image(systemName: store.status == .connecting ? "antenna.radiowaves.left.and.right" : "exclamationmark.triangle.fill")
                            .foregroundStyle(store.status == .connecting ? Color.secondary : Color.orange)
                        Text(store.statusText).font(.callout)
                        Spacer()
                        Button("Retry") { store.reconnect() }
                    }
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.orange.opacity(0.1))
                }
                strips
            }
        }
        .onAppear { store.panelOpened() }
        .onDisappear { store.panelClosed() }
        .sheet(isPresented: $editingStrips) {
            if let m = store.active { MixerStripPicker(mixer: m) }
        }
        .sheet(isPresented: $showingAssistant) { StreamAssistantView() }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 380)
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(store.mixers) { m in
                    Button { store.select(m.id) } label: {
                        if m.id == store.activeID { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(store.isConnected ? Color.green : store.status == .connecting ? Color.yellow : Color.red)
                        .frame(width: 8, height: 8)
                    Text(store.active?.name ?? "Mixer").font(.headline)
                }
            }
            .menuIndicator(store.mixers.count > 1 ? .visible : .hidden)
            .fixedSize()
            .help(store.statusText)

            if store.active != nil {
                Picker("Mix", selection: $store.layer) {
                    Text("Main mix").tag(MixerLayer.main)
                    if let m = store.active {
                        ForEach(1...max(1, m.family.count(.bus)), id: \.self) { b in
                            Text(store.busName(b)).tag(MixerLayer.bus(b))
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("Main mix, or a mix bus (e.g. an in-ear mix): on a bus the faders set each channel's send")
            }

            Spacer()

            if store.active != nil {
                Button { store.locked.toggle() } label: {
                    Label(store.locked ? "Unlock" : "Lock", systemImage: store.locked ? "lock.fill" : "lock.open")
                        .foregroundStyle(store.locked ? Color.orange : Color.primary)
                }
                .help(store.locked ? "Unlock the controls" : "Lock the controls so nothing changes by accident")
                Button { editingStrips = true } label: { Label("Choose strips", systemImage: "rectangle.split.3x1") }
                    .help("Choose which channels, buses and DCAs appear here")
                Button { showingAssistant = true } label: {
                    Label("Mix assistant", systemImage: "wand.and.stars")
                        .foregroundStyle(assistant.running ? (assistant.paused ? Color.orange : Color.green) : Color.primary)
                }
                .help("Mix assistant: balances the mix from the console's USB channels, and can keep the room under a level")
            }
            if showsDone {
                Button("Done") { if let onClose { onClose() } else { dismiss() } }.fontWeight(.semibold)
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal).padding(.vertical, 10)
    }

    private var strips: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 6) {
                ForEach(store.panelStrips) { s in
                    MixerStripView(strip: s, store: store, meters: store.meters)
                }
            }
            .padding(10)
            .frame(maxHeight: .infinity)
        }
        .disabled(store.locked || !store.isConnected)
        .overlay(alignment: .top) {
            if store.locked {
                Label("Locked", systemImage: "lock.fill")
                    .font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.orange, in: Capsule()).foregroundStyle(.white).padding(6)
            }
        }
    }
}

/// One channel strip.
@available(iOS 17, macOS 14, *)
struct MixerStripView: View {
    let strip: StripID
    @ObservedObject var store: MixerStore
    @ObservedObject var meters: MixerMeters
    /// The strip's fader, mute, gain and name.
    @ObservedObject private var live = MixerStore.shared.live

    private var faderAddress: String? { store.faderAddress(strip) }
    private var onAddress: String? { store.onAddress(strip) }
    private var isSend: Bool { if case .bus = store.layer, strip.kind.isInput { return true } else { return false } }

    var body: some View {
        VStack(spacing: 6) {
            nameplate
            gainRow
            HStack(alignment: .bottom, spacing: 4) {
                if let level = store.meter(strip) { MeterBar(db: level) }
                if let a = faderAddress {
                    MixerFader(position: Binding(get: { store.float(a) ?? 0 }, set: { store.set(a, .float($0)) }),
                               label: "\(store.name(strip)) \(isSend ? "send" : "fader")") { db in store.nudge(a, db: db) }
                }
            }
            .frame(maxHeight: .infinity)
            Text(faderAddress.flatMap { store.float($0) }.map(MixerScale.faderText) ?? "–")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            onButton
        }
        .frame(width: 82)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var nameplate: some View {
        VStack(spacing: 1) {
            let name = store.name(strip)
            Text(name).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
            // Unnamed strips (often the aux inputs) already show "Aux 1" above.
            Text(name == strip.label ? " " : strip.label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(mixerColor: store.colorCode(strip))).frame(height: 3)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var gainRow: some View {
        if let g = store.gainControl(strip), let f = store.float(g.address) {
            let db = g.isTrim ? MixerScale.trimDB(f) : MixerScale.gainDB(f)
            let step: Float = g.isTrim ? 0.5 : 1
            VStack(spacing: 2) {
                Text("\(g.isTrim ? "Trim" : "Gain") \(MixerScale.dbText(db))")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Button { store.stepGain(strip, by: -step) } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("Lower \(store.name(strip)) \(g.isTrim ? "trim" : "gain")")
                    Button { store.stepGain(strip, by: step) } label: { Image(systemName: "plus.circle") }
                        .accessibilityLabel("Raise \(store.name(strip)) \(g.isTrim ? "trim" : "gain")")
                }
                .font(.title3)
                .buttonStyle(.borderless)
            }
            .frame(height: 44)
        } else {
            // Keeps the faders lined up across strips with and without a preamp.
            Color.clear.frame(height: 44)
        }
    }

    @ViewBuilder private var onButton: some View {
        if let a = onAddress {
            let on = (store.float(a) ?? 1) != 0
            Button { store.toggleOn(a) } label: {
                Text(isSend ? (on ? "SEND" : "OFF") : "MUTE")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .foregroundStyle(isSend ? (on ? Color.white : Color.secondary) : (on ? Color.secondary : Color.white))
                    .background(isSend ? (on ? Color.green : Color.clear) : (on ? Color.clear : Color.red),
                                in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 6)
            .accessibilityLabel(isSend ? "\(store.name(strip)) send \(on ? "on" : "off")" : "\(store.name(strip)) \(on ? "on" : "muted")")
            .overlay(alignment: .topTrailing) {
                // On a bus, a channel muted on the main mix is still muted: say so.
                if isSend, store.isMuted(strip) == true {
                    Text("M").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                        .padding(2).background(.red, in: Circle()).offset(x: -2, y: -6)
                        .help("Muted on the console")
                }
            }
        }
    }
}

/// A vertical fader. Dragging moves it relative to where it was (touching it never makes it jump).
@available(iOS 17, macOS 14, *)
struct MixerFader: View {
    @Binding var position: Float
    var label: String
    var nudge: (Float) -> Void
    @State private var dragStart: Float?

    private let thumb: CGFloat = 30
    #if os(iOS)
    private static let thumbFill = Color(uiColor: .systemBackground)
    #else
    private static let thumbFill = Color(nsColor: .controlBackgroundColor)
    #endif

    var body: some View {
        GeometryReader { g in
            let travel = max(1, g.size.height - thumb)
            ZStack(alignment: .top) {
                Capsule().fill(.secondary.opacity(0.35)).frame(width: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 0 dB mark
                Rectangle().fill(.secondary).frame(width: 22, height: 1)
                    .offset(y: (1 - 0.75) * travel + thumb / 2)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Self.thumbFill)           // solid: a translucent thumb vanished on the iPhone sheet's glass
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
                    .overlay(Rectangle().fill(.primary).frame(height: 2))
                    .frame(width: 36, height: thumb)
                    .offset(y: CGFloat(1 - position) * travel)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { v in
                    let start = dragStart ?? position
                    if dragStart == nil { dragStart = start }
                    let p = start - Float(v.translation.height / travel)
                    position = (min(max(p, 0), 1) * 1023).rounded() / 1023
                }
                .onEnded { _ in dragStart = nil })
        }
        .frame(width: 40)
        .frame(minHeight: 120)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(MixerScale.faderText(position) + " dB")
        .accessibilityAdjustableAction { d in nudge(d == .increment ? 1 : -1) }
    }
}

/// An input meter, -60…0 dBFS.
@available(iOS 17, macOS 14, *)
struct MeterBar: View {
    let db: Float

    var body: some View {
        GeometryReader { g in
            let frac = CGFloat(min(1, max(0, (db + 60) / 60)))
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.2))
                RoundedRectangle(cornerRadius: 2)
                    .fill(db > -3 ? Color.red : db > -12 ? Color.yellow : Color.green)
                    .frame(height: g.size.height * frac)
            }
        }
        .frame(width: 6)
        .accessibilityHidden(true)
    }
}

/// Choose which strips the panel shows for one console.
@available(iOS 17, macOS 14, *)
struct MixerStripPicker: View {
    let mixer: SavedMixer
    @ObservedObject private var store = MixerStore.shared
    @ObservedObject private var names = MixerStore.shared.names
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [StripID] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Every channel and aux input") { chosen = SavedMixer.defaultStrips(mixer.family) }
                    Button("Clear") { chosen = [] }
                } footer: {
                    Text("Pick just the strips you touch: your instrument, vocal and monitor mix, for example. The panel shows them in console order.")
                }
                ForEach(StripKind.allCases.filter { mixer.family.count($0) > 0 }, id: \.self) { kind in
                    Section {
                        ForEach((1...mixer.family.count(kind)).map { StripID(kind, $0) }) { s in
                            Toggle(isOn: Binding(get: { chosen.contains(s) }, set: { on in
                                if on { chosen.append(s) } else { chosen.removeAll { $0 == s } }
                            })) {
                                let n = store.name(s)
                                Text(n == s.label ? s.label : "\(s.label)  ·  \(n)")
                            }
                        }
                    } header: {
                        let all = (1...mixer.family.count(kind)).map { StripID(kind, $0) }
                        let allOn = all.allSatisfy(chosen.contains)
                        HStack {
                            Text(kind.title)
                            Spacer()
                            if all.count > 1 {
                                Button(allOn ? "Hide all" : "Show all") {
                                    chosen.removeAll { $0.kind == kind }
                                    if !allOn { chosen += all }
                                }
                                .font(.caption)
                                .textCase(nil)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Strips on \(mixer.name)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let order = mixer.family.allStrips
                        store.setStrips(order.filter(chosen.contains), for: mixer.id)
                        dismiss()
                    }
                }
            }
        }
        .onAppear { chosen = mixer.shownStrips }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 520)
        #endif
    }
}

/// Settings → Mixer: the consoles StageCharts can control.
@available(iOS 17, macOS 14, *)
struct MixerSettingsSections: View {
    /// Production → Setup shows the mixers and their MIDI mappings, then (after the switchers) adding: in parts.
    var part: SettingsPart = .all
    @ObservedObject private var store = MixerStore.shared
    @State private var renaming: RenameTarget?

    @ObservedObject private var maps = DeviceMappingStore.shared

    var body: some View {
        if part != .adding, !store.mixers.isEmpty {
            Section {
                ForEach(store.mixers) { m in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name)
                            Text("\(m.host) · \(m.family.title)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { renaming = RenameTarget(id: m.id, name: m.name, kind: "mixer", isNew: false) } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Rename")
                        .accessibilityLabel("Rename \(m.name)")
                        if m.id == store.activeID {
                            Text("In use").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Use") { store.select(m.id) }
                        }
                        Button(role: .destructive) { store.remove(m.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(m.name)")
                    }
                }
            } header: {
                // The prompt hangs on one view (on the section it would be attached to every row).
                Text(part == .all ? "Connection" : "Mixers").renamePrompt($renaming) { store.rename($0, to: $1) }
            } footer: {
                Text("Open the mixer panel from the chart's toolbar (Mixer). With more than one console, switch between them at the top of the panel.")
            }
        }
        if part != .adding, !store.mixers.isEmpty || !maps.mixerButtons.isEmpty {
            DeviceMappingsSection(scope: .mixers, title: part == .all ? "MIDI mapping" : "Mixer MIDI mapping")
            DeviceMappingRecentSection(switchers: false)
        }
        if part != .devices {
            MixerSetupSections()
            Section {
            } footer: {
                Text("Works with Behringer and Midas X32 / M32 (full size, Compact, Producer and Rack) and X Air / MR (XR12, XR16, XR18, MR18). The console has no password: anyone on its network can change it, and changes here happen live, alongside anyone else mixing. Use Lock on the panel when you only want to look.")
            }
        }
    }
}

/// Which parts of a device settings page to show.
enum SettingsPart { case all, devices, adding }

/// Find consoles on the network, or add one by address.
@available(iOS 17, macOS 14, *)
struct MixerSetupSections: View {
    @ObservedObject private var store = MixerStore.shared
    @State private var searching = false
    @State private var found: [MixerDiscovery.Found]?
    @State private var name = ""
    @State private var host = ""
    @State private var family = MixerFamily.x32
    @State private var naming: RenameTarget?

    var body: some View {
        Section {
            Button {
                searching = true
                Task {
                    found = await MixerDiscovery.search()
                    searching = false
                }
            } label: {
                HStack {
                    Label("Find mixers on this network", systemImage: "magnifyingglass")
                    if searching { Spacer(); ProgressView().controlSize(.small) }
                }
            }
            .disabled(searching)
            .renamePrompt($naming) { store.rename($0, to: $1) }
            if let found {
                if found.isEmpty {
                    Text("None answered. Check this device is on the same network as the console, or add it by address below.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(found) { f in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(f.name.isEmpty ? f.model : f.name)
                            Text("\(f.model) · \(f.host)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.mixers.contains(where: { $0.host == f.host && $0.family == f.family }) {
                            Text("Added").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Add") {
                                let m = store.add(name: f.name.isEmpty ? f.model : f.name, host: f.host, family: f.family)
                                naming = RenameTarget(id: m.id, name: m.name, kind: "mixer", isNew: true)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Add a mixer")
        } footer: {
            Text("You're asked for a name when you add one. Rename it any time with the pencil.")
        }
        Section {
            TextField("Name (e.g. House X32)", text: $name)
            TextField("IP address (on the console: Setup → Network)", text: $host)
                #if os(iOS)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Picker("Console", selection: $family) {
                ForEach(MixerFamily.allCases) { Text($0.title).tag($0) }
            }
            Button("Add") {
                store.add(name: name, host: host, family: family)
                name = ""; host = ""
            }
            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("Add by address")
        }
    }
}

/// Toolbar button: a sheet on iPad / iPhone, its own window on the Mac.
@available(iOS 17, macOS 14, *)
struct MixerToolbarButton: View {
    @Binding var showing: Bool
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        Button {
            #if os(macOS)
            openWindow(id: "mixer")
            #else
            showing = true
            #endif
        } label: {
            Label("Mixer", systemImage: "slider.vertical.3")
        }
        .help("Mixer: mute, levels, gain and monitor mixes on your X32 / X Air")
    }
}
