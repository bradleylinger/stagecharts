import SwiftUI

// MARK: - Workspaces and device roles

/// The app's four places, grouped by when they're used, plus Settings (a tab on iPad / iPhone, ⌘, on the Mac).
enum Workspace: String, CaseIterable, Identifiable {
    case plan, perform, production, rig, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .plan: return "Plan"
        case .perform: return "Perform"
        case .production: return "Production"
        case .rig: return "Rig"
        case .settings: return "Settings"
        }
    }
    var icon: String {
        switch self {
        case .plan: return "calendar"
        case .perform: return "music.note.list"
        case .production: return "slider.vertical.3"
        case .rig: return "cable.connector"
        case .settings: return "gearshape"
        }
    }
}

/// What this device is for. Picks the workspace it opens to and hides the ones that person doesn't need.
enum DeviceRole: String, CaseIterable, Identifiable {
    case lead, band, production
    static let key = "deviceRole"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .lead: return "Leading"
        case .band: return "Playing in the band"
        case .production: return "Production"
        }
    }
    var blurb: String {
        switch self {
        case .lead: return "Set lists, charts, your rig and the production tools: everything."
        case .band: return "Charts and set lists, following the leader's song changes and page turns."
        case .production: return "The mixer, mix assistant, video switchers and stream health, for front of house or the stream desk."
        }
    }
    var icon: String {
        switch self {
        case .lead: return "music.mic"
        case .band: return "guitars"
        case .production: return "slider.vertical.3"
        }
    }
    var workspaces: [Workspace] {
        switch self {
        case .lead: return [.plan, .perform, .production, .rig]
        case .band: return [.plan, .perform]
        case .production: return [.production, .perform]
        }
    }
    var home: Workspace { self == .production ? .production : .perform }
    static var current: DeviceRole? { DeviceRole(rawValue: UserDefaults.standard.string(forKey: key) ?? "") }
}

/// Which workspace is showing, and requests that cross workspaces (e.g. "Edit in Plan").
@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var current: Workspace
    /// Plan's sidebar selection: "library" or "set:<uuid>".
    @Published var planTarget: String? = "library"
    /// File › Import (⌘O) from anywhere.
    @Published var importingSongs = false
    /// Move from another app (OnSong…): shows its sheet over whatever is open.
    @Published var migration: MigrationRequest?

    init() {
        let a = ProcessInfo.processInfo.arguments
        #if DEBUG
        if a.contains("-migrateFile") || a.contains("-migrateSheet") { migration = MigrationRequest(source: "onsong") }     // testing
        #endif
        if let i = a.firstIndex(of: "-workspace"), i + 1 < a.count, let w = Workspace(rawValue: a[i + 1]) {   // testing
            current = w
        } else if a.contains("-openSettings") {
            current = .settings
        } else {
            current = (DeviceRole.current ?? .lead).home
        }
        if a.contains("-planActiveSet"), let id = UserDefaults.standard.string(forKey: "activeSetID"), !id.isEmpty {   // testing
            planTarget = "set:" + id
        }
    }

    /// Opens a set in Plan.
    func plan(set id: UUID) {
        planTarget = "set:" + id.uuidString
        current = .plan
    }
}

// MARK: - Workspace button

/// iPad: the one way between workspaces, the same button at the top left of every workspace ("Perform ▾").
/// The floating tab bar is hidden there, so it never covers a chart's toolbar or leaves a gap when it hides.
/// iPhone keeps the tab bar along the bottom; the Mac has its toolbar switcher.
struct WorkspaceSwitcher: View {
    @EnvironmentObject private var model: WorkspaceModel
    @AppStorage(DeviceRole.key) private var roleRaw = ""

    var body: some View {
        let role = DeviceRole(rawValue: roleRaw) ?? .lead
        Menu {
            Picker("Workspace", selection: $model.current) {
                ForEach(role.workspaces + [.settings]) { w in Label(w.title, systemImage: w.icon).tag(w) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.current.icon)
                Text(model.current.title).fontWeight(.semibold)
                Image(systemName: "chevron.down").font(.caption.weight(.bold))
            }
            .fixedSize()
        }
        .accessibilityLabel("Workspace: \(model.current.title)")
        .help("Plan, Perform, Production, Rig or Settings")
    }
}

