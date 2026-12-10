import Foundation

/// What a channel is, for the livestream assistant.
public enum AutoMixRole: String, Codable, CaseIterable, Sendable {
    case speech, leadVocal, vocal, instrument, ignore

    public var title: String {
        switch self {
        case .speech: return "Speaking"
        case .leadVocal: return "Lead vocal"
        case .vocal: return "Vocal"
        case .instrument: return "Instrument"
        case .ignore: return "Leave alone"
        }
    }
}

public struct AutoMixSettings: Codable, Equatable, Sendable {
    /// How loud the whole stream mix should be (short-term LUFS before any limiter).
    public var target: Double = -20
    /// Lead vocal above each instrument (LU).
    public var leadLift: Double = 4
    /// Speaking over music (e.g. prayer over a pad): music sits this far under the voice.
    public var bedDepth: Double = 12
    /// Furthest the assistant moves a fader from where you set it (dB, each way).
    public var range: Double = 6
    /// Fader speed (dB per second); cuts go twice as fast as boosts.
    public var speed: Double = 1
    /// Ignore differences smaller than this (LU), so faders don't fidget.
    public var deadband: Double = 1.5
    /// A channel counts as playing when it's this far above its own noise floor and above `gate`.
    public var openAbove: Double = 12
    public var gate: Double = -55
    /// A channel still counts as playing this long after it goes quiet (s), so pauses between sentences or
    /// phrases don't make the mix pump. Its own fader isn't moved during the pause.
    public var release: Double = 5
    /// After you move a fader yourself, the assistant leaves it alone this long (s), then works from your setting.
    public var holdAfterTouch: Double = 30
    public init() {}
}

/// One channel as the assistant sees it each step.
public struct AutoMixChannel: Sendable {
    public var role: AutoMixRole
    /// Your preference relative to the role (LU): +2 = a bit louder than the others.
    public var offset: Double
    /// Loudness of the channel's own signal before its fader (from the USB feed).
    public var momentary: Double
    public var shortTerm: Double
    public var noiseFloor: Double
    public var muted: Bool
    /// The fader now, and where you had it (the assistant stays within `range` of this).
    public var fader: Double
    public var home: Double
    /// Seconds since the channel last had signal (see `AutoMix.hasSignal`; infinity = not lately).
    public var quietFor: Double
    public init(role: AutoMixRole, offset: Double = 0, momentary: Double, shortTerm: Double, noiseFloor: Double,
                muted: Bool = false, fader: Double, home: Double, quietFor: Double = .infinity) {
        self.role = role; self.offset = offset; self.momentary = momentary; self.shortTerm = shortTerm
        self.noiseFloor = noiseFloor; self.muted = muted; self.fader = fader; self.home = home; self.quietFor = quietFor
    }
}

/// Rules-based automatic mixing for a livestream: keeps the band balanced around the lead vocal, the spoken word
/// on top, and the whole mix near a loudness target, moving faders slowly and only within a range of where you
/// put them. Channels that aren't playing (and muted ones) are never moved, so their noise isn't brought up.
public enum AutoMix {
    public struct Decision: Equatable, Sendable {
        /// New fader levels (dB) for channels that should move this step.
        public var moves: [Int: Double] = [:]
        /// Where each playing channel is heading (dB), for display.
        public var targets: [Int: Double] = [:]
        /// Where each would go without the range limit (dB): for the stress test's scoring.
        public var desired: [Int: Double] = [:]
        /// Channels considered playing.
        public var playing: Set<Int> = []
        /// Channels still on their way to a target (pass back in next step).
        public var moving: Set<Int> = []
    }

    /// Signal right now: above the gate and well above the channel's own noise floor.
    public static func hasSignal(_ c: AutoMixChannel, _ s: AutoMixSettings) -> Bool {
        c.momentary > s.gate && c.momentary > c.noiseFloor + s.openAbove
    }

    public static func isPlaying(_ c: AutoMixChannel, _ s: AutoMixSettings) -> Bool {
        c.role != .ignore && !c.muted && (hasSignal(c, s) || c.quietFor < s.release)
    }

    /// One step (`dt` seconds since the last). A fader starts moving once it's more than `deadband` from its
    /// target and keeps going until it's within a quarter dB (`moving` = the last step's `moving`).
    public static func step(_ channels: [Int: AutoMixChannel], settings s: AutoMixSettings, dt: Double,
                            moving: Set<Int> = []) -> Decision {
        var d = Decision()
        let playing = channels.filter { isPlaying($0.value, s) }
        d.playing = Set(playing.keys)
        guard !playing.isEmpty else { return d }

        // How loud each playing channel should be in the mix (LUFS), before the fader limits.
        let speechOn = playing.values.contains { $0.role == .speech }
        var weights: [Int: Double] = [:]
        for (i, c) in playing {
            switch c.role {
            case .speech: weights[i] = c.offset
            case .leadVocal: weights[i] = s.leadLift + c.offset - (speechOn ? s.bedDepth : 0)
            case .vocal, .instrument: weights[i] = c.offset - (speechOn ? s.bedDepth : 0)
            case .ignore: break
            }
        }
        // Speaking alone or over music: the voices carry the target; otherwise the whole band does.
        let carriers = speechOn ? weights.filter { playing[$0.key]?.role == .speech } : weights
        let base = s.target - 10 * log10(carriers.values.reduce(0) { $0 + pow(10, $1 / 10) })

        for (i, w) in weights {
            guard let c = playing[i], hasSignal(c, s) else { continue }      // in a pause: hold its fader
            let want = base + w                                    // loudness in the mix
            var fader = want - c.shortTerm                         // input loudness + fader = loudness in the mix
            d.desired[i] = fader
            fader = min(max(fader, c.home - s.range), c.home + s.range)
            fader = min(fader, 10)
            d.targets[i] = fader
            let diff = fader - c.fader
            guard abs(diff) > (moving.contains(i) ? 0.25 : s.deadband) else { continue }
            d.moving.insert(i)
            let maxStep = s.speed * dt * (diff < 0 ? 2 : 1)
            let next = c.fader + max(-maxStep, min(maxStep, diff))
            if abs(next - c.fader) >= 0.05 { d.moves[i] = (next * 10).rounded() / 10 }
        }
        return d
    }
}
