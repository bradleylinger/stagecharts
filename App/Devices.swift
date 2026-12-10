import SwiftUI
import CoreMIDI
import StageMIDI

// MARK: - Devices

/// Gear StageCharts talks to. Settings shows a device's page only after it's added, so someone with
/// just an iPad and charts never sees Helix or Morningstar screens.
enum DeviceKind: String, CaseIterable, Identifiable, Codable {
    case helix, morningstar, backingTracks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .helix: return "Helix"
        case .morningstar: return "Morningstar"
        case .backingTracks: return "Backing tracks"
        }
    }

    /// One line for the Add device menu and first-run setup.
    var blurb: String {
        switch self {
        case .helix: return "Helix Native or Stadium Native: presets, snapshots, guitar EQ"
        case .morningstar: return "Morningstar MIDI controller: switch names for each song"
        case .backingTracks: return "Playback or another backing-track app: follows the song you open"
        }
    }

    var icon: String {
        switch self {
        case .helix: return "guitars"
        case .morningstar: return "rectangle.grid.2x2"
        case .backingTracks: return "play.square.stack"
        }
    }

    var color: Color {
        switch self {
        case .helix: return .indigo
        case .morningstar: return .brown
        case .backingTracks: return .mint
        }
    }

    var keywords: String {
        switch self {
        case .helix: return "line 6 helix native stadium guitar preset patch tone amp snapshot hlx hsp ai eq"
        case .morningstar: return "mc8 mc6 morningstar controller footswitch labels bank names"
        case .backingTracks: return "playback multitracks loop community backing tracks setlist song follow"
        }
    }
}

// MARK: - Rig profile (rig.json in the library)

/// Everything about one rig that should be the same on every device sharing the library: which devices
/// are in it, their numbers, and what StageCharts sends when a song opens. Things that differ per machine
/// (which port a device is plugged into, display, band role) stay in that machine's settings.
struct RigProfile: Codable, Equatable {
    struct Helix: Codable, Equatable {
        var channel = 1
        var target = HelixTarget.native.rawValue
        var snapshotCC = 69
        var guitarCCs = [14, 15, 16]
        var switchFirstCC = 49
    }
    struct Morningstar: Codable, Equatable {
        var model = 4                   // Morningstar's SysEx model ID (MC8 = 4)
        var bankName = "StageCharts"
        var switchPresets = "ABCDEF"    // presets carrying Helix Switches 1–6, in order ("-" = not named)
    }
    struct BackingTracks: Codable, Equatable {
        var name = "Playback"
        var channel = 3
        var firstCC = 101
    }

    var version = 1
    var devices: [DeviceKind] = []
    var helix = Helix()
    var morningstar = Morningstar()
    var backingTracks = BackingTracks()
    var rules: [SongRule] = []
    /// Names for controller messages ("MC8 Switch A" for CC 80), keyed by `MIDITrigger.nameKey`.
    var controlNames: [String: String] = [:]
    /// Devices made from any profile (the player's own, or a shared .stagedevice file).
    var customDevices: [CustomDevice] = []
    /// Old: mixer and switcher MIDI mappings, from when the rig shared them. They're per device now
    /// (`DeviceMappingStore`); each device takes these once, and they stay in the file for older versions.
    var switcherButtons: [SwitcherButton] = []
    var mixerButtons: [MixerButton] = []

    init() {}

