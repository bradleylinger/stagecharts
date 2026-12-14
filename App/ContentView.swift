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
    @ObservedObject private var searchIndex = SongSearchIndex.shared
    @State private var addingToSet: SetList?
    @State private var setDetails: SetDetailsTarget?
    @State private var editingMoment: MomentTarget?
    @State private var columnVisibility: NavigationSplitViewVisibility = ProcessInfo.processInfo.arguments.contains("-showSidebar") ? .all : .automatic
    /// Same key as SongView: the chart's top bar is hidden, so hide the tab bar too.
    @SceneStorage("chromeHidden") private var chromeHidden = ProcessInfo.processInfo.arguments.contains("-chromeHidden")
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var role: DeviceRole { DeviceRole(rawValue: roleRaw) ?? .lead }

    private var filtered: [SongFile] {
        searchIndex.filter(library.songs, search)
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
            .workspaceButton()
            .toolbar {
                if let set = session.activeSet {
                    ToolbarItem {
                        Menu {
                            Button("Add songs…", systemImage: "text.badge.plus") { addingToSet = set }
                            if role == .lead {
                                Button("Add a moment…", systemImage: "text.bubble") { editingMoment = MomentTarget(setID: set.id, itemID: nil) }
                            }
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
                if let m = session.currentMoment {
                    MomentPage(moment: m.moment, position: m.position, total: m.total, next: m.next,
                               onNext: m.next == nil ? nil : { session.step(1) }, onSwipe: { session.step($0) })
                        .id(session.selection)
                        .transition(songTransition)
                } else if let (file, setID, itemID) = session.resolveSelection() {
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
        .sheet(item: $editingMoment) { t in MomentEditorSheet(setID: t.setID, itemID: t.itemID, after: t.after) }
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
                let a = ProcessInfo.processInfo.arguments
                if let i = a.firstIndex(of: "-performItem"), i + 1 < a.count, let n = Int(a[i + 1]), set.items.indices.contains(n - 1) {
                    session.selection = "item:" + set.items[n - 1].id.uuidString
                }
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

    /// iPhone: the tab bar goes while a chart is open, so the chart has the screen. (On a full-width iPad no workspace
    /// shows it; the workspace button at the top left switches instead.)
    private var hideTabs: Bool { !listFirst || chromeHidden || session.selection != nil }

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
        WithAlphabetIndex(songs: filtered, searching: !search.isEmpty) { _ in
        List(selection: $session.selection) {
            ForEach(filtered) { file in
                SongRowLabel(file: file, search: search)
                    .tag(file.id)
                    .id(file.id)
                    .contextMenu {
                        ForEach(library.setLists) { set in
                            Button("Add to “\(set.name)”") {
                                library.updateSet(set.id) { $0.items.append(SetItem(songID: file.id)) }
                            }
                        }
                    }
            }
        }
        }
        .relayoutOnWidthChange()
        .searchable(text: $search, prompt: "Title, author, keyword, CCLI # or words")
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
                    if let moment = item.moment {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                            MomentRowLabel(moment: moment)
                            Spacer(minLength: 4)
                        }
                        .tag("item:" + item.id.uuidString)
                        .contextMenu {
                            if role == .lead { Button("Edit moment…", systemImage: "pencil") { editingMoment = MomentTarget(setID: set.id, itemID: item.id) } }
                            setItemMenu(set, item, index: index)
                        }
                    } else if let file = library.song(id: item.songID) {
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
        .relayoutOnWidthChange()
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

// MARK: - macOS 14 list rows

/// macOS 14: a sidebar list's rows keep the width they were first laid out at (while the sidebar was still opening),
/// so titles were cut to a letter and "Add songs…" wrapped a letter per line. Redraws the list when its width
/// changes. macOS 15 and iPad lay rows out properly and are left alone.
struct RelayoutOnWidthChange: ViewModifier {
    @State private var width = 0

    func body(content: Content) -> some View {
        #if os(macOS)
        if #unavailable(macOS 15) {
            content
                .id(width)
                .onGeometryChange(for: Int.self) { Int($0.size.width / 8) } action: { width = $0 }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    func relayoutOnWidthChange() -> some View { modifier(RelayoutOnWidthChange()) }
}