private struct WorkspaceButtonKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set at the root on a full-width iPad (split-view columns report compact themselves, so it's passed down).
    var showsWorkspaceButton: Bool {
        get { self[WorkspaceButtonKey.self] }
        set { self[WorkspaceButtonKey.self] = newValue }
    }
}

private struct WorkspaceButtonItem: ViewModifier {
    @Environment(\.showsWorkspaceButton) private var shows
    let hidingTitle: Bool
    func body(content: Content) -> some View {
        #if os(iOS)
        if shows && hidingTitle {
            // The button already names the workspace: no title beside it (it was squeezed to "…"), and no
            // large-title space above the list.
            if #available(iOS 18, *) {
                content.toolbar { ToolbarItem(placement: .topBarLeading) { WorkspaceSwitcher() } }
                    .toolbar(removing: .title)
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                content.toolbar {
                    ToolbarItem(placement: .topBarLeading) { WorkspaceSwitcher() }
                    ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
                }
                .navigationBarTitleDisplayMode(.inline)
            }
        } else {
            content.toolbar {
                if shows { ToolbarItem(placement: .topBarLeading) { WorkspaceSwitcher() } }
            }
        }
        #else
        content
        #endif
    }
}

extension View {
    /// The workspace button at the top left (iPad at full width only). Put it on a workspace's first column.
    /// `hidingTitle`: the column's title only repeats the workspace's name, so leave it out when the button shows.
    func workspaceButton(hidingTitle: Bool = false) -> some View { modifier(WorkspaceButtonItem(hidingTitle: hidingTitle)) }
}

// MARK: - Root

@available(iOS 18, macOS 14, *)
struct RootView: View {
    @EnvironmentObject private var library: SongLibrary
    @EnvironmentObject private var importer: AutoImporter
    @EnvironmentObject private var pco: PlanningCenterSync
    @EnvironmentObject private var band: BandSync
    @EnvironmentObject private var session: PerformSession
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject private var account = AccountStore.shared
    @AppStorage(DeviceRole.key) private var roleRaw = ""

    private var role: DeviceRole { DeviceRole(rawValue: roleRaw) ?? .lead }

