import Foundation

/// The livestream assistant's channel bookkeeping around `AutoMix.step`: where you set each fader, leaving a fader
/// alone after someone moves it, pauses in a channel's signal, and which channels it won't touch (and why). The app
/// runs it against the console; the stress test runs the same code against a simulated console.
public struct AssistantCore: Sendable {
    public var settings: AutoMixSettings
    /// Where you set each fader (dB): the assistant stays within `settings.range` of it.
    public private(set) var home: [Int: Double] = [:]
    /// Until when (seconds, the caller's clock) each fader is left alone after someone moved it.
    public private(set) var heldUntil: [Int: Double] = [:]
    public private(set) var moving: Set<Int> = []
    private var lastSignal: [Int: Double] = [:]
    /// Each vocal and speaking mic's bleed: how far under the band it sits when only the band is reaching it (dB).
    public private(set) var bleed: [Int: Double] = [:]
    /// A mic is assumed to hear the band this far down (typical for a vocal mic on stage) until it shows how much
    /// less it hears; it learns more bleed only slowly (`bleedRise`), so a singer who sings on and on, or backs off
    /// the mic for a while, isn't taken for bleed; and never more than `mostBleed`.
    static let assumedBleed = -30.0
    static let bleedRise = 2.0 / 60          // dB per second
    static let mostBleed = -12.0
    /// A singer or speaker counts once they're this far over the band's bleed on their mic (bleed itself only
    /// varies a few dB, so this needn't be as much as `openAbove` over the noise).
    static let overBleed = 6.0

    public init(settings: AutoMixSettings) { self.settings = settings }

    /// One channel as read from the console and its USB feed this step.
    public struct Input: Sendable {
        /// nil: not set up (left alone).
        public var role: AutoMixRole?
        public var offset: Double
        public var momentary: Double
        public var shortTerm: Double
        public var noiseFloor: Double
        /// The fader now (dB; nil = all the way down). Ignored when `faderKnown` is false.
        public var fader: Double?
        public var faderKnown: Bool
        public var muted: Bool
        /// Someone moved the fader since the last step (on the console or another device).
        public var touched: Bool
        /// The room mic on the console: measured for the room limit, never mixed.
        public var isRoomMic: Bool
        public init(role: AutoMixRole?, offset: Double = 0, momentary: Double, shortTerm: Double, noiseFloor: Double,
                    fader: Double?, faderKnown: Bool = true, muted: Bool = false, touched: Bool = false, isRoomMic: Bool = false) {
            self.role = role; self.offset = offset; self.momentary = momentary; self.shortTerm = shortTerm
            self.noiseFloor = noiseFloor; self.fader = fader; self.faderKnown = faderKnown; self.muted = muted
            self.touched = touched; self.isRoomMic = isRoomMic
        }
    }

    /// What the assistant makes of a channel, for display and the stress test's report.
    public struct ChannelState: Equatable, Sendable {
        public var momentary = -120.0
        public var playing = false
        public var target: Double?
        /// Where it would go without the range limit.
        public var desired: Double?
        public var fader: Double?
        public var moved: Double = 0          // from where you set it (dB)
        public var heldFor: Int = 0           // seconds left after someone moved it
        /// Why the assistant isn't counting this channel, when it isn't.
        public var reason: String?
        public init() {}
    }

    public struct Output: Sendable {
        /// New fader levels (dB) to send.
        public var moves: [Int: Double] = [:]
        public var states: [Int: ChannelState] = [:]
    }

    /// One step: `now` in seconds on any steady clock, `dt` since the last step. When `paused`, nothing moves.
    public mutating func tick(now: Double, dt: Double, inputs: [Int: Input], paused: Bool = false) -> Output {
        var out = Output()
        var mix: [Int: AutoMixChannel] = [:]
        // The band's loudness now (every instrument channel together), for telling a singer from the band's bleed on
        // their mic: a mic only counts as singing or speaking when it's clearly above the band's level on it.
        let instruments = inputs.values.filter { $0.role == .instrument && !$0.isRoomMic && !$0.muted && $0.momentary > -100 }
        let bandPower = instruments.reduce(0.0) { $0 + pow(10, $1.momentary / 10) }
        let band = bandPower > 0 ? 10 * log10(bandPower) : -120
        let bandPlaying = band > settings.gate + 10
        for (i, input) in inputs {
            var l = ChannelState()
            l.momentary = input.momentary
            guard input.faderKnown else { l.reason = "no fader"; out.states[i] = l; continue }
            let db = input.fader
            l.fader = db
            // Someone moved it: leave it, and work from their setting afterwards.
            if input.touched {
                heldUntil[i] = now + settings.holdAfterTouch
                if let db { home[i] = db }
                moving.remove(i)
            }
            if home[i] == nil, let db { home[i] = db }
            if let until = heldUntil[i], until > now { l.heldFor = Int((until - now).rounded(.up)) }
            if let db, let h = home[i] { l.moved = db - h }
            let role = input.isRoomMic ? nil : input.role
            if input.isRoomMic { l.reason = "room mic" }
            else if role == nil || role == .ignore { l.reason = "left alone" }
            else if input.muted { l.reason = "muted" }
            else if let db, db <= -60 { l.reason = "fader down" }
            // A fader pulled all the way down stays down.
            var floor = input.noiseFloor
            if let role, [.leadVocal, .vocal, .speech].contains(role), !input.muted {
                if bandPlaying {
                    // The quietest this mic gets next to the band is its bleed (drops at once, creeps up 3 dB a minute).
                    let d = input.momentary - band
                    var b = bleed[i] ?? Self.assumedBleed
                    b = d < b ? d : min(Self.mostBleed, b + Self.bleedRise * dt)
                    bleed[i] = b
                    // While the band plays, a vocal mic's quietest level is just the band's bleed, so it's judged against
                    // the band's level now (minus that bleed) rather than against its quietest moment.
                    floor = band + b + Self.overBleed - settings.openAbove
                } else if let b = bleed[i] {
                    bleed[i] = min(Self.mostBleed, b + Self.bleedRise * dt)
                }
            }
            if let role, role != .ignore, let db, db > -60, let h = home[i] {
                var c = AutoMixChannel(role: role, offset: input.offset, momentary: input.momentary, shortTerm: input.shortTerm,
                                       noiseFloor: floor, muted: input.muted, fader: db, home: h)
                if AutoMix.hasSignal(c, settings) { lastSignal[i] = now }
                c.quietFor = lastSignal[i].map { now - $0 } ?? .infinity
                if !input.muted, !AutoMix.isPlaying(c, settings) {
                    l.reason = input.momentary <= settings.gate ? "no signal" : "too quiet"
                }
                mix[i] = c
            }
            out.states[i] = l
        }
        let d = AutoMix.step(mix, settings: settings, dt: dt, moving: moving)
        moving = d.moving
        for i in d.playing { out.states[i]?.playing = true }
        for (i, t) in d.targets { out.states[i]?.target = t }
        for (i, t) in d.desired { out.states[i]?.desired = t }
        if !paused {
            for (i, f) in d.moves where (heldUntil[i] ?? -.infinity) <= now { out.moves[i] = f }
        }
        return out
    }
}
