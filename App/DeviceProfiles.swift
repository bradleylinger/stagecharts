import SwiftUI
import StageMIDI

/// Device profiles: the built-in ones, plus any `.stagedevice` files in the library's Devices folder.
enum ProfileStore {
    static let folderName = "Devices"
    static let fileExtension = "stagedevice"

    /// Built-ins first; a user file with the same id replaces the built-in.
    static func all(library base: URL?) -> [DeviceProfile] {
        var byID = Dictionary(uniqueKeysWithValues: BuiltInProfiles.all.map { ($0.id, $0) })
        for p in user(library: base) { byID[p.id] = p }
        return BuiltInProfiles.all.compactMap { byID[$0.id] } + byID.values.filter { BuiltInProfiles.profile($0.id) == nil }
            .sorted { $0.name < $1.name }
    }

    static func user(library base: URL?) -> [DeviceProfile] {
        guard let dir = base?.appendingPathComponent(folderName),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == fileExtension }.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? DeviceProfile.decode($0) }
        }
    }
}

extension DeviceKind {
    /// The profile this device is made from.
    func profileID(helixTarget: String) -> String {
        switch self {
        case .helix: return helixTarget == HelixTarget.stadium.rawValue ? BuiltInProfiles.helixStadium : BuiltInProfiles.helixNative
        case .morningstar: return BuiltInProfiles.mc8
        case .backingTracks: return BuiltInProfiles.playback
        }
    }
}

extension RigProfile {
    func profileID(_ k: DeviceKind) -> String { k.profileID(helixTarget: helix.target) }
    func deviceProfile(_ k: DeviceKind) -> DeviceProfile? { BuiltInProfiles.profile(profileID(k)) }

    /// The device's settings, keyed as its profile names them.
    func settingValues(_ k: DeviceKind) -> [String: Int] {
        switch k {
        case .helix:
            var s = ["snapshotCC": helix.snapshotCC, "switchFirstCC": helix.switchFirstCC]
            for (i, key) in ["guitarLevelCC", "guitarLowCC", "guitarHighCC"].enumerated() where helix.guitarCCs.indices.contains(i) {
                s[key] = helix.guitarCCs[i]
            }
            return s
        case .morningstar: return [:]
        case .backingTracks: return ["firstCC": backingTracks.firstCC]
        }
    }

    func channel(_ k: DeviceKind) -> Int {
        switch k {
        case .helix: return helix.channel
        case .morningstar: return 1
        case .backingTracks: return backingTracks.channel
        }
    }

    /// Sets one of a device's numbers and keeps the rules that send it in step.
    mutating func set(_ key: String, _ v: Int, for k: DeviceKind) {
        switch (k, key) {
        case (.helix, "snapshotCC"):
            helix.snapshotCC = v
            for i in rules.indices where rules[i].device == k.rawValue {
                if case .controlChange(_, .snapshot) = rules[i].action { rules[i].action = .controlChange(number: v, value: .snapshot) }
            }
        case (.helix, "guitarLevelCC"), (.helix, "guitarLowCC"), (.helix, "guitarHighCC"):
            let i = ["guitarLevelCC", "guitarLowCC", "guitarHighCC"].firstIndex(of: key) ?? 0
            while helix.guitarCCs.count < 3 { helix.guitarCCs.append(14 + helix.guitarCCs.count) }
            helix.guitarCCs[i] = v
            for j in rules.indices where rules[j].device == k.rawValue {
                if case .guitarEQ = rules[j].action { rules[j].action = .guitarEQ(ccs: helix.guitarCCs) }
            }
        case (.helix, "switchFirstCC"):
            helix.switchFirstCC = v
        case (.backingTracks, "firstCC"):
            backingTracks.firstCC = v
            for i in rules.indices where rules[i].device == k.rawValue {
                if case .controlChangePerSong(_, let value) = rules[i].action { rules[i].action = .controlChangePerSong(first: v, value: value) }
            }
        default:
            break
        }
    }

    mutating func setChannel(_ c: Int, for k: DeviceKind) {
        switch k {
        case .helix: helix.channel = c
        case .backingTracks: backingTracks.channel = c
        case .morningstar: return
        }
        for i in rules.indices where rules[i].device == k.rawValue { rules[i].channel = c }
    }
}

/// A device's channel and numbers, drawn from its profile's settings.
@available(iOS 18, macOS 14, *)
struct DeviceNumbersSection: View {
    let kind: DeviceKind
    var showsChannel = true
    var footer: String? = nil
    /// A name field first (Playback: which app).
    var name: (label: String, text: Binding<String>)? = nil
    @ObservedObject private var rig = RigStore.shared

    var body: some View {
        if let profile = rig.profile.deviceProfile(kind) {
            let values = rig.profile.settingValues(kind)
            Section {
                if let name {
                    LabeledContent(name.label) { TextField(name.label, text: name.text).multilineTextAlignment(.trailing) }
                }
                if showsChannel {
                    Stepper("Channel: \(rig.profile.channel(kind))", value: Binding(get: { rig.profile.channel(kind) },
                            set: { c in var p = rig.profile; p.setChannel(c, for: kind); rig.profile = p }), in: 1...16)
                }
                ForEach(profile.settings) { s in
                    let v = values[s.key] ?? s.default
                    Stepper(label(s, v, profile: profile, values: values), value: Binding(get: { v }, set: { n in
                        var p = rig.profile; p.set(s.key, n, for: kind); rig.profile = p
                    }), in: s.lo...s.hi)
                }
            } header: {
                Text("Connection")
            } footer: {
                Text(footer ?? "The numbers your \(profile.name) is mapped to.")
            }
        }
    }

    /// "Switch 1 CC: 49 (Switches 1–6 = 49–54)".
    private func label(_ s: DeviceProfile.Setting, _ v: Int, profile: DeviceProfile, values: [String: Int]) -> String {
        guard let span = profile.span(of: s.key, settings: values) else { return "\(s.title): \(v)" }
        let t = span.port.title
        let plural = ["ch", "sh", "s", "x"].contains(where: t.hasSuffix) ? t + "es" : t + "s"
        return "\(s.title): \(v) (\(plural) 1–\(span.port.count) = \(span.first)–\(span.last))"
    }
}
