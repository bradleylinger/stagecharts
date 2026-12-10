import Foundation
import StageMIDI
import ProPresenterKit

/// This device's mixer, switcher and ProPresenter MIDI mappings and the MIDI that triggers them.
struct DeviceMappings: Codable, Equatable {
    var mixerButtons: [MixerButton] = []
    var switcherButtons: [SwitcherButton] = []
    var proPresenterButtons: [ProPresenterButton] = []

    init(mixerButtons: [MixerButton] = [], switcherButtons: [SwitcherButton] = [], proPresenterButtons: [ProPresenterButton] = []) {
        self.mixerButtons = mixerButtons
        self.switcherButtons = switcherButtons
        self.proPresenterButtons = proPresenterButtons
    }

    // Skips any a newer version made that this one doesn't understand, rather than losing them all.
    enum CodingKeys: String, CodingKey { case mixerButtons, switcherButtons, proPresenterButtons }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mixerButtons = (try? c.decodeIfPresent(LossyList<MixerButton>.self, forKey: .mixerButtons))?.items ?? []
        switcherButtons = (try? c.decodeIfPresent(LossyList<SwitcherButton>.self, forKey: .switcherButtons))?.items ?? []
        proPresenterButtons = (try? c.decodeIfPresent(LossyList<ProPresenterButton>.self, forKey: .proPresenterButtons))?.items ?? []
    }
}

/// The MIDI mappings that work mixers and switchers, kept per device like its StageCharts mappings: a controller's
/// MIDI arrives at the device it's plugged into, so the mapping belongs there. Shared mappings made every device
/// with that mixer act on one press (a mute toggled twice did nothing). Saved in this device's settings and in rig
/// exports.
@MainActor
final class DeviceMappingStore: ObservableObject {
    static let shared = DeviceMappingStore()
    private static let key = "deviceMappings"
    private static let adoptedKey = "deviceMappings.adoptedShared"

    @Published var mixerButtons: [MixerButton] = [] {
        didSet { if mixerButtons != oldValue { changed() } }
    }
    @Published var switcherButtons: [SwitcherButton] = [] {
        didSet { if switcherButtons != oldValue { changed() } }
    }
    @Published var proPresenterButtons: [ProPresenterButton] = [] {
        didSet { if proPresenterButtons != oldValue { changed() } }
    }

    var all: DeviceMappings {
        get { DeviceMappings(mixerButtons: mixerButtons, switcherButtons: switcherButtons, proPresenterButtons: proPresenterButtons) }
        set {
            mixerButtons = newValue.mixerButtons
            switcherButtons = newValue.switcherButtons
            proPresenterButtons = newValue.proPresenterButtons
        }
    }

    /// The mixers (by saved name) that mappings with MIDI use.
    var mixerNames: Set<String> { Set(mixerButtons.filter { $0.trigger != nil }.map(\.mixer)) }
    /// The switchers (by saved name) that mappings with MIDI use.
    var switcherNames: Set<String> { Set(switcherButtons.filter { $0.trigger != nil }.map(\.switcher)) }

    private init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let m = try? JSONDecoder().decode(DeviceMappings.self, from: d) {
            mixerButtons = m.mixerButtons
            switcherButtons = m.switcherButtons
            proPresenterButtons = m.proPresenterButtons
        }
    }

    /// What learning a message for mapping `id` is called (by the list it's in).
    func learnTarget(_ id: UUID) -> LearnTarget? {
        if mixerButtons.contains(where: { $0.id == id }) { return .mixerButton(id) }
        if switcherButtons.contains(where: { $0.id == id }) { return .switcherButton(id) }
        if proPresenterButtons.contains(where: { $0.id == id }) { return .proPresenterButton(id) }
        return nil
    }

    /// Takes mapping `id` off every list.
    func remove(_ ids: Set<UUID>) {
        mixerButtons.removeAll { ids.contains($0.id) }
        switcherButtons.removeAll { ids.contains($0.id) }
        proPresenterButtons.removeAll { ids.contains($0.id) }
    }

    /// Every mapping's (id, name, trigger, what it does) for "already used" questions and lists.
    var everyMapping: [(id: UUID, name: String, trigger: MIDITrigger?, device: String, what: String)] {
        mixerButtons.map { ($0.id, $0.name, $0.trigger, $0.mixer, $0.action.summary()) }
            + switcherButtons.map { ($0.id, $0.name, $0.trigger, $0.switcher, $0.action.summary.capitalizedFirst) }
            + proPresenterButtons.map { ($0.id, $0.name, $0.trigger, $0.computer, $0.command.summary) }
    }

    /// Once per device: takes the mappings the rig used to share (rig.json from before they were per device) for the
    /// mixers and switchers set up here. rig.json keeps them, so a device still on an older version isn't left without.
    func adoptShared(from rig: RigProfile) {
        guard !UserDefaults.standard.bool(forKey: Self.adoptedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.adoptedKey)
        let mixers = Set(MixerStore.shared.mixers.map { $0.name.lowercased() })
        let switchers = SwitcherStore.shared
        let mine = Set(mixerButtons.map(\.id) + switcherButtons.map(\.id))
        mixerButtons += rig.mixerButtons.filter { !mine.contains($0.id) && mixers.contains($0.mixer.lowercased()) }
        switcherButtons += rig.switcherButtons.filter { !mine.contains($0.id) && switchers.switcher(named: $0.switcher) != nil }
    }

    /// Keeps the mixers and switchers these (and the rig's switcher song rules) use connected.
    func refreshStandby() {
        MixerRemote.shared.standby(names: mixerNames)
        SwitcherStore.shared.standby(names: RigStore.shared.profile.ruleSwitcherNames.union(switcherNames))
    }

    private func changed() {
        if let d = try? JSONEncoder().encode(all) { UserDefaults.standard.set(d, forKey: Self.key) }
        refreshStandby()
    }
}
