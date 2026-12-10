import SwiftUI
import ProPresenterKit

/// Rig → ProPresenter (and Production → Setup): the ProPresenters this device talks to, what each is showing,
/// buttons to try, MIDI mappings, and adding one.
@available(iOS 17, macOS 14, *)
struct ProPresenterSettingsSections: View {
    var part: SettingsPart = .all
    @ObservedObject private var store = ProPresenterStore.shared
    @ObservedObject private var maps = DeviceMappingStore.shared
    @State private var editing: SavedProPresenter?

    var body: some View {
        if part != .adding, !store.computers.isEmpty {
            Section {
                ForEach(store.computers) { c in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.name)
                            Text("\(c.host):\(String(c.port)) · \(store.statusText(c.id))").font(.caption)
                                .foregroundStyle(store.isConnected(c.id) ? Color.secondary : Color.orange)
                        }
                        Spacer()
                        if !store.isConnected(c.id) {
                            Button { store.reconnect(c.id) } label: { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.borderless).help("Try again").accessibilityLabel("Reconnect \(c.name)")
                        }
                        Button { editing = c } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help("Change").accessibilityLabel("Change \(c.name)")
                        Button(role: .destructive) { store.remove(c.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(c.name)")
                    }
                }
            } header: {
                Text(part == .all ? "Connection" : "ProPresenter")
                    // On one view: on the section it would be attached to every row.
                    .sheet(item: $editing) { c in ProPresenterEditor(computer: c) }
            } footer: {
                Text("StageCharts stays connected while it's open and reconnects by itself. Connecting doesn't change what's on anyone's screen.")
            }
            ForEach(store.computers.filter { store.isConnected($0.id) }) { c in
                ProPresenterNowShowing(computer: c, live: store.live)
            }
            ProPresenterFollowSection()
        }
        if part != .adding, !store.computers.isEmpty || !maps.proPresenterButtons.isEmpty {
            DeviceMappingsSection(scope: .proPresenters, title: part == .all ? "MIDI mapping" : "ProPresenter MIDI mapping")
            if !store.recent.isEmpty {
                Section("Recently sent to ProPresenter") {
                    ForEach(Array(store.recent.prefix(12).enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()) }
                }
            }
        }
        if part != .devices {
            ProPresenterAddSection()
        }
    }
}

/// What one ProPresenter is showing, and buttons to try. Watches only the live status, so slide changes redraw
/// this and nothing else.
@available(iOS 17, macOS 14, *)
private struct ProPresenterNowShowing: View {
    let computer: SavedProPresenter
    @ObservedObject var live: ProPresenterLive

    private var status: PPStatus { live.statuses[computer.id] ?? PPStatus() }

    var body: some View {
        Section {
            if let p = status.presentation {
                LabeledContent("Presentation", value: p.name.isEmpty ? "Untitled" : p.name)
                if let g = status.groupName, !g.isEmpty { LabeledContent("Section", value: g) }
                if let i = status.slideIndex { LabeledContent("Slide", value: "\(i + 1) of \(p.slideCount)") }
            } else {
                Text("Nothing showing").foregroundStyle(.secondary)
            }
            if let t = status.text?.nilIfBlank {
                Text(t).font(.callout).lineLimit(3)
            }
            if let n = status.nextText?.nilIfBlank {
                Text("Next: " + n).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Button("Previous", systemImage: "chevron.left") { run(.previous) }
                Button("Next", systemImage: "chevron.right") { run(.next) }
                Spacer()
                Button("Clear slide", systemImage: "xmark.rectangle") { run(.clear(.slide)) }
            }
            .buttonStyle(.bordered)
        } header: {
            Text("On \(computer.name)'s screen")
        }
    }

    private func run(_ c: PPCommand) { ProPresenterStore.shared.perform(c, on: computer.name, label: "Button") }
}

private extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

/// StageCharts and ProPresenter keeping together: off, or which ProPresenter and who leads; what it matched; and
/// choosing the song for a presentation (or the presentation for a song) when the names differ.
@available(iOS 17, macOS 14, *)
private struct ProPresenterFollowSection: View {
    @ObservedObject private var store = ProPresenterStore.shared
    @ObservedObject private var follow = ProPresenterFollow.shared
    @State private var linking: LinkTarget?
    @State private var choosing: ChooseTarget?

    struct LinkTarget: Identifiable { let presentation: String; var id: String { presentation } }
    struct ChooseTarget: Identifiable { let songID: String; let title: String; var id: String { songID } }

