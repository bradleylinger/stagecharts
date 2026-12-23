import SwiftUI
import UniformTypeIdentifiers
import StageMIDI
import ChordProKit

/// App settings: MIDI connection, action mapping with MIDI learn, song numbers, monitor, display.
@available(iOS 18, macOS 14, *)
struct SettingsView: View {
    @EnvironmentObject var midi: MIDIController
    @EnvironmentObject var library: SongLibrary
    @EnvironmentObject var band: BandSync
    @EnvironmentObject var googleAuth: GoogleAuth
    @EnvironmentObject var drive: GoogleDriveSync
    @EnvironmentObject var importer: AutoImporter
    @ObservedObject private var devices = RigStore.shared
    @AppStorage("autoImportDownloads") private var autoImport = false
    @AppStorage("songSelectInBrowser") private var songSelectInBrowser = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("chartStyle") private var styleRaw = ChartStyle.classic.rawValue
    @AppStorage("chartColumns") private var columnsRaw = ChartColumns.auto.rawValue
    var showsDoneButton = true
    /// Which pages: the app's preferences (Settings), or the Rig workspace's devices, song rules and MIDI.
    var scope: Scope = .preferences
    enum Scope { case preferences, rig }
    @State private var pickingFolder = false
    @State private var folderError: String?

    @State private var showCCLIReport = false
    @AppStorage("chordTapHelp") private var chordTapHelp = true
    @AppStorage("tapHidesToolbar") private var tapHidesToolbar = true
    @AppStorage(EdgeTaps.leftKey) private var tapLeft = EdgeTaps.leftDefault.rawValue
    @AppStorage(EdgeTaps.rightKey) private var tapRight = EdgeTaps.rightDefault.rawValue
    @AppStorage("nextUpLarge") private var nextUpLarge = false
    @AppStorage("alphabetIndexLarge") private var alphabetIndexLarge = true
    @AppStorage(DeviceRole.key) private var deviceRole = DeviceRole.lead.rawValue
    @AppStorage(TuningSetting.key) private var guitarTuning = GuitarTuning.standard.name

    // MARK: Categories