    var body: some View {
        workspaces
            .sheet(isPresented: Binding(get: { roleRaw.isEmpty && !Self.skipRoleQuestion },
                                        set: { if !$0 && roleRaw.isEmpty { roleRaw = DeviceRole.lead.rawValue } })) {
                RoleChooser { r in choose(r) }
                    .interactiveDismissDisabled()
            }
            .modifier(RigHooks(base: library.base, offerSetup: !roleRaw.isEmpty && role == .lead))
            .sheet(isPresented: Binding(get: { importer.browserURL != nil && !UserDefaults.standard.bool(forKey: "songSelectInBrowser") },
                                        set: { if !$0 { importer.browserURL = nil; importer.stopQueue() } })) {
                SongSelectBrowser(start: importer.browserURL ?? SongSelect.home)
            }
            .overlay(alignment: .bottom) { ToastView().animation(.easeInOut, value: importer.toast) }
            .alert("Planning Center", isPresented: Binding(get: { pco.notice != nil }, set: { if !$0 { pco.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(pco.notice ?? "") }
            .alert("Import", isPresented: Binding(get: { library.lastError != nil },
                                                  set: { if !$0 { library.lastError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(library.lastError ?? "") }
            .modifier(AIConvertOffer())
            .fileImporter(isPresented: $model.importingSongs, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                // Another app's backup (an OnSong .backup) goes to its migration; the rest are songs.
                let backups = urls.filter { Migrations.source(for: $0) != nil }
                if let b = backups.first, let m = Migrations.source(for: b) { model.migration = MigrationRequest(source: m.id, file: b) }
                let songs = urls.filter { !backups.contains($0) }
                if !songs.isEmpty { library.importFiles(songs) }
            }
            .sheet(item: $model.migration) { MigrationSheet(request: $0) }
            .background {
                Button("Import…") { model.importingSongs = true }
                    .keyboardShortcut("o", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .onOpenURL { url in openReceived(url) }
            .sheet(item: $account.pendingInvite) { JoinTeamSheet(code: $0.id) }
            .task { ProPresenterStore.shared.startAll() }      // stays connected; reconnects by itself
            .onReceive(library.$songs) { SongSearchIndex.shared.update($0) }   // read new PDFs' text for search
            #if DEBUG
            .task {   // testing: -openLink <url> as if the link was opened in the app
                let a = ProcessInfo.processInfo.arguments
                if let i = a.firstIndex(of: "-openLink"), i + 1 < a.count, let url = URL(string: a[i + 1]) {
                    try? await Task.sleep(for: .seconds(2))
                    openReceived(url)
                }
            }
            .task {   // testing: -switchTo <workspace> a few seconds after launch (switching, not launching into it)
                let a = ProcessInfo.processInfo.arguments
                guard let i = a.firstIndex(of: "-switchTo"), i + 1 < a.count, let w = Workspace(rawValue: a[i + 1]) else { return }
                try? await Task.sleep(for: .seconds(6))
                model.current = w
            }
            #endif
            .onChange(of: roleRaw) { _, _ in
                if !shown.contains(model.current) && model.current != .settings { model.current = role.home }
            }
    }

    private var shown: [Workspace] { role.workspaces }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Full-width iPad: workspace button instead of the floating tab bar.
    private var buttonNotTabs: Bool { sizeClass == .regular }
    #endif

    @ViewBuilder private var workspaces: some View {
        #if os(iOS)
        TabView(selection: $model.current) {
            ForEach(shown) { w in
                Tab(w.title, systemImage: w.icon, value: w) {
                    page(w).toolbar(buttonNotTabs ? .hidden : .automatic, for: .tabBar)
                }
            }
            Tab(Workspace.settings.title, systemImage: Workspace.settings.icon, value: Workspace.settings) {
                SettingsView(showsDoneButton: false).toolbar(buttonNotTabs ? .hidden : .automatic, for: .tabBar)
            }
        }
        .environment(\.showsWorkspaceButton, buttonNotTabs)
        #else
        page(shown.contains(model.current) ? model.current : role.home)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Workspace", selection: $model.current) {
                        ForEach(shown) { w in Label(w.title, systemImage: w.icon).tag(w) }
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.titleAndIcon)
                    .help("Plan the service, perform it, run production, or set up the rig")
                }
                ToolbarItem(placement: .primaryAction) {
                    SettingsLink { Label("Settings", systemImage: "gearshape") }
                        .help("Settings: display, library and sync, SongSelect and AI, Planning Center, band, tempo, click and pad")
                }
            }
        #endif
    }

    @ViewBuilder private func page(_ w: Workspace) -> some View {
        switch w {
        case .plan: PlanView()
        case .perform: PerformView()
        case .production: ProductionView()
        case .rig: SettingsView(showsDoneButton: false, scope: .rig)
        case .settings: SettingsView(showsDoneButton: false)
        }
    }

    private func choose(_ r: DeviceRole) {
        roleRaw = r.rawValue
        if r == .band && band.role == .off { band.role = .follow }
        model.current = r.home
    }

    /// Tests and screenshots skip the question unless they ask for it.
    private static var skipRoleQuestion: Bool {
        let a = ProcessInfo.processInfo.arguments
        return a.contains("-skipRole") || (a.contains("-workspace") && !a.contains("-askRole"))
    }

    /// A file opened from AirDrop / Files / Mail: a .stageset loads the set; charts/PDFs import as songs.
    private func openReceived(_ url: URL) {
        if let host = url.host?.lowercased(), host == "www.usecues.app" || host == "usecues.app" {
            if url.pathComponents.count >= 3, url.pathComponents[1] == "join",
               let code = AccountStore.inviteCode(from: url.pathComponents[2]) {
                AccountStore.shared.pendingInvite = .init(id: code)
            }
            return      // only /join/ links come to the app
        }
        if url.pathExtension.lowercased() == "stageset" {
            do {
                let id = try library.importSetBundle(url)
                session.load(set: id)
                session.selectFirst()
                if shown.contains(.perform) { model.current = .perform }
            } catch {
                library.lastError = "Couldn't open set list: \(error.localizedDescription)"
            }
        } else if let m = Migrations.source(for: url) {
            model.migration = MigrationRequest(source: m.id, file: url)
        } else {
            library.importFiles([url])
        }
    }
}

/// Loads the rig for the library (and follows it when the library moves); offers first-run rig setup to leaders.
@available(iOS 18, macOS 14, *)
private struct RigHooks: ViewModifier {
    let base: URL
    let offerSetup: Bool
    @ObservedObject private var rig = RigStore.shared
    func body(content: Content) -> some View {
        content
            .onAppear {
                rig.configure(base: base)
                #if DEBUG
                // -demoRig: Helix, Morningstar and backing tracks with their usual rules (screenshots).
                if CommandLine.arguments.contains("-demoRig"), rig.profile.devices.isEmpty { rig.finishSetup(with: DeviceKind.allCases) }
                #endif
            }
            .onChange(of: base) { _, new in rig.configure(base: new) }
            .sheet(isPresented: Binding(get: { rig.needsSetup && offerSetup }, set: { rig.needsSetup = $0 })) { RigSetupView() }
    }
}

// MARK: - First launch: what's this device for?

@available(iOS 17, macOS 14, *)
struct RoleChooser: View {
    let choose: (DeviceRole) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(DeviceRole.allCases) { r in
                        Button { choose(r) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: r.icon)
                                    .font(.title2)
                                    .frame(width: 44, height: 44)
                                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(r.title).font(.headline).foregroundStyle(.primary)
                                    Text(r.blurb).font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("This only changes what this device shows. You can change it any time in Settings → Band.")
                }
            }
            .navigationTitle("What's this device for?")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }
}

// MARK: - Production

enum ProductionPage: String, CaseIterable, Identifiable {
    case mixer, switchers, stream, assistant, setup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mixer: return "Mixer"
        case .switchers: return "Switchers"
        case .stream: return "Stream"
        case .assistant: return "Mix assistant"
        case .setup: return "Setup"
        }
    }
    var icon: String {
        switch self {
        case .mixer: return "slider.vertical.3"
        case .switchers: return "rectangle.on.rectangle"
        case .stream: return "dot.radiowaves.left.and.right"
        case .assistant: return "wand.and.stars"
        case .setup: return "gearshape.2"
        }
    }
}

/// Front of house / stream desk: the mixer, video switchers and mix assistant as full screens.
@available(iOS 17, macOS 14, *)
struct ProductionView: View {
    @AppStorage("production.page") private var pageRaw = ProductionPage.mixer.rawValue
    @Environment(\.showsWorkspaceButton) private var showsWorkspaceButton
    private var page: ProductionPage { ProductionPage(rawValue: pageRaw) ?? .mixer }

