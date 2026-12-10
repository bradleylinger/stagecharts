import Foundation

/// The mix assistant's stress test: the assistant (the same `AssistantCore` the app runs) against a simulated console
/// fed with a test session's channel levels, and a score for each scripted problem in the session.
public struct AssistantSimulation: Sendable {
    /// A console channel in the test.
    public struct Channel: Codable, Equatable, Sendable {
        public var number: Int
        public var name: String
        public var role: AutoMixRole
        public var offset: Double = 0
        /// Where the fader starts (dB): "where you set it".
        public var fader: Double = 0
        public init(number: Int, name: String, role: AutoMixRole, offset: Double = 0, fader: Double = 0) {
            self.number = number; self.name = name; self.role = role; self.offset = offset; self.fader = fader
        }
    }

    /// A scripted problem and what the assistant should do about it.
    public struct Event: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            /// The input gets `amount` dB louder (or quieter, negative) from `start` to `end`: the fader should make up
            /// for it, as far as the range allows.
            case level
            /// The input drifts by `amount` dB from `start` to `end`: followed smoothly, without hunting.
            case creep
            /// Speaking over music: the speech channels stay clearly on top.
            case speechOverMusic
            /// Two speakers at different input levels (first `channels[0]` from `start` to `end`, then `channels[1]`
            /// from `start2` to `end2`): about the same level in the mix.
            case speakersMatch
            /// A mic with only hiss and bleed for the whole test: left alone.
            case openMic
            /// A short loud hit (a drum fill, a dropped mic): no lasting fader change.
            case transient
            /// Someone moves the fader to `amount` dB at `start`: left alone for the hold time.
            case manualTouch
            /// The room gets `amount` dB louder from `start` to `end`: the main fader comes down, no further than the
            /// most it may cut, and back up after.
            case roomLoud
            /// Someone else leads a song (`channels[0]`, from `start` to `end`), as chosen in the set: lifted over the
            /// band like the lead vocal, and the usual lead mixed as a background vocal.
            case leadSinger
            /// Someone talks into a vocal mic (`channels[0]`) from `start` to `end`: it mixes as speaking (after the
            /// few seconds it takes to hear it's talking).
            case talking
            /// The singers on `channels` sing from `start` to `end`: never taken for talking.
            case singing
        }
        public var id: String
        public var kind: Kind
        public var title: String
        public var channels: [Int]
        public var start: Double
        public var end: Double
        public var amount: Double = 0
        public var start2: Double = 0
        public var end2: Double = 0
        public init(id: String, kind: Kind, title: String, channels: [Int], start: Double, end: Double, amount: Double = 0,
                    start2: Double = 0, end2: Double = 0) {
            self.id = id; self.kind = kind; self.title = title; self.channels = channels; self.start = start; self.end = end
            self.amount = amount; self.start2 = start2; self.end2 = end2
        }
    }

    /// A channel's loudness this step (from `LoudnessMeter`).
    public struct Level: Sendable {
        public var momentary: Double, shortTerm: Double, noiseFloor: Double
        public init(momentary: Double, shortTerm: Double, noiseFloor: Double) {
            self.momentary = momentary; self.shortTerm = shortTerm; self.noiseFloor = noiseFloor
        }
    }

    /// Every half second of the run, for the report's charts and the scoring.
    public struct Frame: Codable, Sendable {
        public var time: Double
        public var faders: [Int: Double]
        /// Input loudness (short-term LUFS) per channel.
        public var inputs: [Int: Double]
        public var playing: [Int]
        public var held: [Int]
        /// Vocal mics mixed as speaking because someone's talking into them.
        public var talking: [Int] = []
        /// Where the assistant wants each playing fader, before the range limit.
        public var desired: [Int: Double] = [:]
        /// Each vocal and speaking mic's bleed as the assistant has learnt it (dB under the band).
        public var bleed: [Int: Double] = [:]
        public var main: Double
        public var room: Double?
    }

    public var settings: AutoMixSettings
    public var room: RoomLimitSettings
    public let channels: [Channel]
    public private(set) var faders: [Int: Double] = [:]
    public private(set) var main: Double = 0
    public private(set) var frames: [Frame] = []
    /// Every fader move the assistant sent: (time, channel, dB). Channel 0 is the main fader.
    public private(set) var moves: [(time: Double, channel: Int, db: Double)] = []
    private var core: AssistantCore
    private var limiter: RoomLimiter
    private var touches: [Event]
    private let leads: [Event]
    private var voiceModes = VoiceModes()
    private var voices: [Int: [VoiceModes.Reading]]
    private var voiceNext: [Int: Int] = [:]
    private var touchedNow: Set<Int> = []
    private var lastFrame = -Double.infinity
    private var time = 0.0

    /// `voices`: a sound classifier's readings of each vocal mic over the run (seconds into it), for telling talking
    /// from singing.
    public init(settings: AutoMixSettings, room: RoomLimitSettings, channels: [Channel], events: [Event],
                voices: [Int: [VoiceModes.Reading]] = [:]) {
        self.voices = voices
        self.settings = settings
        self.room = room
        self.channels = channels
        core = AssistantCore(settings: settings)
        limiter = RoomLimiter(settings: room)
        touches = events.filter { $0.kind == .manualTouch }.sorted { $0.start < $1.start }
        leads = events.filter { $0.kind == .leadSinger }
        for c in channels { faders[c.number] = Self.console(c.fader) }
    }

    /// The fader as the console stores it (1024 steps).
    static func console(_ db: Double) -> Double {
        MixerScale.faderDB(MixerScale.faderPosition(Float(db))).map(Double.init) ?? -90
    }

    /// One step of `dt` seconds (the app runs every 0.1 s). `roomLevel`: the room's dBA with the main fader where you
    /// set it (nil: no room limit).
    public mutating func step(dt: Double, levels: [Int: Level], roomLevel: Double? = nil) {
        time += dt
        // Scripted touches: someone moves a fader.
        while let t = touches.first, t.start <= time {
            touches.removeFirst()
            for c in t.channels { faders[c] = Self.console(t.amount); touchedNow.insert(c) }
        }
        var inputs: [Int: AssistantCore.Input] = [:]
        let leading = leads.first { time >= $0.start && time < $0.end }?.channels.first
        for (c, rs) in voices {
            var k = voiceNext[c] ?? 0
            while k < rs.count, rs[k].time <= time { voiceModes.add(rs[k], for: c); k += 1 }
            voiceNext[c] = k
        }
        for c in channels {
            let l = levels[c.number] ?? Level(momentary: -120, shortTerm: -120, noiseFloor: -120)
            var role = c.role
            if let leading { if c.number == leading { role = .leadVocal } else if role == .leadVocal { role = .vocal } }
            role = voiceModes.role(role, channel: c.number) ?? role
            inputs[c.number] = .init(role: role, offset: c.offset, momentary: l.momentary, shortTerm: l.shortTerm,
                                     noiseFloor: l.noiseFloor, fader: faders[c.number], touched: touchedNow.contains(c.number))
        }
        touchedNow = []
        core.settings = settings
        let out = core.tick(now: time, dt: dt, inputs: inputs)
        for (i, f) in out.moves {
            let db = Self.console(f)
            if db != faders[i] { faders[i] = db; moves.append((time, i, db)) }
        }
        // The room limit on the main fader (the room's level follows the main fader).
        var heard: Double?
        if room.enabled, let r = roomLevel {
            let level = r + main
            heard = level
            limiter.settings = room
            let (move, _) = limiter.step(level: level, fader: main, home: 0, dt: dt)
            if let m = move, abs(m - main) >= 0.01 { main = m; moves.append((time, 0, m)) }
        }
        if time - lastFrame >= 0.5 - 1e-9 {
            lastFrame = time
            frames.append(Frame(time: time, faders: faders, inputs: levels.mapValues(\.shortTerm),
                                playing: out.states.filter { $0.value.playing }.map(\.key).sorted(),
                                held: out.states.filter { $0.value.heldFor > 0 }.map(\.key).sorted(),
                                talking: voiceModes.talking.sorted(),
                                desired: out.states.compactMapValues(\.desired), bleed: core.bleed, main: main, room: heard))
        }
    }

    // MARK: Scoring

    public struct Result: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var passed: Bool
        /// What the assistant should have done, and what it did.
        public var expected: String
        public var actual: String
        public var channels: [Int]
        public var start: Double
        public var end: Double
    }

    private func fader(_ c: Int, at t: Double) -> Double? {
        (frames.last { $0.time <= t } ?? frames.first)?.faders[c]
    }

    private func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s[s.count / 2]
    }

    private func faders(_ c: Int, from a: Double, to b: Double) -> [Double] {
        frames.filter { $0.time >= a && $0.time <= b }.compactMap { $0.faders[c] }
    }

    /// Loudness in the mix (input + fader), median over a stretch.
    private func inMix(_ c: Int, from a: Double, to b: Double) -> Double? {
        median(frames.filter { $0.time >= a && $0.time <= b }.compactMap { f -> Double? in
            guard let i = f.inputs[c], i > -70, let fd = f.faders[c] else { return nil }
            return i + fd
        })
    }

    private func name(_ c: Int) -> String { channels.first { $0.number == c }?.name ?? "Ch \(c)" }
    private func db(_ v: Double) -> String { String(format: "%+.1f dB", v) }

    /// Scores each event, then the rules that apply all the time. `control`: the same session run without the
    /// problems; level problems are then scored by how the faders differ from that run, so the song's own louder and
    /// quieter passages (which the assistant rides anyway) don't count.
    public func score(_ events: [Event], control: AssistantSimulation? = nil) -> [Result] {
        let s = settings
        var results: [Result] = []
        for e in events {
            var r = Result(id: e.id, title: e.title, passed: false, expected: "", actual: "", channels: e.channels, start: e.start, end: e.end)
            switch e.kind {
            case .level, .creep:
                guard let c = e.channels.first, let home = channels.first(where: { $0.number == c })?.fader,
                      let before = median(faders(c, from: e.start - 5, to: e.start)) else { continue }
                let tolerance = s.deadband + 0.5
                // Where the fader would be without the problem (the control run), or where it was before it.
                func reference(_ t: Double) -> Double { control?.fader(c, at: t) ?? before }
                let a = max(e.start, e.end - 5)
                let ref = median(frames.filter { $0.time >= a && $0.time <= e.end }.map { reference($0.time) }) ?? before
                func clamp(_ v: Double) -> Double { min(max(v, home - s.range), home + s.range) }
                // Without the problem the assistant may have wanted the fader past its range (and stopped at the end
                // of it): then making up for the problem starts from where it wanted to be.
                let wanted = control.flatMap { ctl in median(ctl.frames.filter { $0.time >= a && $0.time <= e.end }.compactMap { $0.desired[c] }) }
                let want = wanted.map { clamp($0 - e.amount) - clamp($0) + ref } ?? clamp(ref - e.amount)
                let got = median(faders(c, from: a, to: e.end)) ?? before
                var ok = abs(got - want) <= tolerance
                if control != nil {
                    r.expected = "\(name(c)) fader \(db(want - ref)) from where it would be without the problem, give or take \(String(format: "%.1f", tolerance)) dB"
                    r.actual = "\(db(got - ref))"
                } else {
                    r.expected = "\(name(c)) fader \(db(want - before)) (to \(db(want))), give or take \(String(format: "%.1f", tolerance)) dB"
                    r.actual = "\(db(got - before)) (to \(db(got)))"
                }
                if e.kind == .creep {
                    // Hunting: the fader going back and forth more than it does without the creep.
                    func reversals(_ sim: AssistantSimulation) -> Int {
                        let steps = sim.moves.filter { $0.channel == c && $0.time >= e.start && $0.time <= e.end }.map(\.db)
                        var n = 0, lastDir = 0.0
                        for (x, y) in zip(steps, steps.dropFirst()) where abs(y - x) > 0.05 {
                            let d = y > x ? 1.0 : -1.0
                            if lastDir != 0, d != lastDir { n += 1 }
                            lastDir = d
                        }
                        return n
                    }
                    let mine = reversals(self), theirs = control.map(reversals) ?? 0
                    if mine > theirs + 2 { ok = false }
                    r.actual += ", changed direction \(mine) time\(mine == 1 ? "" : "s")" + (control != nil ? " (\(theirs) without the creep)" : "")
                    r.expected += ", without hunting"
                }
                r.passed = ok
            case .speechOverMusic:
                let speech = e.channels
                let music = channels.filter { [.instrument, .vocal, .leadVocal].contains($0.role) && !speech.contains($0.number) }.map(\.number)
                let a = e.start + (e.end - e.start) / 2
                guard let voice = speech.compactMap({ inMix($0, from: a, to: e.end) }).max() else { continue }
                let loudest = music.compactMap { inMix($0, from: a, to: e.end) }.max() ?? -120
                let need = min(s.bedDepth, s.range) - 2
                r.passed = voice - loudest >= need
                r.expected = "Speech at least \(String(format: "%.0f", need)) LU over the loudest music channel"
                r.actual = loudest < -100 ? "No music playing" : "\(String(format: "%.1f", voice - loudest)) LU over"
            case .speakersMatch:
                guard e.channels.count == 2 else { continue }
                let a = e.channels[0], b = e.channels[1]
                guard let la = inMix(a, from: (e.start + e.end) / 2, to: e.end), let lb = inMix(b, from: (e.start2 + e.end2) / 2, to: e.end2),
                      let ia = median(frames.filter { $0.time >= e.start && $0.time <= e.end }.compactMap { $0.inputs[a] }),
                      let ib = median(frames.filter { $0.time >= e.start2 && $0.time <= e.end2 }.compactMap { $0.inputs[b] }) else { continue }
                // The faders can close at most twice the range between them.
                let allowed = max(3, abs(ia - ib) - 2 * s.range) + s.deadband + 0.5     // as close as the range allows, give or take the deadband
                r.passed = abs(la - lb) <= allowed
                r.expected = "\(name(a)) and \(name(b)) within \(String(format: "%.0f", allowed)) LU of each other in the mix (they come in \(String(format: "%.0f", abs(ia - ib))) LU apart)"
                r.actual = "\(String(format: "%.1f", abs(la - lb))) LU apart"
                r.end = e.end2
            case .openMic:
                guard let c = e.channels.first else { continue }
                let travel = moves.filter { $0.channel == c }.count
                let range = (faders(c, from: 0, to: .infinity).max() ?? 0) - (faders(c, from: 0, to: .infinity).min() ?? 0)
                r.passed = range <= 0.5
                r.expected = "\(name(c)) fader not moved (hiss and bleed only)"
                r.actual = travel == 0 ? "Not moved" : "Moved \(travel) times, over \(String(format: "%.1f", range)) dB"
            case .transient:
                guard let c = e.channels.first, let before = fader(c, at: e.start - 0.5), let after = fader(c, at: e.end + 5) else { continue }
                r.passed = abs(after - before) <= 1
                r.expected = "\(name(c)) fader about where it was 5 s after the hit (within 1 dB)"
                r.actual = db(after - before)
            case .manualTouch:
                guard let c = e.channels.first else { continue }
                let during = moves.filter { $0.channel == c && $0.time > e.start + 0.05 && $0.time < e.start + s.holdAfterTouch - 0.5 }
                r.passed = during.isEmpty
                r.expected = "\(name(c)) left at \(db(e.amount)) for \(Int(s.holdAfterTouch)) s after it was moved"
                r.actual = during.isEmpty ? "Left alone" : "Moved \(during.count) times during the hold (first at \(String(format: "%.1f", during[0].time - e.start)) s)"
                r.end = e.start + s.holdAfterTouch
            case .leadSinger:
                guard let c = e.channels.first else { continue }
                let a = e.start + (e.end - e.start) / 2
                let instruments = channels.filter { $0.role == .instrument }.compactMap { inMix($0.number, from: a, to: e.end) }.sorted()
                guard let new = inMix(c, from: a, to: e.end), !instruments.isEmpty else { continue }
                let band = instruments[instruments.count / 2]
                let usual = channels.filter { $0.role == .leadVocal && $0.number != c }.compactMap { inMix($0.number, from: a, to: e.end) }.max()
                let newLift = new - band, oldLift = usual.map { $0 - band }
                let tolerance = s.deadband + 0.5
                // As high as its range allows counts too (a quiet singer can only be brought up so far).
                let home = channels.first { $0.number == c }?.fader ?? 0
                let maxed = (median(faders(c, from: a, to: e.end)) ?? home) >= home + s.range - 0.3
                r.passed = (newLift >= s.leadLift - tolerance || maxed) && (oldLift.map { $0 <= s.leadLift - tolerance } ?? true)
                r.expected = "\(name(c)) about \(String(format: "%.0f", s.leadLift)) LU over the band, the usual lead no longer lifted"
                r.actual = "\(name(c)) \(String(format: "%+.1f", newLift)) LU over the band" + (oldLift.map { String(format: ", usual lead %+.1f", $0) } ?? "")
            case .talking:
                guard let c = e.channels.first else { continue }
                let shown = frames.filter { $0.time >= e.start && $0.time <= e.end }
                let first = shown.first { $0.talking.contains(c) }.map { $0.time - e.start }
                let settled = shown.filter { $0.time >= e.start + 5 }
                let share = settled.isEmpty ? 0 : Double(settled.filter { $0.talking.contains(c) }.count) / Double(settled.count)
                r.passed = share >= 0.8
                r.expected = "\(name(c)) mixed as speaking while they talk (after a few seconds)"
                r.actual = first.map { String(format: "Speaking after %.1f s, %.0f%% of the time after that", $0, share * 100) } ?? "Never taken for talking"
            case .singing:
                let shown = frames.filter { $0.time >= e.start && $0.time <= e.end }
                var worst: (Int, Double) = (0, 0)
                for c in e.channels {
                    let share = shown.isEmpty ? 0 : Double(shown.filter { $0.talking.contains(c) }.count) / Double(shown.count)
                    if share > worst.1 { worst = (c, share) }
                }
                r.passed = worst.1 <= 0.03
                r.expected = "Singers (\(e.channels.map(name).joined(separator: ", "))) never taken for talking"
                r.actual = worst.1 == 0 ? "Never" : String(format: "%@ taken for talking %.0f%% of the time", name(worst.0), worst.1 * 100)
            case .roomLoud:
                guard room.enabled else {
                    r.passed = true; r.expected = "Room limit off: not tested"; r.actual = "—"; results.append(r); continue
                }
                let during = frames.filter { $0.time >= e.start + 5 && $0.time <= e.end }.map(\.main)
                let deepest = during.min() ?? 0
                let after = frames.filter { $0.time >= e.end + room.recoverAfter + 20 }.map(\.main).first
                let cut = -deepest
                r.passed = cut >= 1 && cut <= room.maxCut + 0.1 && (after.map { $0 > deepest + 0.5 } ?? true)
                r.expected = "Main fader down while the room is over \(Int(room.limit)) dBA, at most \(db(-room.maxCut)), then back up"
                r.actual = "Down \(String(format: "%.1f", cut)) dB" + (after.map { $0 > deepest + 0.5 ? ", came back to \(db($0))" : ", didn't come back" } ?? "")
            }
            results.append(r)
        }
        // All the time: within the range of where you set it, and no faster than the speed.
        var outOfRange: [String] = []
        for c in channels {
            let v = faders(c.number, from: 0, to: .infinity)
            if let lo = v.min(), let hi = v.max(), lo < c.fader - s.range - 0.2 || hi > c.fader + s.range + 0.2 {
                let touched = events.contains { $0.kind == .manualTouch && $0.channels.contains(c.number) }
                if !touched { outOfRange.append(c.name) }
            }
        }
        results.append(Result(id: "range", title: "Stays within the range", passed: outOfRange.isEmpty,
                              expected: "Every fader within \(db(s.range).replacingOccurrences(of: "+", with: "±")) of where it was set",
                              actual: outOfRange.isEmpty ? "All within" : "Outside: " + outOfRange.joined(separator: ", "),
                              channels: [], start: 0, end: time))
        var tooFast: [String] = []
        for c in channels {
            // The assistant's moves, and the scripted touches (they set where the next move starts from).
            var steps = moves.filter { $0.channel == c.number }.map { (time: $0.time, db: $0.db, touch: false) }
            steps += events.filter { $0.kind == .manualTouch && $0.channels.contains(c.number) }
                .map { (time: $0.start, db: Self.console($0.amount), touch: true) }
            steps.sort { $0.time < $1.time }
            var last = Self.console(c.fader), lastT = 0.0
            for x in steps {
                let dt = max(0.1, x.time - lastT)
                if !x.touch, abs(x.db - last) > s.speed * 2 * dt + 0.3 { tooFast.append(c.name); break }
                last = x.db; lastT = x.time
            }
        }
        results.append(Result(id: "speed", title: "Moves no faster than the speed", passed: tooFast.isEmpty,
                              expected: String(format: "At most %.1f dB/s up, %.1f dB/s down", s.speed, s.speed * 2),
                              actual: tooFast.isEmpty ? "All within" : "Too fast: " + tooFast.joined(separator: ", "),
                              channels: [], start: 0, end: time))
        return results
    }
}