    enum Category: String, CaseIterable, Identifiable, Hashable {
        case account, help, feedback, display, pedals, stageDisplay, webViewer, osUpdates, ai, library, songs, planningCenter, band, mapping, rules, tempo, audio, helix, morningstar, backingTracks, mixer, switchers, proPresenter, connections, monitor, map, rig
        var id: String { rawValue }
        var title: String {
            switch self {
            case .account: return "Account"
            case .help: return "Help & questions"
            case .feedback: return "Feedback"
            case .display: return "Display"
            case .pedals: return "Pedals & scrolling"
            case .stageDisplay: return "Stage display (TV)"
            case .webViewer: return "Band on the web"
            case .osUpdates: return OSUpdates.settingsTitle
            case .ai: return "AI"
            case .band: return "Band"
            case .library: return "Library & sync"
            case .songs: return "SongSelect"
            case .planningCenter: return "Planning Center"
            case .helix: return "Helix"
            case .morningstar: return "Morningstar"
            case .backingTracks: return "Backing tracks"
            case .mixer: return "Mixers"
            case .switchers: return "Video switchers"
            case .proPresenter: return "ProPresenter"
            case .mapping: return "MIDI mapping"
            case .rules: return "When a song opens"
            case .rig: return "Rig: export & import"
            case .connections: return "MIDI ports & routes"
            case .tempo: return "Tempo sync"
            case .audio: return "Click, pad & tracks"
            case .monitor: return "MIDI monitor"
            case .map: return "MIDI overview"
            }
        }
        var icon: String {
            switch self {
            case .account: return "person.crop.circle.fill"
            case .help: return "questionmark.circle.fill"
            case .feedback: return "bubble.left.and.text.bubble.right.fill"
            case .display: return "textformat.size"
            case .pedals: return "shoeprints.fill"
            case .stageDisplay: return "tv"
            case .webViewer: return "globe"
            case .osUpdates: return "arrow.triangle.2.circlepath.circle"
            case .ai: return "sparkles"
            case .band: return "person.3.fill"
            case .library: return "externaldrive.fill.badge.icloud"
            case .songs: return "music.note.list"
            case .planningCenter: return "calendar"
            case .helix: return "guitars"
            case .morningstar: return DeviceKind.morningstar.icon
            case .backingTracks: return DeviceKind.backingTracks.icon
            case .mixer: return "slider.vertical.3"
            case .switchers: return "rectangle.on.rectangle"
            case .proPresenter: return "text.below.photo"
            case .mapping: return "switch.2"
            case .rules: return "point.3.connected.trianglepath.dotted"
            case .rig: return "square.and.arrow.up.on.square"
            case .connections: return "cable.connector"
            case .tempo: return "metronome.fill"
            case .audio: return "speaker.wave.2.fill"
            case .monitor: return "waveform.path.ecg"
            case .map: return "tablecells"
            }
        }
        var color: Color {
            switch self {
            case .account: return .blue
            case .help: return .blue
            case .feedback: return .green
            case .display: return .gray
            case .pedals: return .orange
            case .stageDisplay: return .indigo
            case .webViewer: return .teal
            case .osUpdates: return .gray
            case .ai: return .orange
            case .band: return .green
            case .library: return .blue
            case .songs: return .purple
            case .planningCenter: return .mint
            case .helix: return .indigo
            case .morningstar: return DeviceKind.morningstar.color
            case .backingTracks: return DeviceKind.backingTracks.color
            case .mixer: return .brown
            case .switchers: return .red
            case .proPresenter: return .orange
            case .mapping: return .purple
            case .rules: return .yellow
            case .rig: return .gray
            case .connections: return .orange
            case .tempo: return .red
            case .audio: return .pink
            case .monitor: return .teal
            case .map: return .cyan
            }
        }
        /// Extra words the search matches.
        var keywords: String {
            switch self {
            case .display: return "chart style columns theme text chord diagram guitar piano fingering tap sunlight bright outdoor contrast bold toolbar hide menu bar next song bar a-z index alphabet letters"
            case .ai: return "ai api key convert transitions assistant mcp model context protocol connect live control chat helix preset device manual"
            case .account: return "account sign in sign up log in login apple email code plan subscription team band invite delete profile"
            case .feedback: return "feedback bug report problem crash broken issue feature request idea suggestion contact support userback"
            case .help: return "help how do i question ask guide manual tutorial support faq"
            case .osUpdates: return "ipados ios macos update software update safe tested compatible new version upgrade automatic updates"
            case .webViewer: return "web browser android windows pc chromebook laptop phone bandmates band follow share qr code wifi network viewer without app"
            case .stageDisplay: return "stage display tv projector screen hdmi airplay apple tv external monitor floor wedge teleprompter prompter lyrics audience room mirror second display"
            case .pedals: return "pedal pedals page turner airturn pageflip donner coda keyboard arrow keys page up down turn bump twice double bounce autoscroll auto scroll scrolling speed bluetooth reconnect disconnected test next song end"
            case .band: return "follow lead leader followers ipads scrolling"
            case .library: return "google drive sync folder icloud dropbox ccli report usage backup backups restore history undo"
            case .planningCenter: return "planning center pco services plans schedule set list import sync keys order church"
            case .songs: return "songselect ccli import upgrade downloads chordpro pdf"
            case .helix: return DeviceKind.helix.keywords
            case .morningstar: return DeviceKind.morningstar.keywords
            case .backingTracks: return DeviceKind.backingTracks.keywords
            case .mixer: return "x32 m32 x air xr18 mr18 behringer midas digital mixer console board desk mute fader level gain preamp bus monitor in-ear sends dca osc"
            case .switchers: return "atem blackmagic video switcher camera cameras program preview cut auto fade to black key dsk lyrics macro stream streaming livestream record mini pro television studio"
            case .proPresenter: return "propresenter pro presenter lyrics slides presentation renewed vision stage display message macro look clear next slide"
            case .mapping: return "midi mapping learn button pedal footswitch expression controller mc8 control channel actions next previous page scroll knob set slots song triggers program change mixer switcher mute fader scene macro camera connections"
            case .rules: return "when a song opens send rules snapshot program change cc automation section chorus macro switcher connections"
            case .rig: return "rig export import backup template setup devices profile"
            case .connections: return "network session inputs usb bluetooth routes thru pass channel ableton audio midi setup"
            case .tempo: return "midi clock send receive pass through ableton link bpm start stop"
            case .audio: return "click metronome count in tap tempo pad audio output headphones in-ears left right channel interface background backing track tracks mp3 playback airpods spotify"
            case .monitor: return "log messages debug routing map activity routes sent received"
            case .map: return "rig reference document mappings ableton playback mc8 morningstar channels cc chart"
            }
        }
        var section: String {
            switch self {
            case .account, .help, .feedback, .display, .pedals, .stageDisplay, .webViewer, .osUpdates, .ai, .library, .songs, .planningCenter, .band, .tempo, .audio: return "General"
            case .helix, .morningstar, .backingTracks, .mixer, .switchers, .proPresenter: return "Devices"
            case .mapping, .rules, .connections, .monitor, .map, .rig: return "MIDI"
            }
        }
        /// Where the page lives: Settings or the Rig workspace. (Production → Setup shows the mixer and switcher pages too.)
        var scope: Scope? {
            switch self {
            case .account, .help, .feedback, .display, .pedals, .stageDisplay, .webViewer, .osUpdates, .ai, .library, .songs, .planningCenter, .band, .tempo, .audio: return .preferences

            case .helix, .morningstar, .backingTracks, .mixer, .switchers, .proPresenter, .mapping, .rules, .connections, .monitor, .map, .rig: return .rig
            }
        }
        /// The device this page belongs to (shown only once that device is added).
        var device: DeviceKind? {
            switch self {
            case .helix: return .helix
            case .morningstar: return .morningstar
            case .backingTracks: return .backingTracks
            default: return nil
            }
        }
    }