    // Tolerant decoding: files from other versions may lack keys.
    enum CodingKeys: String, CodingKey { case version, devices, helix, morningstar, backingTracks, rules, controlNames, customDevices, switcherButtons, mixerButtons }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        devices = ((try? c.decodeIfPresent([String].self, forKey: .devices)) ?? []).compactMap(DeviceKind.init(rawValue:))
        helix = (try? c.decodeIfPresent(Helix.self, forKey: .helix)) ?? Helix()
        morningstar = (try? c.decodeIfPresent(Morningstar.self, forKey: .morningstar)) ?? Morningstar()
        backingTracks = (try? c.decodeIfPresent(BackingTracks.self, forKey: .backingTracks)) ?? BackingTracks()
        rules = (try? c.decodeIfPresent(LossyRules.self, forKey: .rules))?.rules ?? []
        controlNames = (try? c.decodeIfPresent([String: String].self, forKey: .controlNames)) ?? [:]
        customDevices = (try? c.decodeIfPresent([CustomDevice].self, forKey: .customDevices)) ?? []
        // Skips any a newer version made that this one doesn't understand, rather than losing them all.
        switcherButtons = (try? c.decodeIfPresent(LossyList<SwitcherButton>.self, forKey: .switcherButtons))?.items ?? []
        mixerButtons = (try? c.decodeIfPresent(LossyList<MixerButton>.self, forKey: .mixerButtons))?.items ?? []
    }

    /// The switchers (by saved name) that song rules use.
    var ruleSwitcherNames: Set<String> {
        Set(rules.compactMap { r -> String? in
            if r.enabled, case .switcher(let name, _) = r.action { return name }
            return nil
        })
    }

    static let fileName = "rig.json"

    /// The rules a device starts with when it's added.
    func defaultRules(for k: DeviceKind) -> [SongRule] {
        switch k {
        case .helix: return [SongRuleTemplates.helixSnapshot(channel: helix.channel, cc: helix.snapshotCC),
                             SongRuleTemplates.helixGuitar(channel: helix.channel, ccs: helix.guitarCCs)]
        case .morningstar: return [SongRuleTemplates.morningstarLabels()]
        case .backingTracks: return [SongRuleTemplates.backingTracksSong(channel: backingTracks.channel,
                                                                         firstCC: backingTracks.firstCC)]
        }
    }

    /// Every rule a device can have: its defaults, then ones the player can add (a Program Change per song).
    func offeredRules(for k: DeviceKind) -> [SongRule] {
        switch k {
        case .helix: return defaultRules(for: k) + [SongRuleTemplates.helixPreset(channel: helix.channel)]
        default: return defaultRules(for: k)
        }
    }

    /// Starter rigs for first-run setup and Settings → Rig.
    enum Template: String, CaseIterable, Identifiable {
        case chartsOnly, helixMorningstar, backingTracks
        var id: String { rawValue }
        var title: String {
            switch self {
            case .chartsOnly: return "Charts only"
            case .helixMorningstar: return "Helix + Morningstar"
            case .backingTracks: return "Backing tracks"
            }
        }
        var detail: String {
            switch self {
            case .chartsOnly: return "No devices. Turn pages by touch, keyboard, a page-turner pedal or MIDI."
            case .helixMorningstar: return "Helix snapshots and guitar EQ for each song, Morningstar switch names."
            case .backingTracks: return "Your backing-track app opens the same song as StageCharts."
            }
        }
        var devices: [DeviceKind] {
            switch self {
            case .chartsOnly: return []
            case .helixMorningstar: return [.helix, .morningstar]
            case .backingTracks: return [.backingTracks]
            }
        }
    }
}

/// A rig plus the MIDI settings that go with it, for Export / Import.
struct RigBundle: Codable {
    var rig: RigProfile
    var mapping: MIDIMapping?
    var routes: [MIDIRoute]?
    var map: RigMIDIMap?
    /// This device's mixer and switcher mappings (older exports have them in `rig`).
    var deviceMappings: DeviceMappings?
}

// MARK: - Store

@MainActor
final class RigStore: ObservableObject {
    static let shared = RigStore()

    @Published var profile = RigProfile() {
        didSet {
            if profile != oldValue { mirror(); save() }
            if profile.ruleSwitcherNames != oldValue.ruleSwitcherNames { DeviceMappingStore.shared.refreshStandby() }
        }
    }
    /// True after first launch found nothing set up: offer "What's in your rig?".
    @Published var needsSetup = false
    /// This machine sends song-open messages (off on a band follower, or when turned off here).
    @AppStorage("rigSendsHere") var sendsHere = true

    private(set) var base: URL?
    private(set) var lastSong = SongContext()
    private var lastSwitchNames: [String] = []
    private var pending: Task<Void, Never>?

    private init() {
        profile = Self.migrated(from: .standard)    // until the library is known (not mirrored yet: that would
    }                                               // make a new user look like a Helix user on first configure)

