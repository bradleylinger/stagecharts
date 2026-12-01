import Foundation

/// A job the player gives one of their controller's knobs (or expression pedals) in every AI preset.
/// Knobs without a role are Claude's to assign per preset.
enum KnobRole: String, CaseIterable, Identifiable, Codable {
    case volume, drive, wah, delayMix, reverbMix
    var id: String { rawValue }

    var title: String {
        switch self {
        case .volume: return "Volume pedal"
        case .drive: return "Drive pedal's gain"
        case .wah: return "Wah pedal"
        case .delayMix: return "Delay mix"
        case .reverbMix: return "Reverb mix"
        }
    }
    /// How the preset's control list names it: "Knob 2: Scream 808 Gain (your drive)".
    var note: String {
        switch self {
        case .volume: return "your volume pedal"
        case .drive: return "your drive knob"
        case .wah: return "your wah pedal"
        case .delayMix: return "your delay mix"
        case .reverbMix: return "your reverb mix"
        }
    }
    /// The settings the knob takes, in order of preference.
    var params: [String] {
        switch self {
        case .volume, .wah: return ["Pedal"]
        case .drive: return ["Gain", "Drive", "Fuzz", "Sustain", "Boost"]
        case .delayMix, .reverbMix: return ["Mix"]
        }
    }
    /// Helix Native: does the model with this id and category fit?
    func fits(native id: String, category: String) -> Bool {
        switch self {
        case .volume: return id.hasPrefix("HD2_VolPanVol")
        case .drive: return id.contains("Dist")
        case .wah: return category.hasPrefix("wah")
        case .delayMix: return category == "delay"
        case .reverbMix: return category == "reverb"
        }
    }
    /// Helix Stadium: does a model of this category fit?
    func fits(stadium category: String) -> Bool {
        switch self {
        case .volume: return category == "volume"
        case .drive: return category == "distortion"
        case .wah: return category == "wah"
        case .delayMix: return category == "delay"
        case .reverbMix: return category == "reverb"
        }
    }
    /// What Claude is told about the knob (the volume pedal is a block StageCharts adds itself).
    func prompt(knob n: Int) -> String? {
        switch self {
        case .volume: return nil
        case .drive:
            return "Knob \(n) is the player's drive knob: include at least one drive / boost / fuzz block and put Knob \(n) on "
                + "its gain (Gain, Drive, Fuzz or Sustain), sweeping from a light push to plenty, so the player can pull "
                + "the drive back or dig in per song and section."
        case .wah:
            return "Knob \(n) is the player's wah (expression) pedal: when the tones suit a wah, include one; StageCharts "
                + "puts its Pedal on Knob \(n)."
        case .delayMix:
            return "Knob \(n) rides the delay mix: include a delay and leave its Mix out of snapshot changes; StageCharts "
                + "puts its Mix on Knob \(n)."
        case .reverbMix:
            return "Knob \(n) rides the reverb mix: include a reverb and leave its Mix out of snapshot changes; StageCharts "
                + "puts its Mix on Knob \(n)."
        }
    }
}

/// Settings → Helix → Live controls and layout, readable from any thread.
enum HelixControls {
    static let rolesKey = "helixKnobRoles"
    static let layoutKey = "helixDSPLayout"

    /// Knob number → its role. Before 1.1 the volume pedal (Knob 1) and drive (Knob 2) were on/off switches.
    static var roles: [Int: KnobRole] {
        let d = UserDefaults.standard
        if let saved = d.dictionary(forKey: rolesKey) as? [String: String] {
            return Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in
                guard let n = Int(k), let r = KnobRole(rawValue: v) else { return nil }
                return (n, r)
            })
        }
        // Someone who used Helix presets before keeps what they had (both were on unless turned off).
        let usedBefore = ["helixVolumePedal", "helixDriveKnob", "helixPresetsBookmark", "helixKnobs"].contains { d.object(forKey: $0) != nil }
        guard usedBefore else { return [:] }
        var r: [Int: KnobRole] = [:]
        if d.object(forKey: "helixVolumePedal") as? Bool ?? true { r[1] = .volume }
        if d.object(forKey: "helixDriveKnob") as? Bool ?? true { r[2] = .drive }
        return r
    }
    static func setRoles(_ r: [Int: KnobRole]) {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: r.map { (String($0.key), $0.value.rawValue) }), forKey: rolesKey)
    }
    /// The knob the player's volume pedal is on, if any.
    static var volumeKnob: Int? { roles.first { $0.value == .volume }?.key }

    /// Where the second DSP (Stadium: Path 2) starts.
    enum Layout: String, CaseIterable, Identifiable {
        case oneDSP, claude, atAmp
        var id: String { rawValue }
        func title(stadium: Bool) -> String {
            switch self {
            case .oneDSP: return stadium ? "One path" : "One DSP"
            case .claude: return stadium ? "Both paths, Claude decides the split" : "Both DSPs, Claude decides the split"
            case .atAmp: return stadium ? "Both paths, Path 2 starts at the amp" : "Both DSPs, DSP 2 starts at the amp"
            }
        }
    }
    static var layout: Layout {
        let d = UserDefaults.standard
        if let l = d.string(forKey: layoutKey).flatMap(Layout.init(rawValue:)) { return l }
        return d.object(forKey: "helixTwoDSP") as? Bool == false ? .oneDSP : .claude
    }

    /// "Knob 1 volume pedal, Knob 2 drive pedal's gain" for a preset's settings line.
    static var summary: String? {
        let r = roles.sorted { $0.key < $1.key }
        guard !r.isEmpty else { return nil }
        return r.map { "Knob \($0.key) \($0.value.title.lowercased())" }.joined(separator: ", ")
    }
}
