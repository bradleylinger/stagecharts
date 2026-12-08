import SwiftUI
import ChordProKit
import StageMIDI

/// Perform: the loaded set (or the library) beside the chart. Editing sets, imports and the rig live in the other
/// workspaces; what's on stage (song changes from MIDI, the band, the song-open rules) is kept by `PerformSession`.
@available(iOS 18, macOS 14, *)
struct PerformView: View {
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var midi: MIDIController
    @EnvironmentObject var band: BandSync
    @EnvironmentObject var session: PerformSession
    @EnvironmentObject var model: WorkspaceModel
    @AppStorage(DeviceRole.key) private var roleRaw = ""
    @State private var search = ""
    @State private var addingToSet: SetList?
    @State private var setDetails: SetDetailsTarget?
    @State private var columnVisibility: NavigationSplitViewVisibility = ProcessInfo.processInfo.arguments.contains("-showSidebar") ? .all : .automatic
    /// Same key as SongView: the chart's top bar is hidden, so hide the tab bar too.
    @SceneStorage("chromeHidden") private var chromeHidden = ProcessInfo.processInfo.arguments.contains("-chromeHidden")
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var role: DeviceRole { DeviceRole(rawValue: roleRaw) ?? .lead }

    private var filtered: [SongFile] {
        guard !search.isEmpty else { return library.songs }
        return library.songs.filter {
            $0.song.title.localizedCaseInsensitiveContains(search)
                || $0.song.artists.joined(separator: " ").localizedCaseInsensitiveContains(search)
                || ($0.song.ccli ?? "") == search
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { columnVisibility },
            set: { v in withAnimation(.smooth(duration: 0.3)) { columnVisibility = v } })) {
            VStack(spacing: 0) {
                sourcePicker
                if let set = session.activeSet { setListView(set) } else { libraryView }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack { RigStatusStrip(); Spacer() }
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(.bar)
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
            .navigationTitle(session.activeSet?.name ?? "Library")
            .toolbar {
                #if os(iOS)
                if !listFirst {
                    ToolbarItem(placement: .topBarLeading) { workspaceMenu }
                }
                #endif
                if let set = session.activeSet {
                    ToolbarItem {
                        Menu {
                            Button("Add songs…", systemImage: "text.badge.plus") { addingToSet = set }
                            Button("Rename or change date…", systemImage: "pencil") { setDetails = SetDetailsTarget(setID: set.id) }
                            if role.workspaces.contains(.plan) {
                                Button("Edit in Plan", systemImage: "calendar") { model.plan(set: set.id) }
                            }
                        } label: { Label("Set", systemImage: "ellipsis.circle") }
                    }
                }
            }
        } detail: {
            ZStack {
                if let (file, setID, itemID) = session.resolveSelection() {
                    Group {
                        if #available(iOS 18, macOS 15, *) {
                            SongView(file: file, setID: setID, itemID: itemID)
                        } else {
                            ViewerSongView(file: file, setID: setID, itemID: itemID)   // macOS 14: simpler song view
                        }
                    }
                    .id(session.selection)
                    .transition(songTransition)
                } else {
                    ContentUnavailableView("Pick a song", systemImage: "music.note")
                }
            }
            .clipped()
            .animation(.smooth(duration: 0.35), value: session.selection)
            #if os(iOS)
            .toolbar(hideTabs ? .hidden : .automatic, for: .tabBar)
            #endif
        }
        .sheet(item: $addingToSet) { AddSongsToSetSheet(setID: $0.id) }
        .sheet(item: $setDetails) { t in
            SetDetailsSheet(target: t) { id in session.load(set: id) }
        }
        .onAppear {
            session.listFirst = listFirst
            if session.selection == nil && !listFirst { session.selectFirst() }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-setDetails") { setDetails = SetDetailsTarget(setID: session.activeSet?.id) }
            if ProcessInfo.processInfo.arguments.contains("-performSet"), let set = library.setLists.first {   // first set, first song
                session.load(set: set.id); session.selectFirst()
            }
            #endif
        }
        .onChange(of: listFirst) { _, new in session.listFirst = new }
        #if DEBUG
        .task {   // -bandStep: as leader, open set songs 1, 2, 3 in turn (follower testing)
            guard ProcessInfo.processInfo.arguments.contains("-bandStep") else { return }
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            for n in [1, 2, 3, 2] {
                midi.send(.selectSetPosition(n))
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        #endif
    }

    /// iPhone (and narrow iPad windows): the list is its own screen, so switching lists shows the list
    /// instead of opening its first song.
    private var listFirst: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    /// The chart keeps the whole top bar: on iPad the floating tab bar would cover its buttons, so Perform hides it
    /// there (the workspace menu in the set list switches instead). On iPhone it goes while a chart is open.
    private var hideTabs: Bool { !listFirst || chromeHidden || session.selection != nil }

    /// iPad: the other workspaces (Perform hides the tab bar so the chart keeps its toolbar).
    private var workspaceMenu: some View {
        Menu {
            ForEach(role.workspaces.filter { $0 != .perform } + [.settings]) { w in
                Button(w.title, systemImage: w.icon) { model.current = w }
            }
        } label: {
            Label("Workspaces", systemImage: "square.grid.2x2")
        }
        .help("Plan, Production, Rig or Settings")
    }

    // MARK: Sidebar

    private var sourcePicker: some View {
        Picker("Show", selection: Binding(get: { session.activeSetRaw },
                                          set: { session.load(set: UUID(uuidString: $0)) })) {
            Label("Library", systemImage: "books.vertical").tag("")
            if !library.setLists.isEmpty {
                Section("Set lists") {
                    ForEach(library.setLists) { set in
                        Text("\(set.name)").tag(set.id.uuidString)
                    }
                }
            }
        }
        .pickerStyle(.menu)
        .padding(.horizontal)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var libraryView: some View {
        List(selection: $session.selection) {
            ForEach(filtered) { file in
                SongRowLabel(file: file)
                    .tag(file.id)
                    .contextMenu {
                        ForEach(library.setLists) { set in
                            Button("Add to “\(set.name)”") {
                                library.updateSet(set.id) { $0.items.append(SetItem(songID: file.id)) }
                            }
                        }
                    }
            }
        }
        .searchable(text: $search, prompt: "Title, author, or CCLI #")
        .overlay {
            if library.songs.isEmpty {
                ContentUnavailableView("No songs yet", systemImage: "music.note.list",
                                       description: Text(role.workspaces.contains(.plan) ? "Add songs in Plan." : "Songs arrive when you follow a leader."))
            }
        }
    }

    private func setListView(_ set: SetList) -> some View {
        List(selection: $session.selection) {
            Section {
                ForEach(Array(set.items.enumerated()), id: \.element.id) { index, item in
                    if let file = library.song(id: item.songID) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                            SongRowLabel(file: file, item: item)
                            Spacer(minLength: 4)
                        }
                        .tag("item:" + item.id.uuidString)
                        .contextMenu { setItemMenu(set, item, index: index) }
                    } else {
                        Text("Missing song: \(item.songID)").foregroundStyle(.red)
                            .contextMenu { setItemMenu(set, item, index: index) }
                    }
                }
                .onMove { from, to in library.updateSet(set.id) { $0.items.move(fromOffsets: from, toOffset: to) } }
                .onDelete { idx in library.updateSet(set.id) { $0.items.remove(atOffsets: idx) } }
                Button { addingToSet = set } label: {
                    Label("Add songs…", systemImage: "plus.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
                .selectionDisabled()
            } header: {
                SetDateHeader(set: set) { setDetails = SetDetailsTarget(setID: set.id) }
            } footer: {
                if midi.mapping.setSlotsEnabled && role == .lead {
                    Text(slotFooter)
                }
            }
        }
        #if os(macOS)
        .onDeleteCommand {
            guard let id = session.openItemID else { return }
            removeFromSet(set, id)
        }
        #endif
    }

    @ViewBuilder
    private func setItemMenu(_ set: SetList, _ item: SetItem, index: Int) -> some View {
        Button("Move up", systemImage: "arrow.up") {
            library.updateSet(set.id) { $0.items.move(fromOffsets: [index], toOffset: index - 1) }
        }
        .disabled(index == 0)
        Button("Move down", systemImage: "arrow.down") {
            library.updateSet(set.id) { $0.items.move(fromOffsets: [index], toOffset: index + 2) }
        }
        .disabled(index >= set.items.count - 1)
        Button("Add songs…", systemImage: "plus") { addingToSet = set }
        Divider()
        Button("Remove from set", systemImage: "minus.circle", role: .destructive) { removeFromSet(set, item.id) }
    }

    /// Takes a song out of the set (the song stays in the library). Moves the selection to a neighbour.
    private func removeFromSet(_ set: SetList, _ itemID: UUID) {
        guard let i = set.items.firstIndex(where: { $0.id == itemID }) else { return }
        let wasSelected = session.openItemID == itemID
        library.updateSet(set.id) { $0.items.remove(at: i) }
        if wasSelected, let s = library.setList(id: set.id), !s.items.isEmpty {
            session.selection = "item:" + s.items[min(i, s.items.count - 1)].id.uuidString
        }
    }

    private var slotFooter: String {
        let m = midi.mapping
        let last = min(127, m.setSlotFirstCC + m.setSlotCount - 1)
        let ch = m.listenChannel == 0 ? "any channel" : "ch \(m.listenChannel)"
        return "MIDI: CC \(m.setSlotFirstCC)–\(last) → songs 1–\(m.setSlotCount) (\(ch))"
    }

    private var songTransition: AnyTransition {
        switch session.songDirection {
        case 1:  return .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity))
        case -1: return .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                    removal: .move(edge: .trailing).combined(with: .opacity))
        default: return .opacity
        }
    }
}