    var body: some View {
        #if os(iOS)
        // A navigation bar of its own: on iPad the floating tab bar sits over anything at the very top otherwise.
        // Next to the workspace button, the page tabs go in that bar instead of a title (it only repeated the tab).
        NavigationStack {
            content(tabsInBar: showsWorkspaceButton)
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if showsWorkspaceButton { ToolbarItem(placement: .principal) { tabs(icons: false).frame(width: 560) } }
                }
                .workspaceButton()
        }
        #else
        content(tabsInBar: false)
        #endif
    }

    /// In the navigation bar a segmented picker shows only the icons of labels, so there it's words only.
    private func tabs(icons: Bool = true) -> some View {
        Picker("Show", selection: $pageRaw) {
            ForEach(ProductionPage.allCases) { p in
                if icons { Label(p.title, systemImage: p.icon).tag(p.rawValue) } else { Text(p.title).tag(p.rawValue) }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func content(tabsInBar: Bool) -> some View {
        VStack(spacing: 0) {
            if !tabsInBar {
                tabs()
                    .frame(maxWidth: 560)
                    .padding(.horizontal).padding(.vertical, 8)
                Divider()
            }
            switch page {
            case .mixer: MixerPanel(showsDone: false)
            case .switchers: SwitcherPanel(showsDone: false)
            case .stream: StreamMonitorView()
            case .assistant: StreamAssistantView(showsDone: false)
            case .setup: setup
            }
        }
    }

    @ViewBuilder private var setup: some View {
        let form = Form {
            // The same pages as Rig → Mixers and Video switchers: each device list with its MIDI mappings, then adding more.
            MixerSettingsSections(part: .devices)
            SwitcherSettingsSections(part: .devices)
            ProPresenterSettingsSections(part: .devices)
            MixerSettingsSections(part: .adding)
            SwitcherSettingsSections(part: .adding)
            ProPresenterSettingsSections(part: .adding)
        }
        .formStyle(.grouped)
        #if os(iOS)
        form
        #else
        NavigationStack { form.navigationTitle("Production setup") }
        #endif
    }
}

// MARK: - Rig strip (Perform)

/// What the rig is doing, at a glance, on the chart: MIDI in, band, mixer and room level, switchers.
/// Tap for details and a way to the Production and Rig workspaces.
@available(iOS 18, macOS 14, *)
struct RigStatusStrip: View {
    @EnvironmentObject private var midi: MIDIController
    @EnvironmentObject private var band: BandSync
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject private var mixer = MixerStore.shared
    @ObservedObject private var switchers = SwitcherStore.shared
    @ObservedObject private var assistant = StreamAssistant.shared
    @AppStorage(DeviceRole.key) private var roleRaw = ""
    @State private var showing = false

    private var role: DeviceRole { DeviceRole(rawValue: roleRaw) ?? .lead }

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "cable.connector").foregroundStyle(midiColor)
                if band.role != .off {
                    Image(systemName: band.role == .lead ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(bandColor)
                }
                if !mixer.mixers.isEmpty {
                    Image(systemName: "slider.vertical.3").foregroundStyle(mixerColor)
                }
                AssistantRoomReading { r in
                    Text("\(Int(r.average.rounded())) dBA")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(r.state == .under ? Color.secondary : Color.orange)
                }
                if !switchers.switchers.isEmpty {
                    if switchers.anyLive {
                        Text("LIVE").font(.caption2.bold()).padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.red, in: Capsule()).foregroundStyle(.white)
                    } else {
                        Image(systemName: "rectangle.on.rectangle").foregroundStyle(switcherColor)
                    }
                }
            }
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Rig status")
        .accessibilityLabel("Rig status")
        .popover(isPresented: $showing) { details }
    }