    var kinds: [DeviceKind] { profile.devices }
    func contains(_ k: DeviceKind) -> Bool { profile.devices.contains(k) }

    func add(_ k: DeviceKind) {
        guard !contains(k) else { return }
        var p = profile
        p.devices.append(k)
        if !p.rules.contains(where: { $0.device == k.rawValue }) { p.rules += p.defaultRules(for: k) }
        profile = p
    }

    /// Hides the device's page and stops its rules. Settings and rules are kept for when it's added again.
    func remove(_ k: DeviceKind) { profile.devices.removeAll { $0 == k } }

    func apply(_ t: RigProfile.Template) {
        var p = profile
        p.devices = t.devices
        p.rules = t.devices.flatMap { p.defaultRules(for: $0) }
        profile = p
        UserDefaults.standard.set(true, forKey: "rigSetupDone")
        needsSetup = false
    }

    func finishSetup(with kinds: [DeviceKind]) {
        for k in kinds { add(k) }
        UserDefaults.standard.set(true, forKey: "rigSetupDone")
        needsSetup = false
    }

    // MARK: Library file

    /// Called when the library is known or moves. Loads rig.json, or builds it once from this machine's settings.
    func configure(base: URL) {
        guard base != self.base else { return }
        self.base = base
        let url = base.appendingPathComponent(RigProfile.fileName)
        let local = Self.migrated(from: .standard)
        if let d = try? Data(contentsOf: url), let loaded = try? JSONDecoder().decode(RigProfile.self, from: d) {
            var p = loaded
            // Another device wrote the rig first: on this machine's first run, keep anything it already used.
            let firstRunHere = !UserDefaults.standard.bool(forKey: "rigMigrated")
            for k in local.devices where firstRunHere && !p.devices.contains(k) {
                p.devices.append(k)
                if !p.rules.contains(where: { $0.device == k.rawValue }) {
                    p.rules += local.rules.filter { $0.device == k.rawValue }
                }
            }
            // Only one switch-names rule makes sense: keep the one that's on (else the first).
            let labels = p.rules.filter { $0.action == .switchLabels }
            if labels.count > 1, let keep = labels.first(where: \.enabled) ?? labels.first {
                p.rules.removeAll { $0.action == .switchLabels && $0.id != keep.id }
            }
            profile = p
            if p != loaded { save() }
        } else {
            profile = local
            save()
            needsSetup = local.devices.isEmpty && !UserDefaults.standard.bool(forKey: "rigSetupDone")
        }
        UserDefaults.standard.set(true, forKey: "rigMigrated")
        mirror()
        DeviceMappingStore.shared.adoptShared(from: profile)
        DeviceMappingStore.shared.refreshStandby()
    }

    /// Reads rig.json again (another device changed it, e.g. through Google Drive sync).
    func reload() {
        guard let base else { return }
        self.base = nil
        configure(base: base)
    }

    private func save() {
        guard let base else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(profile).write(to: base.appendingPathComponent(RigProfile.fileName), options: .atomic)
    }

