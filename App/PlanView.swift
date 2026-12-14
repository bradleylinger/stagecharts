import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import ChordProKit
import StageMIDI

/// Plan: the library and set lists (upcoming, undated, past), everything that brings songs and sets in, the set
/// editor with each song's rig settings, and a look at any chart. Nothing here changes what's on stage until
/// you choose Perform.
@available(iOS 18, macOS 14, *)
struct PlanView: View {
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var midi: MIDIController
    @EnvironmentObject var band: BandSync
    @EnvironmentObject var importer: AutoImporter
    @EnvironmentObject var pcoAuth: PlanningCenterAuth
    @EnvironmentObject var pco: PlanningCenterSync
    @EnvironmentObject var session: PerformSession
    @EnvironmentObject var model: WorkspaceModel
    @ObservedObject private var rig = RigStore.shared
    @ObservedObject private var guitars = GuitarStore.shared
    @AppStorage(PlanningCenterSync.importKey) private var pcoImport = true
    @AppStorage(DeviceRole.key) private var roleRaw = ""

    /// The song being looked at: a library song id, or "item:<uuid>" in the set being edited.
    @State private var song: String?
    /// Plan starts with its lists showing (on a portrait iPad the default hides them behind the preview).
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var search = {   // testing: -search "<text>"
        let a = ProcessInfo.processInfo.arguments
        return a.firstIndex(of: "-search").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } ?? ""
    }()
    @ObservedObject private var searchIndex = SongSearchIndex.shared
    @State private var formatFilter = FormatFilter.all
    @State private var showAllPast = false
    @State private var setDetails: SetDetailsTarget?
    @State private var addingToSet: SetList?
    @State private var deletingSet: SetList?
    @State private var showCCLI = false
    @State private var pickingPlan = ProcessInfo.processInfo.arguments.contains("-pcoPlans")   // testing
    @State private var buildingSetFromText = ProcessInfo.processInfo.arguments.contains("-setFromText")   // testing
    @State private var showUpgradeQueue = false
    @State private var helixSet: SetList?
    @State private var helixDemo = ProcessInfo.processInfo.arguments.contains("-helixDesigner")   // testing
    @State private var playbackSyncSet: SetList?
    @State private var pickingAIChart = false
    @State private var aiChartURL: URL?
    @State private var scanningChart = false
    @State private var pickingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var practiceFile: SongFile?
    @State private var practiceSemitones: Int?
    @State private var sendingTracks: SetList?
    @State private var sendingToBand: SetList?
    @State private var editingMoment: MomentTarget?
    @State private var practiceDemo = ProcessInfo.processInfo.arguments.contains("-practice")   // testing

    enum FormatFilter: String, CaseIterable { case all = "All", chordPro = "ChordPro", converted = "Converted", documents = "PDF only" }

    private var role: DeviceRole { DeviceRole(rawValue: roleRaw) ?? .lead }
    private var showsRig: Bool { role == .lead }

    private var editingSet: SetList? {
        guard let t = model.planTarget, t.hasPrefix("set:") else { return nil }
        return UUID(uuidString: String(t.dropFirst(4))).flatMap { library.setList(id: $0) }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .relayoutOnWidthChange()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                .navigationTitle("Plan")
                .toolbar { ToolbarItem { addMenu } }
                .workspaceButton(hidingTitle: true)
        } content: {
            Group {
                if let set = editingSet { setEditor(set) } else { libraryList }
            }
            .relayoutOnWidthChange()
            .navigationSplitViewColumnWidth(min: 300, ideal: 380)
        } detail: {
            preview
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: model.planTarget) { _, _ in song = nil }
        .sheet(item: $setDetails) { t in
            SetDetailsSheet(target: t) { id in model.plan(set: id) }
        }
        .sheet(item: $addingToSet) { AddSongsToSetSheet(setID: $0.id) }
        .sheet(isPresented: $showCCLI) { CCLIReportView() }
        .sheet(item: $sendingTracks) { SendSetSheet(setID: $0.id) }
        .sheet(item: $sendingToBand) { SendToBandSheet(setID: $0.id) }
        .sheet(item: $editingMoment) { t in MomentEditorSheet(setID: t.setID, itemID: t.itemID, after: t.after) }
        .sheet(isPresented: $showUpgradeQueue) { UpgradeQueueView() }
        .sheet(item: $helixSet) { set in HelixPresetView(setID: set.id) }
        .sheet(isPresented: $helixDemo) { HelixPresetView(setID: library.setLists.first?.id) }
        .sheet(isPresented: $pickingPlan) { PlanningCenterPlanPicker { id in model.plan(set: id) } }
        .sheet(isPresented: $buildingSetFromText) { AISetBuilderView { id in model.plan(set: id) } }
        .sheet(item: $aiChartURL) { url in
            AIConvertSheet(source: .file(url)) { id in model.planTarget = "library"; DispatchQueue.main.async { song = id } }
        }
        #if os(macOS)
        .sheet(item: $playbackSyncSet) { PlaybackSyncSheet(set: $0) }
        #endif
        .sheet(item: $practiceFile) { file in
            #if os(iOS)
            PracticeView(file: file, semitones: practiceSemitones).presentationSizing(.page)
            #else
            PracticeView(file: file, semitones: practiceSemitones)
            #endif
        }
        .onAppear {
            if practiceDemo, let first = library.songs.first {
                practiceDemo = false; practiceSemitones = nil; practiceFile = first
            }
            if ProcessInfo.processInfo.arguments.contains("-planSong"), song == nil { song = library.songs.first?.id }   // testing
            #if DEBUG
            let a = ProcessInfo.processInfo.arguments   // testing: sending a set with practice tracks
            if a.contains("-sendTracks") { sendingTracks = library.setLists.first }
            if a.contains("-sendToBand") { sendingToBand = library.setLists.first }
            if a.contains("-bandSendTest"), let set = library.setLists.first {     // whole send, logged to Documents/band-test.txt
                Task {
                    var log: [String] = []
                    for _ in 0..<60 where AccountStore.shared.clerk.map({ !$0.isLoaded }) ?? false {    // Clerk loading
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                    do {
                        let team = try await AccountStore.shared.ownTeam()
                        let r = try await AccountStore.shared.sendToBand(library.bandPackage(set), team: team.team.id) { log.append($0) }
                        log.append("sent \(r.set.name) \(r.set.url) songs \(r.set.songCount) pdfs \(r.pdfsSent) problem \(r.pdfProblem ?? "-")")
                    } catch { log.append("error \(error.localizedDescription)") }
                    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("band-test.txt")
                    try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                }
            }
            if let i = a.firstIndex(of: "-bandPayload"), i + 1 < a.count, let set = library.setLists.first,
               let json = try? SongLibrary.bandJSON(library.bandPackage(set).upload) {
                try? json.write(to: URL(fileURLWithPath: a[i + 1]))
            }
            if let i = a.firstIndex(of: "-exportSetTracks"), i + 1 < a.count, let set = library.setLists.first,
               let url = try? library.exportSetBundle(set, withTracks: true) {
                try? FileManager.default.removeItem(atPath: a[i + 1])
                try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: a[i + 1]))
            }
            if let i = a.firstIndex(of: "-importSet"), i + 1 < a.count {
                do { _ = try library.importSetBundle(URL(fileURLWithPath: a[i + 1])); print("IMPORT OK") }
                catch { print("IMPORT FAILED \(error)") }
            }
            #endif
        }
        .fileImporter(isPresented: $pickingAIChart, allowedContentTypes: [.pdf, .image]) { result in
            if case .success(let url) = result { aiChartURL = url }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $scanningChart) {
            ChartScanner { url in
                scanningChart = false
                if let url { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { aiChartURL = url } }
            }
            .ignoresSafeArea()
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data),
                      let url = ChartCapture.pdf(from: [img], name: "Chart photo") else { return }
                try? await Task.sleep(for: .milliseconds(600))
                await MainActor.run { aiChartURL = url }
            }
        }
        #endif
        .confirmationDialog("Delete “\(deletingSet?.name ?? "")”?", isPresented: Binding(get: { deletingSet != nil },
                                                                                          set: { if !$0 { deletingSet = nil } }),
                            titleVisibility: .visible) {
            Button("Delete set list", role: .destructive) { if let s = deletingSet { delete(s) } }
        } message: {
            Text("The songs stay in the library.")
        }
    }

    // MARK: Sidebar

    private var upcoming: [SetList] {
        let today = Calendar.current.startOfDay(for: Date())
        return library.setLists.filter { ($0.serviceDate ?? .distantPast) >= today }.sorted { $0.date < $1.date }
    }
    private var undated: [SetList] { library.setLists.filter { $0.serviceDate == nil } }
    private var past: [SetList] {
        let today = Calendar.current.startOfDay(for: Date())
        return library.setLists.filter { $0.serviceDate.map { $0 < today } ?? false }   // already newest first
    }

    private var sidebar: some View {
        List(selection: $model.planTarget) {
            Section {
                Label {
                    HStack {
                        Text("Library")
                        Spacer()
                        Text("\(library.songs.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                } icon: { Image(systemName: "books.vertical") }
                .tag("library")
            }
            TeamInboxSection { id in model.planTarget = "set:" + id.uuidString }
            if !upcoming.isEmpty { Section("Upcoming") { ForEach(upcoming) { setRow($0) } } }
            if !undated.isEmpty { Section("No date") { ForEach(undated) { setRow($0) } } }
            if !past.isEmpty {
                Section("Past") {
                    ForEach(showAllPast ? past : Array(past.prefix(6))) { setRow($0) }
                    if past.count > 6 {
                        Button(showAllPast ? "Show fewer" : "Show all \(past.count)") { showAllPast.toggle() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(Color.accentColor)
                            .selectionDisabled()
                    }
                }
            }
            Section("Reports") {
                Button { showCCLI = true } label: { Label("CCLI usage report", systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(.borderless)
                    .selectionDisabled()
            }
        }
        .task { await TeamInbox.shared.check(library: library) }      // sets your team sent (signed in, on a team)
        .onReceive(NotificationCenter.default.publisher(for: AccountStore.didRefresh)) { _ in
            Task { await TeamInbox.shared.check(library: library) }
        }
    }

    private func setRow(_ set: SetList) -> some View {
        let onStage = session.activeSetRaw == set.id.uuidString
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(set.name).lineLimit(1)
                Text([set.serviceDate.map { $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) },
                      set.contentsText].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if onStage {
                Image(systemName: "play.circle.fill").foregroundStyle(.green).help("Loaded in Perform")
            }
        }
        .tag("set:" + set.id.uuidString)
        .contextMenu {
            Button("Perform this set", systemImage: "play.fill") { perform(set) }
            Button("Rename or change date…", systemImage: "pencil") { setDetails = SetDetailsTarget(setID: set.id) }
            Button("Duplicate", systemImage: "plus.square.on.square") { library.duplicateSet(set.id) }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { deletingSet = set }
        }
    }

    /// Create or import: songs and sets come in here.
    private var addMenu: some View {
        Menu {
            Section("Songs") {
                Button("Import songs…", systemImage: "square.and.arrow.down") { model.importingSongs = true }
                Button("Get songs from SongSelect…", systemImage: "globe") { importer.browserURL = SongSelect.home }
                Button("Upgrade from SongSelect (\(importer.upgradeCandidates.count))…", systemImage: "arrow.up.circle") {
                    showUpgradeQueue = true
                }
            }
            // Its own section, not a submenu: a submenu that opens on hover was fiddly with a trackpad.
            Section("Convert a chart with AI") {
                #if os(iOS)
                if ChartScanner.isAvailable {
                    Button("Scan with the camera…", systemImage: "doc.viewfinder") { scanningChart = true }
                }
                Button("From a photo…", systemImage: "photo") { pickingPhoto = true }
                Button("From a file…", systemImage: "folder") { pickingAIChart = true }
                #else
                Button("From a file…", systemImage: "sparkles") { pickingAIChart = true }
                #endif
            }
            Section("Move from another app") {
                ForEach(Migrations.all, id: \.id) { m in
                    Button("From \(m.name)…", systemImage: "arrow.right.doc.on.clipboard") { model.migration = MigrationRequest(source: m.id) }
                }
            }
            Section("Set lists") {
                Button("New set list…", systemImage: "music.note.list") { setDetails = SetDetailsTarget() }
                Button("New set list from text…", systemImage: "sparkles") { buildingSetFromText = true }
                if pcoAuth.isSignedIn && pcoImport {
                    Button("Import from Planning Center…", systemImage: "calendar.badge.plus") { pickingPlan = true }
                }
            }
        } label: { Label("Create or import", systemImage: "plus") }
    }

    // MARK: Library

    private var filtered: [SongFile] {
        let byFormat = library.songs.filter {
            switch formatFilter {
            case .all: return true
            case .chordPro: return $0.song.source.isChordPro
            case .converted: return $0.song.source == .convertedPDF || $0.song.source == .onSongSongSelect
            case .documents: return $0.song.source == .pdfDocument
            }
        }
        return searchIndex.filter(byFormat, search)
    }

    private var libraryList: some View {
        WithAlphabetIndex(songs: filtered, searching: !search.isEmpty) { _ in
        List(selection: $song) {
            Section {
                Picker("Format", selection: $formatFilter) {
                    ForEach(FormatFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } footer: {
                let converted = library.songs.filter { !$0.song.source.isChordPro && $0.song.source.isTransposable }.count
                let docs = library.songs.filter { $0.song.source == .pdfDocument }.count
                Text("\(library.songs.count) songs: \(converted) converted from PDFs, \(docs) shown as the original document (can't transpose). Importing SongSelect ChordPro files upgrades them in place.")
            }
            ForEach(filtered) { file in
                HStack(alignment: .firstTextBaseline) {
                    SongRowLabel(file: file, search: search)
                    Spacer(minLength: 4)
                    FormatTag(song: file.song)
                }
                .tag(file.id)
                .id(file.id)
                .contextMenu {
                    ForEach(upcoming + undated) { set in
                        Button("Add to “\(set.name)”") {
                            library.updateSet(set.id) { $0.items.append(SetItem(songID: file.id)) }
                        }
                    }
                    Button("New set list with this song…") { setDetails = SetDetailsTarget(firstSong: file.id) }
                }
            }
            .onDelete { idx in library.delete(idx.map { filtered[$0].id }) }
        }
        }
        .searchable(text: $search, prompt: "Title, author, keyword, CCLI # or words")
        .navigationTitle("Library")
        .overlay {
            if library.songs.isEmpty {
                ContentUnavailableView {
                    Label("No songs yet", systemImage: "music.note.list")
                } description: {
                    Text("Use + to import SongSelect chord sheets, ChordPro files or PDFs.")
                } actions: {
                    ForEach(Migrations.all, id: \.id) { m in
                        Button("Move my library from \(m.name)…") { model.migration = MigrationRequest(source: m.id) }
                    }
                }
            }
        }
    }

    // MARK: Set editor

    private func setEditor(_ set: SetList) -> some View {
        let snapshotNames = library.helixSnapshotNames(set)
        return List(selection: $song) {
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
                            Button("Edit moment…", systemImage: "pencil") { editingMoment = MomentTarget(setID: set.id, itemID: item.id) }
                            itemMenu(set, item, index: index)
                        }
                    } else if let file = library.song(id: item.songID) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1).").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                            SongRowLabel(file: file, item: item)
                            Spacer(minLength: 4)
                            leadPicker(set, item)
                            if showsRig {
                                guitarPicker(set, item)
                                if rig.contains(.helix) { snapshotPicker(set, item, names: snapshotNames) }
                                // The scene uses the Helix picker (with snapshot names) when there's a Helix; else its own.
                                ForEach(rig.songValueFields.filter { $0.key != SongValueKey.scene || !rig.contains(.helix) }) { f in
                                    SongValuePicker(field: f, value: item.value(f.key)) { v in setValue(v, f, set, item) }
                                }
                                if let cc = midi.mapping.setSlotCC(forPosition: index + 1) {
                                    Text("CC \(cc)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                        .help("MIDI CC \(cc) opens this song")
                                }
                            }
                        }
                        .tag("item:" + item.id.uuidString)
                        .contextMenu { itemMenu(set, item, index: index) }
                    } else {
                        Text("Missing song: \(item.songID)").foregroundStyle(.red)
                            .contextMenu { itemMenu(set, item, index: index) }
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
                Button { editingMoment = MomentTarget(setID: set.id, itemID: nil) } label: {
                    Label("Add a moment…", systemImage: "text.bubble")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
                .selectionDisabled()
            } header: {
                SetDateHeader(set: set) { setDetails = SetDetailsTarget(setID: set.id) }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let pc = set.planningCenter, let last = pc.lastSynced {
                        Text("From Planning Center · synced \(last.formatted(date: .abbreviated, time: .shortened))")
                    }
                    #if os(iOS)
                    Text("Drag to reorder. Swipe left on a song, or long-press it, to remove it from the set.")
                    #else
                    Text("Drag to reorder. Right-click a song to move or remove it.")
                    #endif
                }
            }
        }
        .navigationTitle(set.name)
        .toolbar {
            // iPad: the floating tab bar covers this column's top bar, so the set's actions sit at the bottom.
            ToolbarItemGroup(placement: Self.setBarPlacement) {
                Button { perform(set) } label: { HStack(spacing: 6) { Image(systemName: "play.fill"); Text("Perform") } }
                    .help("Load this set on stage and open Perform")
                #if os(iOS)
                Spacer()
                #endif
                setMenu(set)
            }
        }
    }

    @ViewBuilder
    private func itemMenu(_ set: SetList, _ item: SetItem, index: Int) -> some View {
        Button("Move up", systemImage: "arrow.up") {
            library.updateSet(set.id) { $0.items.move(fromOffsets: [index], toOffset: index - 1) }
        }
        .disabled(index == 0)
        Button("Move down", systemImage: "arrow.down") {
            library.updateSet(set.id) { $0.items.move(fromOffsets: [index], toOffset: index + 2) }
        }
        .disabled(index >= set.items.count - 1)
        Button("Add songs…", systemImage: "plus") { addingToSet = set }
        Button("Add a moment after this…", systemImage: "text.bubble") { editingMoment = MomentTarget(setID: set.id, itemID: nil, after: item.id) }
        Divider()
        Button("Remove from set", systemImage: "minus.circle", role: .destructive) {
            if song == "item:" + item.id.uuidString { song = nil }
            library.updateSet(set.id) { $0.items.removeAll { $0.id == item.id } }
        }
    }

    /// Everything you can do with a set (the + menu creates; this one acts on the set being edited).
    private func setMenu(_ set: SetList) -> some View {
        Menu {
            Button("Add songs…", systemImage: "text.badge.plus") { addingToSet = set }
            Button("Add a moment…", systemImage: "text.bubble") { editingMoment = MomentTarget(setID: set.id, itemID: nil) }
            Button("Rename or change date…", systemImage: "pencil") { setDetails = SetDetailsTarget(setID: set.id) }
            Button("Duplicate (a separate copy)", systemImage: "plus.square.on.square") { library.duplicateSet(set.id) }
            if set.planningCenter != nil, pcoAuth.isSignedIn {
                Button("Sync with Planning Center", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await pco.sync(set.id, quietly: false) }
                }
            }
            Section("Share") {
                Button("Send to band…", systemImage: "person.2.wave.2") { sendingToBand = set }
                Button("Send set list…", systemImage: "paperplane") { sendingTracks = set }
                Button("Print set list…", systemImage: "printer") {
                    ChartPDF.print(ChartPDF.file(for: rendered(set), name: set.name, setTitle: set.name), jobName: set.name)
                }
                ShareLink(item: SharedPDF(name: set.name) { [set] in
                    ChartPDF.file(for: rendered(set), name: set.name, setTitle: set.name)
                }, preview: SharePreview("\(set.name).pdf")) {
                    Label("Share set PDF…", systemImage: "doc.richtext")
                }
            }
            if showsRig {
                Section("Rig") {
                    Button("Copy for Playback", systemImage: "doc.on.doc") {
                        let text = library.playbackText(set)
                        #if os(iOS)
                        UIPasteboard.general.string = text
                        #else
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                        #endif
                    }
                    #if os(macOS)
                    Button("Sync to Playback…", systemImage: "arrow.triangle.2.circlepath") { playbackSyncSet = set }
                    #endif
                    Button("Helix preset for this set…", systemImage: "guitars") { helixSet = set }
                    Picker("Guitar for this set", systemImage: "guitars.fill", selection: Binding(
                        get: { set.guitar },
                        set: { new in library.updateSet(set.id) { $0.guitar = new }; resendGuitarIfOnStage(set) })) {
                        Text("My usual guitar").tag(UUID?.none)
                        ForEach(guitars.guitars) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .pickerStyle(.menu)
                }
            }
            Divider()
            Button("Delete “\(set.name)”…", systemImage: "trash", role: .destructive) { deletingSet = set }
        } label: { Label("Set", systemImage: "ellipsis.circle") }
    }

    // MARK: Preview

    @ViewBuilder private var preview: some View {
        if let set = editingSet, let s = song, s.hasPrefix("item:"), let id = UUID(uuidString: String(s.dropFirst(5))),
           let i = set.items.firstIndex(where: { $0.id == id }), let m = set.items[i].moment {
            let next = i + 1 < set.items.count ? (set.items[i + 1].moment?.title ?? library.song(id: set.items[i + 1].songID)?.song.title) : nil
            MomentPage(moment: m, position: i + 1, total: set.items.count, next: next.map { "\(i + 2). \($0)" },
                       onEdit: { editingMoment = MomentTarget(setID: set.id, itemID: id) })
        } else if let (file, setID, itemID) = resolvedSong {
            Group {
                if #available(iOS 18, macOS 15, *) {
                    SongView(file: file, setID: setID, itemID: itemID, preview: true)
                } else {
                    ContentUnavailableView("Preview needs macOS 15", systemImage: "music.note")
                }
            }
            .id(song)
            .toolbar {
                ToolbarItem(placement: Self.setBarPlacement) {
                    Button {
                        if let setID, let set = library.setList(id: setID), let itemID {
                            session.load(set: set.id)
                            session.selection = "item:" + itemID.uuidString
                        } else {
                            session.open(librarySong: file.id)
                        }
                        model.current = .perform
                    } label: { HStack(spacing: 6) { Image(systemName: "play.fill"); Text("Open on stage") } }
                    .help("Open this song in Perform (loads its set)")
                }
                ToolbarItem(placement: Self.setBarPlacement) {
                    Button {
                        let item = setID.flatMap { library.setList(id: $0) }?.items.first { $0.id == itemID }
                        practiceSemitones = item?.semitones          // nil: the song's own key setting
                        practiceFile = file
                    } label: { HStack(spacing: 6) { Image(systemName: "waveform"); Text("Practice") } }
                        .help("Practice tracks: add a recording, split it by instrument, and play along")
                }
            }
        } else {
            ContentUnavailableView("Pick a song to look at it", systemImage: "music.note",
                                   description: Text("Looking at a chart here doesn't change what's on stage."))
        }
    }

    private var resolvedSong: (SongFile, UUID?, UUID?)? {
        guard let song else { return nil }
        if song.hasPrefix("item:"), let set = editingSet,
           let itemID = UUID(uuidString: String(song.dropFirst(5))),
           let item = set.items.first(where: { $0.id == itemID }),
           let file = library.song(id: item.songID) {
            return (file, set.id, itemID)
        }
        return library.song(id: song).map { ($0, nil, nil) }
    }

    private static var setBarPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
    }

    // MARK: Actions

    private func perform(_ set: SetList) {
        session.load(set: set.id)
        if session.selection == nil || !session.orderedSelections.contains(session.selection ?? "") { session.selectFirst() }
        model.current = .perform
    }

    private func delete(_ set: SetList) {
        if session.activeSetRaw == set.id.uuidString { session.load(set: nil) }
        if model.planTarget == "set:" + set.id.uuidString { model.planTarget = "library" }
        library.deleteSet(set.id)
        deletingSet = nil
    }

    private func isOnStage(_ set: SetList, _ item: SetItem) -> Bool {
        session.activeSetRaw == set.id.uuidString && session.openItemID == item.id
    }

    private func resendGuitarIfOnStage(_ set: SetList) {
        if session.activeSetRaw == set.id.uuidString { session.resendGuitar() }
    }

    /// Who leads this song in this set (for the mix assistant): faint until chosen.
    private func leadPicker(_ set: SetList, _ item: SetItem) -> some View {
        let assistant = StreamAssistant.shared
        let usual = library.settings(for: item.songID).leadVocal
        let chosen = item.leadVocal ?? usual
        let singers = assistant.singerChannels()
        func name(_ c: Int) -> String { assistant.channelName(c) ?? "Ch \(c)" }
        return Menu {
            Picker("Lead singer", selection: Binding(
                get: { item.leadVocal },
                set: { new in
                    library.updateItem(set: set.id, item: item.id) { $0.leadVocal = new }
                    if let new { library.update(item.songID) { $0.leadVocal = new } }      // the song's usual leader now
                })) {
                Text(usual.map { "Song's usual (\(name($0)))" } ?? "The usual lead vocal").tag(Int?.none)
                ForEach(singers, id: \.channel) { s in
                    Text("\(s.name)" + (s.name.hasPrefix("Channel") ? "" : " · Ch \(s.channel)") + (s.usualLead ? " (usual lead)" : "")).tag(Int?.some(s.channel))
                }
            }
            .pickerStyle(.inline)
        } label: {
            if let c = chosen {
                Label(name(c), systemImage: "music.mic")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.purple.opacity(0.16), in: Capsule())
            } else {
                Image(systemName: "music.mic").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Who leads this song in this set: the mix assistant lifts their channel over the band, and mixes the usual lead as a background vocal")
    }

    /// The guitar for this song in this set; shown only when it differs from the set's.
    private func guitarPicker(_ set: SetList, _ item: SetItem) -> some View {
        let setGuitar = guitars.guitar(set.guitar) ?? guitars.guitar(guitars.defaultID)
        return Menu {
            Picker("Guitar", selection: Binding(
                get: { item.guitar },
                set: { new in
                    library.updateItem(set: set.id, item: item.id) { $0.guitar = new }
                    if isOnStage(set, item) { session.resendGuitar() }
                })) {
                Text("Set's guitar" + (setGuitar.map { " (\($0.name))" } ?? "")).tag(UUID?.none)
                ForEach(guitars.guitars) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            if let g = guitars.guitar(item.guitar) {
                Label(MyGuitar.shortName(g.name), systemImage: "guitars")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
            } else {
                Image(systemName: "guitars").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Guitar for this song in this set (sets the Helix guitar block)")
    }

    /// Stores a per-song value; if the song is on stage, sends it now as opening it would.
    private func setValue(_ v: Int?, _ f: SongValueField, _ set: SetList, _ item: SetItem) {
        library.updateItem(set: set.id, item: item.id) { $0.setValue(v, for: f.key) }
        guard v != nil, isOnStage(set, item) else { return }
        var values = item.allValues
        values[f.key] = v
        let song = SongContext(values: values)
        for r in rig.profile.rules where rig.isLive(r) && r.songValueKey == f.key { rig.run(r, song, midi: midi) }
    }

    /// The Helix Native snapshot this song recalls in this set only (not stored with the song).
    private func snapshotPicker(_ set: SetList, _ item: SetItem, names: [String]) -> some View {
        let label: (Int) -> String = { i in
            names.indices.contains(i) ? "\(i + 1) · \(names[i])" : "Snapshot \(i + 1)"
        }
        return Menu {
            Picker("Helix snapshot", selection: Binding(
                get: { item.helixSnapshot },
                set: { new in
                    library.updateItem(set: set.id, item: item.id) { $0.helixSnapshot = new }
                    // On stage: recall it now, as opening the song would.
                    if let new, isOnStage(set, item) { midi.sendHelixSnapshot(new) }
                })) {
                Text("None").tag(Int?.none)
                ForEach(0..<8, id: \.self) { i in Text(label(i)).tag(Int?.some(i)) }
            }
            .pickerStyle(.inline)
        } label: {
            if let n = item.helixSnapshot {
                Label(label(n), systemImage: "camera.filters")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            } else {
                Image(systemName: "camera.filters").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Helix Native snapshot recalled when this song opens in this set")
    }

    /// Songs of a set, rendered in that set's keys/capos (for printing).
    private func rendered(_ set: SetList) -> [RenderedSong] {
        set.items.compactMap { item in
            guard let f = library.song(id: item.songID) else { return nil }
            let s = library.settings(for: f.id)
            return RenderedSong(file: f, semitones: item.semitones ?? s.semitones, capo: item.capo ?? s.capo, tempo: library.settings(for: f.id).tempo)
        }
    }
}