    /// The page shown: a category's raw value, or "device:<id>" for a device made from a profile.
    @State private var page: String? = {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments       // testing: -settingsCategory map
        if let i = a.firstIndex(of: "-settingsCategory"), i + 1 < a.count { return a[i + 1] }
        #endif
        return nil
    }()
    private var category: Category? {
        get { page.flatMap(Category.init(rawValue:)) }
        nonmutating set { page = newValue?.rawValue }
    }
    private static let devicePage = "device:"
    private var customDeviceID: UUID? {
        guard let page, page.hasPrefix(Self.devicePage) else { return nil }
        return UUID(uuidString: String(page.dropFirst(Self.devicePage.count)))
    }
    @ObservedObject private var rigStore = RigStore.shared
    @ObservedObject private var mixerStore = MixerStore.shared
    @ObservedObject private var switcherStore = SwitcherStore.shared
    @ObservedObject private var deviceMaps = DeviceMappingStore.shared
    @ObservedObject private var proStore = ProPresenterStore.shared
    @State private var newProfile: DeviceProfile?
    @State private var makingWithAI = false
    @State private var importingDevice = false
    @State private var importError: String?
    @State private var search = ""
    private var visibleCategories: [Category] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = Category.allCases.filter { c in
            guard c.scope == scope else { return false }
            if let k = c.device { return devices.contains(k) }
            // Mixers and switchers are set up on each device: shown once this one has one (or maps one),
            // or while their page is open from Add a device.
            if c == .mixer { return !mixerStore.mixers.isEmpty || !deviceMaps.mixerButtons.isEmpty || c == category }
            if c == .switchers { return !switcherStore.switchers.isEmpty || !deviceMaps.switcherButtons.isEmpty || c == category }
            if c == .proPresenter { return !proStore.computers.isEmpty || !deviceMaps.proPresenterButtons.isEmpty || c == category }
            return true
        }
        guard !q.isEmpty else { return shown }
        return shown.filter { ($0.title + " " + $0.keywords).lowercased().contains(q) }
    }

    /// Where to land after a device is removed.
    private var homeCategory: Category { scope == .rig ? .mapping : .display }

    /// The list of pages shows from the start (a portrait iPad would otherwise hide it).
    @State private var columns: NavigationSplitViewVisibility = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-detailOnly") { return .detailOnly }     // testing: screenshots
        #endif
        return .all
    }()

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $page) {
                ForEach(scope == .rig ? ["Devices", "MIDI"] : ["General"], id: \.self) { group in
                    let items = visibleCategories.filter { $0.section == group }
                    if !items.isEmpty || (group == "Devices" && search.isEmpty && scope == .rig) {
                        Section(group) {
                            ForEach(items) { c in
                                NavigationLink(value: c.rawValue) { CategoryLabel(category: c) }
                            }
                            if group == "Devices" {
                                ForEach(customDevicesShown) { d in
                                    NavigationLink(value: Self.devicePage + d.id.uuidString) {
                                        Label { Text(d.name) } icon: {
                                            Image(systemName: d.icon).foregroundStyle(.white).font(.caption)
                                                .frame(width: 22, height: 22)
                                                .background(Color.teal, in: RoundedRectangle(cornerRadius: 5))
                                        }
                                    }
                                }
                            }
                            if group == "Devices" && search.isEmpty { addDeviceMenu }
                        }
                    }
                }
                // At the end of the list, so it scrolls with it (a bottom inset overlapped the last rows on the Mac
                // and could sit hidden under the sheet's edge on iPad).
                if scope == .preferences {
                Text("Cues \(BandSync.appVersion)")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: scope == .rig ? "Search the rig" : "Search settings")
            .navigationTitle(scope == .rig ? "Rig" : "Settings")
            .modifier(WorkspaceButtonWhenWorkspace(isWorkspace: !showsDoneButton))
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            #endif
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { midi.learning = nil; dismiss() }
                    }
                }
            }
        } detail: {
            NavigationStack {
                if let id = customDeviceID {
                    Form { CustomDeviceView(id: id) { category = homeCategory } }
                        .formStyle(.grouped)
                        .navigationTitle(rigStore.profile.customDevices.first { $0.id == id }?.name ?? "Device")
                } else if let category {
                    detail(category)
                } else {
                    Text("Choose a category").foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            guard category == nil else { return }
            if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-settingsCategory"),       // testing
               i + 1 < ProcessInfo.processInfo.arguments.count,
               let c = Category(rawValue: ProcessInfo.processInfo.arguments[i + 1]), c.scope == scope { category = c; return }
            let first: Category = scope == .rig ? (visibleCategories.first ?? .mapping) : .display
            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom != .phone { category = first }
            #else
            category = first
            #endif
        }
        .onChange(of: search) { _, _ in
            if customDeviceID == nil, let first = visibleCategories.first, !visibleCategories.contains(where: { $0 == category }) { category = first }
        }
        .sheet(item: $newProfile) { p in
            DeviceProfileEditor(profile: p) { saved in
                let d = rigStore.addCustom(saved)
                page = Self.devicePage + d.id.uuidString
            }
        }
        .sheet(isPresented: $makingWithAI) {
            AIDeviceMakerView { p in
                // Open the draft in the editor once this sheet has gone.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { newProfile = p }
            }
        }
        .fileImporter(isPresented: $importingDevice, allowedContentTypes: DeviceProfileDocument.readableContentTypes) { result in
            importDevice(result)
        }
        .alert("Couldn't add that device", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
        .sheet(isPresented: $showCCLIReport) {
            if #available(iOS 16.0, *) { CCLIReportView() }
        }
        #if os(macOS)
        .frame(minWidth: 820, minHeight: 620)
        #endif
        .onDisappear { midi.learning = nil }
    }

    @ViewBuilder private func detail(_ c: Category) -> some View {
        Form {
            if let notice = midi.learnNotice {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            switch c {
            case .display:
                Section("Charts") {
                    Picker("Chart style", selection: $styleRaw) {
                        ForEach(ChartStyle.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Columns", selection: $columnsRaw) {
                        ForEach(ChartColumns.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                Section {
                    #if os(iOS)
                    Picker("Tap the left side of a chart", selection: $tapLeft) {
                        ForEach(PedalAction.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("Tap the right side of a chart", selection: $tapRight) {
                        ForEach(PedalAction.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Toggle("Tapping the middle hides the toolbar", isOn: $tapHidesToolbar)
                    #endif
                    Toggle("Large next-song bar", isOn: $nextUpLarge)
                    Toggle("Large A–Z index", isOn: $alphabetIndexLarge)
                } header: {
                    Text("On stage")
                } footer: {
                    Text("The left and right sides are the outer quarters of the chart; tapping a chord still shows its diagram. Next and previous song work in a set. Sunlight style (above) makes the words and chords heavier for a bright stage. Turn off hiding the toolbar if it disappears when you don't mean it to. The next-song bar is at the bottom of a chart in a set; the A–Z index is beside long song lists.")
                }
                Section {
                    Toggle("Tap a chord to see how to play it", isOn: $chordTapHelp)
                    Picker("Guitar tuning", selection: $guitarTuning) {
                        ForEach(GuitarTuning.presets) { p in
                            Text(p.isStandard || p.name == p.spelled ? p.name : "\(p.name) (\(p.spelled))").tag(p.name)
                        }
                    }
                } footer: {
                    Text("Shows a guitar chord box (with other shapes up the neck) or a piano keyboard. Turn off if you tap the chart to hide the toolbar during a set. Chord boxes use the guitar tuning above; a song can choose its own with a {tuning: DADGAD} line (a tuning name like Drop D or Open G, or six notes low to high).")
                }
            case .account:
                AccountSections()
            case .help:
                HelpSections()
            case .feedback:
                FeedbackSections()
            case .pedals:
                PedalSettingsSections()
            case .stageDisplay:
                StageDisplaySettingsSections()
            case .webViewer:
                WebViewerSettingsSections()
            case .osUpdates:
                OSUpdateSettingsSections()

            case .band:
                bandSection
            case .library:
                GoogleDriveSection()
                // The folder option is for iCloud Drive / Dropbox users; hidden while Google sync is on.
                if !googleAuth.isSignedIn { librarySection }
                BackupsSection()
                ConvertAgainSection()
                Section {
                    Button("CCLI usage report…") { showCCLIReport = true }
                } header: {
                    Text("Reports")
                } footer: {
                    Text("Songs used in your set lists over a period, with CCLI numbers, ready for your CCLI copy report.")
                }
            case .songs:
                songSelectSection
            case .ai:
                AISettingsSection()
                #if os(macOS)
                AIAssistantSections()
                #endif
            case .planningCenter:
                PlanningCenterSettingsSections()
            case .helix:
                HelixSettingsSection()
                removeDeviceSection(.helix)
            case .morningstar:
                MorningstarSettingsSection()
                SongRulesSection(device: .morningstar)
                removeDeviceSection(.morningstar)
            case .mixer:
                MixerSettingsSections()
            case .switchers:
                SwitcherSettingsSections()
            case .proPresenter:
                ProPresenterSettingsSections()
            case .backingTracks:
                BackingTracksSection()
                removeDeviceSection(.backingTracks)
            case .mapping:
                MIDIMappingView(midi: midi)
            case .rules:
                SongRulesSection()
            case .rig:
                RigSection()
            case .connections:
                connectionSection
                if NetworkJoiner.isAvailable { NetworkJoinSection(joiner: midi.networkJoin) }
                MIDIRoutesSection(midi: midi)
            case .tempo:
                clockSection
                LinkSettingsSection(link: midi.link)
            case .audio:
                ClickSettingsSections(audio: midi.audio, link: midi.link)
            case .monitor:
                MIDIRoutingMonitor(midi: midi)
                monitorSection
            case .map:
                MIDIMapPage(midi: midi)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(c.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: Devices

    private var customDevicesShown: [CustomDevice] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return rigStore.profile.customDevices.filter { q.isEmpty || ($0.name + " " + $0.profile.name).lowercased().contains(q) }
    }

    private var addDeviceMenu: some View {
        let missing = DeviceKind.allCases.filter { !devices.contains($0) }
        return Menu {
            ForEach(missing) { k in
                Button {
                    devices.add(k)
                    category = Category.allCases.first { $0.device == k }
                } label: {
                    Label(k.title, systemImage: k.icon)
                    Text(k.blurb)
                }
            }
            if !visibleCategories.contains(.mixer) {
                Button { category = .mixer } label: {
                    Label("Mixer", systemImage: Category.mixer.icon)
                    Text("Behringer / Midas X32, M32, X Air: the mixer panel, mix assistant and mixer MIDI mappings")
                }
            }
            if !visibleCategories.contains(.switchers) {
                Button { category = .switchers } label: {
                    Label("Video switcher", systemImage: Category.switchers.icon)
                    Text("Blackmagic ATEM: the switcher panel, song rules and switcher MIDI mappings")
                }
            }
            if !visibleCategories.contains(.proPresenter) {
                Button { category = .proPresenter } label: {
                    Label("ProPresenter", systemImage: Category.proPresenter.icon)
                    Text("ProPresenter 6 or 7: see what's on screen, and slide controls on your MIDI controller")
                }
            }
            Section {
                Button {
                    newProfile = .blank()
                } label: {
                    Label("Make a new device…", systemImage: "wrench.and.screwdriver")
                    Text("Any MIDI gear: enter what it understands from its manual")
                }
                Button {
                    makingWithAI = true
                } label: {
                    Label("Make a device with AI…", systemImage: "sparkles")
                    Text("AI reads its MIDI manual and drafts it for you to check")
                }
                Button {
                    importingDevice = true
                } label: {
                    Label("Add from a device file…", systemImage: "square.and.arrow.down")
                    Text("A .stagedevice file someone shared")
                }
            }
        } label: {
            Label("Add device…", systemImage: "plus.circle")
        }
    }

    private func importDevice(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let p = try DeviceProfile.decode(Data(contentsOf: url))
            let d = rigStore.addCustom(p)
            page = Self.devicePage + d.id.uuidString
        } catch {
            importError = "It isn't a Cues device file (\(error.localizedDescription))."
        }
    }

    private func removeDeviceSection(_ k: DeviceKind) -> some View {
        Section {
            Button("Remove \(k.title)", role: .destructive) {
                devices.remove(k)
                category = homeCategory
            }
        } footer: {
            Text("Hides this page and stops Cues sending to the \(k.title). Its settings are kept: add it again to bring them back.")
        }
    }

    // MARK: Sections

    private var songSelectSection: some View {
        Section {
            Button("Open SongSelect…") { afterClosingSettings { importer.browserURL = SongSelect.home } }
            Button("Upgrade queue: \(importer.upgradeCandidates.count) songs need a transposable chart") {
                afterClosingSettings { importer.startQueue() }
            }
                .disabled(importer.upgradeCandidates.isEmpty)
            #if os(macOS)
            Toggle("Import SongSelect downloads automatically", isOn: Binding(get: { autoImport }, set: { autoImport = $0; importer.setWatching($0) }))
            if autoImport {
                LabeledContent("Watching", value: importer.watchFolder.path)
                Button("Choose downloads folder…") {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    p.directoryURL = importer.watchFolder
                    if p.runModal() == .OK, let u = p.url { importer.setWatchFolder(u) }
                }
                Toggle("Open SongSelect pages in my web browser (e.g. Chrome)", isOn: $songSelectInBrowser)
            }
            #endif
        } header: {
            Text("SongSelect")
        } footer: {
            Text("Download a chord sheet (PDF or ChordPro) and Cues imports it: songs you already have are upgraded in place (set lists, keys, capos, notes and MIDI kept), new ones are added. On the Mac it can also watch your downloads folder for files saved from your web browser.")
        }
    }

    /// On iPad, Settings is a sheet: the SongSelect browser (presented by the main screen) can only
    /// appear once Settings is closed. On the Mac, Settings is its own window, so open straight away.
    private func afterClosingSettings(_ action: @escaping () -> Void) {
        #if os(iOS)
        midi.learning = nil
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: action)
        #else
        action()
        #endif
    }

    private var librarySection: some View {
        Section {
            LabeledContent("Location", value: library.locationName)
            Button(library.usesCustomFolder ? "Choose a different folder…" : "Use a shared folder (iCloud Drive, Dropbox…)…") {
                pickingFolder = true
            }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    do { try library.useFolder(url); folderError = nil }
                    catch { folderError = "Couldn't use that folder: \(error.localizedDescription)" }
                case .failure(let error):
                    folderError = error.localizedDescription
                }
            }
            if library.usesCustomFolder {
                Button("Refresh from folder") { library.reloadAll() }
                Button("Use this device's storage instead") { library.useDeviceStorage() }
            }
            if let folderError { Text(folderError).foregroundStyle(.red) }
        } header: {
            Text("Library folder (advanced)")
        } footer: {
            Text("Keep the library in a folder synced by another service, such as iCloud Drive or Dropbox. For Google Drive, use “Sign in with Google” above instead.")
        }
    }

    @ViewBuilder private var bandSection: some View {
        Section {
            Picker("This device is for", selection: $deviceRole) {
                ForEach(DeviceRole.allCases) { Text($0.title).tag($0.rawValue) }
            }
        } footer: {
            Text((DeviceRole(rawValue: deviceRole) ?? .lead).blurb + " Changes which workspaces show.")
        }
        Section {
            Picker("This device", selection: $band.role) {
                ForEach(BandSync.Role.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            LabeledContent("Status", value: band.statusText)
            if band.leaderSilent {
                Label(BandSync.silentAdvice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            if band.role == .follow {
                Toggle("Follow the leader's scrolling", isOn: $band.followsScrolling)
            }
            if band.role == .lead && !band.peers.isEmpty {
                ForEach(band.peers, id: \.self) { p in
                    if band.silentFollowers.contains(p) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(p + ": not receiving", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text(BandSync.silentFollowerAdvice).font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Label(p + band.versionNote(for: p), systemImage: "ipad")
                    }
                }
            }
        } header: {
            Text("Band follow mode")
        } footer: {
            Text("Lead on your iPad and Follow on the band's iPads (same Wi-Fi, or nearby). Followers receive the set list and charts, then follow your song changes and scrolling. Each person keeps their own text size, columns and theme.")
        }
    }

    private var connectionSection: some View {
        Section {
            LabeledContent("Status", value: midi.status)
            LabeledContent("Network session", value: midi.networkSessionName)
            DisclosureGroup("Inputs (\(midi.sourceNames.count))") {
                ForEach(midi.sourceNames, id: \.self) { Text($0) }
                Button("Rescan") { midi.connectSources() }
            }
            BluetoothMIDIButton { midi.connectSources() }
        } header: {
            Text("MIDI connection")
        } footer: {
            #if os(iOS)
            Text("Join the computer below (or on the Mac: Audio MIDI Setup → Window → Show MIDI Network Setup → select “\(midi.networkSessionName)” under Directory → Connect). In your DAW or plugin host, send to “Network Session 1”. USB MIDI (USB‑C cable or camera adapter) works as soon as it's plugged in. Bluetooth MIDI pedals and adapters: pair them with Bluetooth MIDI devices… (not in iOS Settings). Cues listens to every input.")
            #else
            Text("On the Mac: Audio MIDI Setup → Window → Show MIDI Network Setup → select “\(midi.networkSessionName)” under Directory → Connect. In your DAW or plugin host, send to “Network Session 1”. USB MIDI works as soon as it's plugged in. Bluetooth MIDI: Audio MIDI Setup → Window → Show MIDI Studio → Bluetooth button → Connect. Cues listens to every input.")
            #endif
        }
    }


    private var clockSection: some View {
        Section {
            Picker("MIDI clock", selection: $midi.clockMode) {
                ForEach(MIDIClockMode.allCases) { Text($0.title).tag($0) }
            }
            switch midi.clockMode {
            case .off:
                EmptyView()
            case .send:
                HStack {
                    Text(midi.clockState.bpm.map { String(format: "%.0f BPM", $0) } ?? "–")
                        .font(.body.monospacedDigit())
                    Text(midi.clockState.running ? "Playing" : "Stopped").foregroundColor(.secondary)
                    Spacer()
                    Button("Start") { midi.clockStart() }
                    Button("Stop") { midi.clockStop() }
                }
                .buttonStyle(.bordered)
                Toggle("Send Start when a song is picked", isOn: $midi.clockStartOnSong)
            case .receive, .passThrough:
                HStack {
                    if let bpm = midi.clockState.bpm {
                        Text(String(format: "%.1f BPM", bpm)).font(.body.monospacedDigit())
                        Text(midi.clockState.running ? "Playing" : "Stopped").foregroundColor(.secondary)
                    } else {
                        Text("No clock coming in").foregroundColor(.secondary)
                    }
                }
            }
        } header: {
            Text("MIDI clock")
        } footer: {
            switch midi.clockMode {
            case .off: Text("Send, receive or pass through MIDI clock (24 per beat) with Start / Stop.")
            case .send: Text("Cues is the clock: it runs at the BPM of the song on screen and goes out over the network session and the “Cues” MIDI output. Set your DAW or backing-track app to follow external sync from that input. Start only goes out when you press Start (or pick a song, if turned on).")
            case .receive: Text("Shows the tempo and transport of a clock coming in on any MIDI input – e.g. a DAW with Sync turned on for the Cues output.")
            case .passThrough: Text("Clock, Start / Stop and song position coming in on any input are forwarded to Cues’ outputs (network session and the “Cues” MIDI output), so other gear can follow. Clock from the network session isn't sent back to it.")
            }
        }
    }

    private var monitorSection: some View {
        Section {
            if midi.log.isEmpty {
                Text("No MIDI received yet.").foregroundStyle(.secondary)
            }
            ForEach(midi.log) { entry in
                HStack {
                    Text(entry.message).monospaced()
                    Spacer()
                    Text(entry.result ?? "—")
                        .foregroundStyle(entry.result == nil ? Color.secondary : Color.chord)
                }
                .font(.callout)
            }
        } header: {
            HStack {
                Text("Cues actions")
                Spacer()
                Button("Clear") { midi.clearLog() }.font(.caption)
            }
        }
    }

    // MARK: Helpers


}

/// Sidebar row: a colored rounded icon tile and the category name (like System Settings).
@available(iOS 18, macOS 14, *)
private struct CategoryLabel: View {
    let category: SettingsView.Category
    var body: some View {
        Label {
            HStack {
                Text(category.title)
                if category == .feedback { FeedbackUnreadBadge() }
            }
        } icon: {
            Image(systemName: category.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(category.color.gradient, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Settings is a workspace on iPad and a sheet elsewhere; only the workspace gets the workspace button.
private struct WorkspaceButtonWhenWorkspace: ViewModifier {
    let isWorkspace: Bool
    func body(content: Content) -> some View {
        if isWorkspace { content.workspaceButton(hidingTitle: true) } else { content }
    }
}