    /// Builds a rig from the settings of versions before rig.json (nothing new is turned on).
    static func migrated(from d: UserDefaults) -> RigProfile {
        var p = RigProfile()
        if let saved = d.array(forKey: "devices") as? [String] {
            p.devices = saved.compactMap(DeviceKind.init(rawValue:))       // chosen in 1.1's Devices list
        } else {
            let helixKeys = ["helixTarget", "helixChannel", "helixPresetsBookmark", "helixSendSnapshots", "helixGuitarBlock"]
            if helixKeys.contains(where: { d.object(forKey: $0) != nil }) { p.devices.append(.helix) }
            if d.bool(forKey: MC8Link.enabledKey) || d.integer(forKey: MC8Link.outputKey) != 0 { p.devices.append(.morningstar) }
        }
        p.helix.channel = max(1, min(16, d.object(forKey: "helixChannel") as? Int ?? 1))
        p.helix.target = d.string(forKey: "helixTarget") ?? HelixTarget.native.rawValue
        p.helix.snapshotCC = d.object(forKey: "helixSnapshotCC") as? Int ?? 69
        p.helix.guitarCCs = d.array(forKey: "helixGuitarCCs") as? [Int] ?? [14, 15, 16]
        p.helix.switchFirstCC = d.object(forKey: "helixSwitchFirstCC") as? Int ?? 49
        p.morningstar.bankName = d.string(forKey: MC8Link.bankKey) ?? "StageCharts"
        p.morningstar.model = d.object(forKey: "mc8Model") as? Int ?? 4
        // Versions before 1.1 always used B C D F G H (A and E paged); keep that for anyone who had a Morningstar.
        p.morningstar.switchPresets = d.string(forKey: "mc8SwitchPresets")
            ?? (p.devices.contains(.morningstar) ? "BCDFGH" : RigProfile.Morningstar().switchPresets)
        p.rules = [
            SongRuleTemplates.helixSnapshot(channel: p.helix.channel, cc: p.helix.snapshotCC,
                                            enabled: d.object(forKey: "helixSendSnapshots") as? Bool ?? true),
            SongRuleTemplates.helixGuitar(channel: p.helix.channel, ccs: p.helix.guitarCCs,
                                          enabled: d.object(forKey: "helixGuitarBlock") as? Bool ?? true),
            SongRuleTemplates.morningstarLabels(enabled: d.bool(forKey: MC8Link.enabledKey)),
        ].filter { r in p.devices.contains { $0.rawValue == r.device } }
        return p
    }

    /// Copies device numbers into the settings older code reads (and the MIDI thread, which can't use this store).
    private func mirror() {
        let d = UserDefaults.standard
        d.set(profile.devices.map(\.rawValue), forKey: "devices")
        d.set(profile.helix.channel, forKey: "helixChannel")
        d.set(profile.helix.target, forKey: "helixTarget")
        d.set(profile.helix.snapshotCC, forKey: "helixSnapshotCC")
        d.set(profile.helix.guitarCCs, forKey: "helixGuitarCCs")
        d.set(profile.helix.switchFirstCC, forKey: "helixSwitchFirstCC")
        d.set(profile.morningstar.model, forKey: "mc8Model")
        d.set(profile.morningstar.bankName, forKey: MC8Link.bankKey)
        d.set(profile.morningstar.switchPresets, forKey: "mc8SwitchPresets")
        if let r = rule(.helix, snapshot: true) { d.set(r.enabled, forKey: "helixSendSnapshots") }
        d.set(labelsEnabled, forKey: MC8Link.enabledKey)
    }

    // MARK: Rules

    /// The Helix snapshot rule (snapshot: true) or guitar EQ rule, if the rig has one.
    func rule(_ k: DeviceKind, snapshot: Bool) -> SongRule? {
        profile.rules.first { r in
            guard r.device == k.rawValue else { return false }
            if case .guitarEQ = r.action { return !snapshot }
            if case .controlChange(_, .snapshot) = r.action { return snapshot }
            return false
        }
    }

    var labelsEnabled: Bool {
        contains(.morningstar) && profile.rules.contains { $0.action == .switchLabels && $0.enabled }
    }

    func binding(for id: UUID) -> Binding<SongRule>? {
        guard profile.rules.contains(where: { $0.id == id }) else { return nil }
        return Binding(get: { self.profile.rules.first { $0.id == id } ?? SongRuleTemplates.customCC() },
                       set: { new in if let i = self.profile.rules.firstIndex(where: { $0.id == id }) { self.profile.rules[i] = new } })
    }

    /// Turns a device's rule of one kind on or off, adding it if the rig doesn't have one.
    func setEnabled(_ on: Bool, where match: (SongRule) -> Bool, otherwise make: () -> SongRule) {
        if let i = profile.rules.firstIndex(where: match) { profile.rules[i].enabled = on }
        else if on { profile.rules.append(make()) }
    }

    /// A rule is live when it's on and its device (if any) is in the rig.
    func isLive(_ r: SongRule) -> Bool {
        guard r.enabled else { return false }
        if let id = CustomDevice.id(from: r.device) { return profile.customDevices.contains { $0.id == id } }
        return r.device.flatMap(DeviceKind.init(rawValue:)).map(contains) ?? true
    }