    var body: some View {
        Section {
            Picker("Keep together with", selection: $follow.computerID) {
                Text("Off").tag(UUID?.none)
                ForEach(store.computers) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            if follow.computerID != nil {
                Picker("Who leads", selection: $follow.direction) {
                    ForEach(ProPresenterFollow.Direction.allCases) { Text($0.title).tag($0) }
                }
                if follow.isFollowing { followRows } else { leadRows }
            }
        } header: {
            Text("ProPresenter and StageCharts")
                .sheet(item: $linking) { t in ProPresenterLinkSheet(presentation: t.presentation) }
                .sheet(item: $choosing) { t in ProPresenterChooseSheet(songID: t.songID, title: t.title) }
        } footer: {
            Text(follow.isLeading
                 ? "For services without a lyrics operator. When a song opens here, its presentation (found by title, or the one you choose) is made ready in ProPresenter without going on screen; each section a musician moves to with a section pedal, the keys or the buttons goes on screen. Scrolling alone doesn't change slides. Turn this on for one device only, usually the leader's."
                 : "Off unless turned on, separately on each device. StageCharts following: this device opens the song ProPresenter is showing (from the loaded set if it's there) and moves to the section on screen when it changes; between changes you can scroll freely. Songs are found by title: for a presentation named differently, choose its song once and every device sharing the library knows it. On the band leader's device the band follows too.")
        }
    }

    @ViewBuilder private var followRows: some View {
        Toggle("Also go to the section on screen", isOn: $follow.followsSections)
        if let s = follow.showing {
            LabeledContent("Showing", value: s.presentation)
            if let t = s.songTitle {
                LabeledContent("Song", value: s.linked ? "\(t) (chosen)" : t)
                if let sec = s.section {
                    LabeledContent("Section", value: sec)
                } else if let g = s.group, !g.trimmingCharacters(in: .whitespaces).isEmpty {
                    LabeledContent("Section", value: "\(g) isn't in the chart")
                }
            } else {
                Text("No song's title matches “\(s.presentation)”.").foregroundStyle(.orange)
            }
            Button(s.songTitle == nil ? "Choose its song…" : "Choose a different song…") {
                linking = LinkTarget(presentation: s.presentation)
            }
            if s.linked {
                Button("Go back to matching by title", role: .destructive) { follow.link(presentation: s.presentation, to: nil) }
            }
        } else {
            Text("Nothing showing in ProPresenter").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var leadRows: some View {
        Toggle("Show the first slide when a song opens", isOn: $follow.showsFirstSlide)
        if let l = follow.leading {
            LabeledContent("Song", value: l.songTitle)
            if !l.looked {
                Text("Looking in ProPresenter…").foregroundStyle(.secondary)
            } else if let name = l.presentationName {
                LabeledContent("Presentation", value: l.linkName != nil && PPMatch.normalized(l.linkName!) == PPMatch.normalized(name) ? "\(name) (chosen)" : name)
                if let sec = l.section { LabeledContent("On screen", value: sec) }
            } else {
                Text(l.linkName.map { "ProPresenter has no presentation named “\($0)”." } ?? "No presentation in ProPresenter matches “\(l.songTitle)”.")
                    .foregroundStyle(.orange)
            }
            if l.looked {
                Button(l.presentationName == nil ? "Choose its presentation…" : "Choose a different presentation…") {
                    choosing = ChooseTarget(songID: l.songID, title: l.songTitle)
                }
                if l.linkName != nil {
                    Button("Go back to matching by title", role: .destructive) { follow.choosePresentation(nil, for: l.songID) }
                }
            }
        } else if let id = follow.computerID, !store.isConnected(id) {
            Text("Waiting for ProPresenter to connect").foregroundStyle(.secondary)
        } else {
            Text("Open a song and its presentation gets ready here.").foregroundStyle(.secondary)
        }
    }
}

/// Choosing the ProPresenter presentation for a song.
@available(iOS 17, macOS 14, *)
private struct ProPresenterChooseSheet: View {
    let songID: String
    let title: String
    @ObservedObject private var follow = ProPresenterFollow.shared
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var shown: [PPItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? follow.presentations : follow.presentations.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List(shown, id: \.id) { p in
                Button(p.name) {
                    follow.choosePresentation(p.name, for: songID)
                    dismiss()
                }
            }
            .overlay { if follow.presentations.isEmpty { Text("ProPresenter didn't list any presentations.").foregroundStyle(.secondary) } }
            .searchable(text: $search, prompt: "Find a presentation")
            .navigationTitle("Presentation for “\(title)”")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

/// Choosing the song a ProPresenter presentation is.
@available(iOS 17, macOS 14, *)
private struct ProPresenterLinkSheet: View {
    let presentation: String
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var songs: [(id: String, title: String)] {
        let all = ProPresenterFollow.shared.songChoices
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack {
            List(songs, id: \.id) { s in
                Button(s.title) {
                    ProPresenterFollow.shared.link(presentation: presentation, to: s.id)
                    dismiss()
                }
            }
            .searchable(text: $search, prompt: "Find a song")
            .navigationTitle("Song for “\(presentation)”")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

/// Add a ProPresenter by its address, as ProPresenter shows it under Settings → Network.
@available(iOS 17, macOS 14, *)
private struct ProPresenterAddSection: View {
    @ObservedObject private var store = ProPresenterStore.shared
    @State private var name = ""
    @State private var host = ""
    @State private var port = ""
    @State private var flavor = PPFlavor.auto
    @State private var password = ""

    var body: some View {
        Section {
            TextField("Name (e.g. Lyrics Mac)", text: $name)
            TextField("IP address (ProPresenter: Settings → Network)", text: $host)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.numbersAndPunctuation)
                #endif
            TextField("Port (shown next to the address)", text: $port)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Picker("Version", selection: $flavor) {
                ForEach(PPFlavor.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            SecureField("Remote password (not needed for 7.9 or later)", text: $password)
            Button("Add", systemImage: "plus.circle") {
                store.add(name: name.trimmingCharacters(in: .whitespaces), host: host, port: Int(port) ?? 0, flavor: flavor, password: password)
                name = ""; host = ""; port = ""; password = ""; flavor = .auto
            }
            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || !(1...65535).contains(Int(port) ?? 0))
        } header: {
            Text("Add ProPresenter")
        } footer: {
            Text("In ProPresenter, open Settings → Network and turn Network on; the address and port are shown there. ProPresenter 7.9 and later (including 17 and up) need nothing else. ProPresenter 6 and 7.0–7.8: also turn on ProPresenter Remote, with Controller and a password, and enter that password here. ProPresenter sends that password unencrypted, so use a password only for this. Works with ProPresenter 6, 7 and the current versions (17 and up) on a Mac or Windows PC on the same network.")
        }
    }
}

/// Change a ProPresenter's address, version or password.
@available(iOS 17, macOS 14, *)
private struct ProPresenterEditor: View {
    @State var computer: SavedProPresenter
    @State private var port: String
    @State private var password = ""
    @Environment(\.dismiss) private var dismiss

    init(computer: SavedProPresenter) {
        _computer = State(initialValue: computer)
        _port = State(initialValue: String(computer.port))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $computer.name)
                    TextField("IP address", text: $computer.host).autocorrectionDisabled()
                    TextField("Port", text: $port)
                    Picker("Version", selection: $computer.flavor) {
                        ForEach(PPFlavor.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    SecureField("New Remote password (blank keeps the old one)", text: $password)
                } footer: {
                    Text("Renaming it doesn't change its MIDI mappings, which use the name: rename them too, or keep the name.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(computer.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        computer.port = Int(port) ?? computer.port
                        ProPresenterStore.shared.update(computer, password: password.isEmpty ? nil : password)
                        dismiss()
                    }
                    .disabled(computer.host.isEmpty || !(1...65535).contains(Int(port) ?? 0))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 360)
        #endif
    }
}

/// What a MIDI mapping does in ProPresenter.
@available(iOS 17, macOS 14, *)
struct ProPresenterCommandFields: View {
    let computer: String
    @Binding var command: PPCommand
    @ObservedObject private var store = ProPresenterStore.shared

    enum Kind: String, CaseIterable, Identifiable {
        case next, previous, clear, stageMessage, hideStageMessage, look, macro
        var id: String { rawValue }
        var title: String {
            switch self {
            case .next: return "Next slide"
            case .previous: return "Previous slide"
            case .clear: return "Clear"
            case .stageMessage: return "Show a stage message"
            case .hideStageMessage: return "Hide the stage message"
            case .look: return "Change the look (7)"
            case .macro: return "Run a macro (7)"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding(get: {
            switch command {
            case .next: return .next
            case .previous: return .previous
            case .clear: return .clear
            case .stageMessage: return .stageMessage
            case .hideStageMessage: return .hideStageMessage
            case .look: return .look
            case .macro: return .macro
            }
        }, set: { k in
            switch k {
            case .next: command = .next
            case .previous: command = .previous
            case .clear: command = .clear(.slide)
            case .stageMessage: command = .stageMessage("")
            case .hideStageMessage: command = .hideStageMessage
            case .look: command = .look(items(look: true).first?.name ?? "")
            case .macro: command = .macro(items(look: false).first?.name ?? "")
            }
        })
    }

    private func items(look: Bool) -> [PPItem] {
        guard let c = store.computer(named: computer) else { return [] }
        return (look ? store.looks[c.id] : store.macros[c.id]) ?? []
    }

    var body: some View {
        Picker("Do", selection: kind) {
            ForEach(Kind.allCases) { Text($0.title).tag($0) }
        }
        switch command {
        case .clear(let layer):
            Picker("What", selection: Binding(get: { layer }, set: { command = .clear($0) })) {
                ForEach(PPClearLayer.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        case .stageMessage(let text):
            TextField("Message for the stage screens", text: Binding(get: { text }, set: { command = .stageMessage($0) }))
        case .look(let name):
            itemPicker("Look", name, items(look: true)) { command = .look($0) }
        case .macro(let name):
            itemPicker("Macro", name, items(look: false)) { command = .macro($0) }
        default:
            EmptyView()
        }
    }

    /// ProPresenter's looks or macros to choose from (connected to a 7), else the name typed in.
    @ViewBuilder private func itemPicker(_ label: String, _ name: String, _ items: [PPItem], set: @escaping (String) -> Void) -> some View {
        if items.isEmpty {
            TextField("\(label) name, as in ProPresenter", text: Binding(get: { name }, set: set))
        } else {
            Picker(label, selection: Binding(get: { name }, set: set)) {
                ForEach(items, id: \.self) { Text($0.name).tag($0.name) }
                if !name.isEmpty, !items.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                    Text("\(name) (not in ProPresenter)").tag(name)
                }
            }
        }
    }
}