    private var midiColor: Color { midi.inputs.isEmpty ? .secondary : .green }
    private var bandColor: Color {
        band.leaderSilent || !band.silentFollowers.isEmpty ? .orange : band.peers.isEmpty ? .secondary : .green
    }
    private var mixerColor: Color {
        if assistant.running { return assistant.paused ? .orange : .green }
        return mixer.isConnected ? .green : .secondary
    }
    private var switcherColor: Color {
        switchers.switchers.contains { switchers.isConnected($0.id) } ? .green : .secondary
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("cable.connector", midiColor, "MIDI",
                midi.inputs.isEmpty ? "No MIDI inputs" : midi.inputs.map(\.name).prefix(3).joined(separator: ", "))
            if band.role != .off {
                row("person.3.fill", bandColor, "Band", band.statusText)
            }
            if !mixer.mixers.isEmpty {
                row("slider.vertical.3", mixerColor, "Mixer",
                    [mixer.active?.name, mixer.isConnected ? "connected" : "connects when a mixer panel opens",
                     assistant.running ? (assistant.paused ? "assistant paused" : "assistant on") : nil]
                        .compactMap { $0 }.joined(separator: " · "))
            }
            AssistantRoomReading { r in
                row("ear", r.state == .under ? .secondary : .orange, "Room",
                    "\(Int(r.average.rounded())) dBA" + (r.cut > 0.05 ? String(format: " · main down %.1f dB", r.cut) : ""))
            }
            if !switchers.switchers.isEmpty {
                row("rectangle.on.rectangle", switchers.anyLive ? .red : switcherColor, "Video switchers",
                    switchers.switchers.map { "\($0.name): \(switchers.isConnected($0.id) ? "connected" : "not connected")" }
                        .joined(separator: "\n"))
            }
            Divider()
            HStack {
                if role.workspaces.contains(.production) {
                    Button("Production", systemImage: "slider.vertical.3") { showing = false; model.current = .production }
                }
                if role.workspaces.contains(.rig) {
                    Button("Rig", systemImage: "cable.connector") { showing = false; model.current = .rig }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(minWidth: 280, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }

    private func row(_ icon: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