    /// A song opened: run the rules after a short settle, so flicking past songs sends nothing.
    func songOpened(_ song: SongContext, switchNames: [String], follower: Bool, midi: MIDIController) {
        lastSong = song
        lastSwitchNames = switchNames
        pending?.cancel()
        guard sendsHere, !follower else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            for r in self.profile.rules where r.section == nil && self.isLive(r) { self.run(r, song, midi: midi) }
        }
    }

    /// The chart went to a section (pedal, keyboard, a Playback cue): runs the rules for sections with its name.
    func sectionStarted(_ name: String, follower: Bool, midi: MIDIController) {
        guard sendsHere, !follower else { return }
        for r in profile.rules where isLive(r) && r.matches(section: name) { run(r, midi: midi) }
    }

    /// Runs one rule now (Send now, or after an edit) for `song`, or the song that last opened.
    func run(_ r: SongRule, _ song: SongContext? = nil, midi: MIDIController) {
        let s = song ?? lastSong
        if r.action == .switchLabels {
            if contains(.morningstar) { MC8Link.shared.label(switches: lastSwitchNames) }
        } else if case .switcher(let name, let action) = r.action {
            SwitcherStore.shared.perform(action, on: name, manual: false, label: r.name)
        } else {
            midi.send(rule: r, song: s)
        }
    }

    /// Runs the live Helix snapshot or guitar rule now (the song's snapshot or guitar was just changed).
    func runHelix(snapshot: Bool, _ song: SongContext, midi: MIDIController) {
        lastSong.snapshot = song.snapshot ?? lastSong.snapshot
        lastSong.guitar = song.guitar ?? lastSong.guitar
        guard sendsHere, let r = rule(.helix, snapshot: snapshot), isLive(r) else { return }
        midi.send(rule: r, song: song)
    }
}


extension MIDITrigger {
    /// Identifies the message for naming, whatever channel it was learned on: "controlChange-80".
    var nameKey: String { "\(kind.rawValue)-\(number)" }
}


/// A per-song value the set list asks for: one a live rule sends (the Helix snapshot, a preset number…).
struct SongValueField: Identifiable, Equatable {
    var key: String             // "guitarProcessor.preset"
    var title: String           // "Select preset"
    var deviceName: String
    var color: Color
    var lo: Int, hi: Int        // as sent
    var shownFrom: Int          // 1 when 0 is shown as "1"
    var id: String { key }
}

extension RigStore {
    /// The song values live rules send, described by the device profile's matching input.
    var songValueFields: [SongValueField] {
        var out: [SongValueField] = []
        for r in profile.rules where isLive(r) {
            if let key = r.songValueKey, !out.contains(where: { $0.key == key }), let d = customDevice(r.device),
               let parts = SongValueKey.parts(key), d.profile.kind.rawValue == parts.role,
               let input = d.profile.inputs.first(where: { $0.songValue == parts.value }) {
                let range = input.value?.range ?? [0, 127]
                out.append(SongValueField(key: key, title: input.title, deviceName: d.name, color: .teal,
                                          lo: range.first ?? 0, hi: range.last ?? 127,
                                          shownFrom: input.value?.shownFrom ?? (input.message == .programChange ? 1 : 0)))
                continue
            }
            guard let key = r.songValueKey, !out.contains(where: { $0.key == key }),
                  let k = r.device.flatMap(DeviceKind.init(rawValue:)), let p = profile.deviceProfile(k),
                  let parts = SongValueKey.parts(key), p.kind.rawValue == parts.role,
                  let input = p.inputs.first(where: { $0.songValue == parts.value }) else { continue }
            let range = input.value?.range ?? [0, 127]
            out.append(SongValueField(key: key, title: input.title, deviceName: k.title, color: k.color,
                                      lo: range.first ?? 0, hi: range.last ?? 127,
                                      shownFrom: input.value?.shownFrom ?? (input.message == .programChange ? 1 : 0)))
        }
        return out
    }
}

/// Decodes a list, skipping items this version can't read.
struct LossyList<T: Decodable>: Decodable {
    var items: [T] = []
    private struct Skip: Decodable {}
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let x = try? c.decode(T.self) { items.append(x) } else { _ = try? c.decode(Skip.self) }
        }
    }
}
