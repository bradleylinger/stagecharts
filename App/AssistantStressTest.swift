import SwiftUI
import AVFoundation
import Charts
import MixerKit

// The mix assistant's stress test: a 32-channel test session built from the church's own split recordings and parts,
// spoken word from the device's voices, hiss and bleed, with scripted problems (a singer too loud, a guitar creeping
// up, a quiet reader, a dropped mic…). It runs against a simulated console and scores what the assistant did; the
// session can also be exported as 32 files to play into the console.

/// One input of the test session.
struct StressChannel: Identifiable, Sendable {
    let number: Int
    let name: String
    let role: AutoMixRole
    /// Where the fader starts ("where you set it"): a balanced mix at the stream target, as an engineer would have it.
    var fader: Double = 0
    var id: Int { number }
}

/// A stretch of a source placed on the session's timeline.
struct StressClip: Sendable {
    var channel: Int
    var source: Int            // index into the session's sources
    var at: Double             // seconds into the session
    var from: Double           // seconds into the source
    var length: Double
    var gain: Double           // dB
}

/// A change in an input's level over time (the scripted problems).
struct StressGain: Sendable {
    var channels: [Int]
    var start: Double
    var end: Double
    var db: Double
    var ramp = false           // rise steadily from 0 to `db` across the stretch (then stay)
    func value(at t: Double) -> Double {
        if ramp { return t < start ? 0 : db * min(1, (t - start) / max(0.1, end - start)) }
        return t >= start && t < end ? db : 0
    }
}

/// The whole session: sources (mono, at `rate`), where they go, the problems, and what's expected.
final class StressSession: @unchecked Sendable {
    let rate: Double
    var sources: [[Float]] = []
    var channels: [StressChannel] = []
    var clips: [StressClip] = []
    var gains: [StressGain] = []
    var events: [AssistantSimulation.Event] = []
    var thumps: [(channel: Int, at: Double)] = []
    /// Band channels whose sum bleeds into the vocal and speech mics.
    var bandChannels: Set<Int> = []
    var bleed: [Int: Double] = [:]            // channel → dB of the band it hears
    var music: [(Double, Double)] = []        // when the band plays (for the room's level)
    var speech: [(Double, Double)] = []
    var duration: Double = 0
    var summary: [String] = []

    init(rate: Double) { self.rate = rate }

    /// The same session with no scripted problems (level changes, bumps, someone moving a fader): the control run.
    func withoutProblems() -> StressSession {
        let c = StressSession(rate: rate)
        c.sources = sources; c.channels = channels; c.clips = clips; c.bandChannels = bandChannels; c.bleed = bleed
        c.music = music; c.speech = speech; c.duration = duration
        c.gains = []; c.thumps = []
        c.events = events.filter { $0.kind != .manualTouch }
        return c
    }

    /// The room's level with the main fader where it's set: music about 88 dBA, speech 76, otherwise quiet; louder
    /// during the room event.
    func roomLevel(at t: Double) -> Double {
        let boost = gains.first { $0.channels == [0] }?.value(at: t) ?? 0
        if music.contains(where: { t >= $0.0 && t < $0.1 }) { return 88 + boost }
        if speech.contains(where: { t >= $0.0 && t < $0.1 }) { return 76 }
        return 62
    }

    /// Samples `start..<start+count` of a channel (hiss, the channel's clips with their gain changes, bleed).
    func render(channel c: Int, start: Int, count: Int, into out: inout [Float], seed: inout UInt32, band: [Float]? = nil) {
        if out.count != count { out = [Float](repeating: 0, count: count) }
        for k in 0..<count {                      // hiss about -80 dBFS
            seed = seed &* 1_664_525 &+ 1_013_904_223
            out[k] = Float(Int32(bitPattern: seed)) / Float(Int32.max) * 0.0001
        }
        let g = gains.filter { $0.channels.contains(c) }
        for clip in clips where clip.channel == c {
            let a = Int(clip.at * rate), b = Int((clip.at + clip.length) * rate)
            let lo = max(start, a), hi = min(start + count, b)
            guard lo < hi else { continue }
            let src = sources[clip.source]
            let offset = Int(clip.from * rate) - a
            let step = max(1, Int(rate / 100))              // the gain is worked out every 10 ms
            var i = lo
            while i < hi {
                let t = Double(i) / rate
                let k = Float(pow(10, (clip.gain + g.reduce(0) { $0 + $1.value(at: t) }) / 20))
                let stop = min(hi, i + step)
                for j in i..<stop {
                    let s = j + offset
                    if s >= 0, s < src.count { out[j - start] += src[s] * k }
                }
                i = stop
            }
        }
        if let db = bleed[c], let band {
            let k = Float(pow(10, db / 20))
            for i in 0..<count where i < band.count { out[i] += band[i] * k }
        }
        for th in thumps where th.channel == c {          // a dropped mic: a low thud
            let a = Int(th.at * rate)
            let lo = max(start, a), hi = min(start + count, a + Int(0.3 * rate))
            guard lo < hi else { continue }
            for i in lo..<hi {
                let t = Double(i - a) / rate
                out[i - start] += Float(sin(2 * .pi * 70 * t) * exp(-t * 18) * 0.5)
            }
        }
    }

    /// The band's sum for a stretch (for bleed).
    func band(start: Int, count: Int, seed: inout UInt32) -> [Float] {
        var sum = [Float](repeating: 0, count: count), buf: [Float] = []
        for c in bandChannels.sorted() {
            render(channel: c, start: start, count: count, into: &buf, seed: &seed)
            for i in 0..<count { sum[i] += buf[i] }
        }
        return sum
    }
}

/// Builds the session from songs, runs the simulation, and exports the files.
@MainActor
final class AssistantStressTest: ObservableObject {
    enum Phase: Equatable { case idle, building(String), running(Double), done, exporting(Double), mixing(Double), failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [AssistantSimulation.Result] = []
    @Published private(set) var frames: [AssistantSimulation.Frame] = []
    @Published private(set) var channels: [StressChannel] = []
    @Published private(set) var summary: [String] = []
    @Published private(set) var exported: URL?
    /// The two mixdowns of the last run (without and with the assistant's fader moves), to listen to.
    @Published private(set) var mixdowns: Mixdowns?
    /// The scripted problems of the last run, to jump to while listening.
    @Published private(set) var events: [AssistantSimulation.Event] = []
    private var session: StressSession?
    private var simChannels: [AssistantSimulation.Channel] = []

    /// A song that can be used: a recording, split into tracks.
    struct Song: Identifiable, Hashable {
        let id: String
        let title: String
        let recording: URL
        let stems: [URL]
        let parts: [URL]
    }

    static func songs(_ library: SongLibrary) -> [Song] {
        library.songs.compactMap { f in
            guard let rec = PracticeFiles.recording(for: f.id, base: library.base) else { return nil }
            let six = PracticeFiles.stems(for: rec, sixStems: true)
            return Song(id: f.id, title: f.song.title.isEmpty ? f.id : f.song.title, recording: rec,
                        stems: six.isEmpty ? PracticeFiles.stems(for: rec, sixStems: false) : six,
                        parts: PracticeFiles.parts(for: f.id, base: library.base))
        }
    }

    // MARK: Building

    static let analysisRate = 16_000.0
    static let exportRate = 48_000.0

    /// The test's own words (written for it), read by the device's voices.
    private static let pastor = "Good morning, church. It is so good to be together. As this song comes to an end, let's take a moment and pray. Lord, thank you for this day, for every person in this room, and for everyone watching online. Meet us here this morning, and speak to us as we open your word. Help us to listen with open hearts, and to love one another well this week. We give you this time. Amen. You can be seated."
    private static let reader = "Our reading this morning is about trusting God in every season. When we are tired, he gives us rest. When we are afraid, he is near. When we cannot see the way ahead, he leads us one step at a time, and he does not let go of us. This is the word of the Lord."
    private static let welcome = "Thank you, church! Go ahead and have a seat for just a moment. We are so glad you are here this morning, and if you are watching online, welcome. Let's pray together."
    private static let communion = "As the band keeps playing, let's get ready to take communion together. On the night he was betrayed, Jesus took bread, gave thanks, and broke it, and said, this is my body, given for you. In the same way he took the cup. When we eat this bread and drink this cup, we remember him, and we remember that we belong to each other. So wherever you are this morning, take a moment, quiet your heart, and come to the table. Everyone who trusts in Jesus is welcome here."
    private static let announcer = "Hey everyone! Just a few quick things before we go. This Wednesday night we have dinner at six in the fellowship hall, and everyone is welcome. Youth group meets on Friday for game night, so bring a friend. And if you are new with us today, we would love to meet you after the service at the welcome table in the lobby. Have a great week!"

    func run(songA: Song, songB: Song?, settings: AutoMixSettings, room: RoomLimitSettings) {
        results = []; frames = []; exported = nil; mixdowns = nil; events = []
        phase = .building("Reading the songs and making the spoken parts…")
        Task {
            do {
                let s = try await Self.build(rate: Self.analysisRate, songA: songA, songB: songB, settings: settings)
                session = s
                channels = s.channels
                summary = s.summary
                simChannels = s.channels.map { .init(number: $0.number, name: $0.name, role: $0.role, fader: $0.fader) }
                // Three runs: without the problems, to find the mix the assistant settles on (the faders start there,
                // so problems aren't scored against a fader already at the end of its range); with the problems; and
                // without them again from that mix (the control the level problems are scored against).
                phase = .building("Listening for talking and singing on the vocal mics…")
                let (sim, control, start) = await Task.detached(priority: .userInitiated) { [simChannels] in
                    let voices = Self.classify(s, channels: [6, 7, 8, 12])
                    Task { @MainActor in self.phase = .running(0) }
                    let calm = s.withoutProblems()
                    let first = Self.simulate(calm, channels: simChannels, settings: settings, room: room, voices: voices) { f in
                        Task { @MainActor in self.phase = .running(f / 3) }
                    }
                    let start = Self.settledFaders(first, channels: simChannels)
                    let sim = Self.simulate(s, channels: start, settings: settings, room: room, voices: voices) { f in
                        Task { @MainActor in self.phase = .running(1.0 / 3 + f / 3) }
                    }
                    let control = Self.simulate(calm, channels: start, settings: settings, room: room, voices: voices) { f in
                        Task { @MainActor in self.phase = .running(2.0 / 3 + f / 3) }
                    }
                    return (sim, control, start)
                }.value
                simChannels = start
                results = sim.score(s.events, control: control)
                frames = sim.frames
                // Moments to listen for (not the checks that last the whole test, like an unused mic).
                events = s.events.filter { ![.openMic, .singing].contains($0.kind) && $0.end - $0.start < s.duration * 0.5 }
                    .sorted { $0.start < $1.start }
                phase = .done
                #if DEBUG
                let lines = s.summary + results.map { "\($0.passed ? "PASS" : "FAIL") \($0.title) — should: \($0.expected) — did: \($0.actual)" }
                let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stress-results.txt")
                try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                #endif
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Lays out the 32 channels and the running order (about 7 minutes).
    static func build(rate: Double, songA: Song, songB: Song?, settings: AutoMixSettings = AutoMixSettings()) async throws -> StressSession {
        let s = StressSession(rate: rate)
        var notes: [String] = []
        func add(_ samples: [Float]) -> Int { s.sources.append(samples); return s.sources.count - 1 }
        func stem(_ song: Song, _ name: String) -> URL? { song.stems.first { $0.deletingPathExtension().lastPathComponent == name } }
        func part(_ song: Song, _ label: String) -> URL? {
            song.parts.first { PracticeFiles.label($0).localizedCaseInsensitiveContains(label) }
        }

        // Spoken word first (its lengths set the running order).
        let pastorAudio = try await speak(pastor, voice: 0, rate: rate)
        let readerAudio = try await speak(reader, voice: 1, rate: rate)
        let announcerAudio = try await speak(announcer, voice: 2, rate: rate)
        let welcomeAudio = try await speak(welcome, voice: 3, rate: rate)
        let communionAudio = try await speak(communion, voice: 4, rate: rate)

        // Channels.
        let names: [(String, AutoMixRole)] = [
            ("Drums", .instrument), ("Bass", .instrument), ("Guitar", .instrument), ("Keys", .instrument), ("Other", .instrument),
            ("Lead vocal", .leadVocal), ("Alto", .vocal), ("Tenor", .vocal), ("Pastor", .speech), ("Reader", .speech),
            ("Podium mic (unused)", .speech), ("Spare vocal mic", .vocal), ("Ambience", .ignore),
        ]
        s.channels = names.enumerated().map { StressChannel(number: $0.offset + 1, name: $0.element.0, role: $0.element.1) }
        s.channels += (14...32).map { StressChannel(number: $0, name: "Input \($0) (unused)", role: .instrument) }
        s.bandChannels = [1, 2, 3, 4, 5]
        for c in [6, 7, 8, 12] { s.bleed[c] = -30 }
        for c in [9, 10, 11] { s.bleed[c] = -36 }
        s.bleed[13] = -12

        // Each source's level going into the console (LUFS before the fader): what a real board would see.
        let levels: [String: Double] = ["drums": -18, "bass": -21, "guitar": -23, "piano": -25, "other": -22, "vocals": -20]

        var playing: Set<Int> = []                                // band channels that really have something
        /// Places a song: its tracks, parts or stand-ins, from `from` seconds into it.
        func placeSong(_ song: Song, at: Double, from: Double, length: Double) throws -> Double {
            let length = min(length, max(20, duration(song.recording) - from))
            let map: [(String, Int)] = [("drums", 1), ("bass", 2), ("guitar", 3), ("piano", 4), ("other", 5), ("vocals", 6)]
            for (name, ch) in map {
                guard let url = stem(song, name),
                      let audio = try sounding(decode(url, rate: rate, from: from, seconds: length), to: levels[name]!, rate: rate)
                else { continue }
                s.clips.append(StressClip(channel: ch, source: add(audio), at: at, from: 0, length: length, gain: 0))
                playing.insert(ch)
            }
            // Harmony parts: the song's own (Alto, Tenor), or the vocals track a little later and quieter as a stand-in.
            for (label, ch, level) in [("alto", 7, -25.0), ("tenor", 8, -27.0)] {
                if let url = part(song, label) {
                    let audio = try normalised(decode(url, rate: rate, from: from, seconds: length), to: level, rate: rate)
                    s.clips.append(StressClip(channel: ch, source: add(audio), at: at, from: 0, length: length, gain: 0))
                } else if let v = stem(song, "vocals") {
                    let audio = try normalised(decode(v, rate: rate, from: from, seconds: length), to: level, rate: rate)
                    s.clips.append(StressClip(channel: ch, source: add(audio), at: at + (ch == 7 ? 0.02 : 0.035), from: 0, length: length, gain: 0))
                }
            }
            s.music.append((at, at + length))
            return length
        }

        // Running order.
        var t = 10.0                                                // 10 s of hiss: the meters learn each input's floor
        let a = t
        let lenA = try placeSong(songA, at: t, from: 0, length: 150)
        notes.append("Song 1: \(songA.title) (\(Int(lenA)) s)")
        t += lenA
        // A pad under the leader's welcome and the prayer: a soft sustained keyboard chord on the Keys channel.
        let welcomeLen = welcomeAudio.seconds(rate), prayerLen = min(15, pastorAudio.seconds(rate))
        let padLength = 2 + welcomeLen + 2 + prayerLen + 2
        s.clips.append(StressClip(channel: 4, source: add(normalised(Self.pad(seconds: padLength, rate: rate), to: -30, rate: rate)),
                                  at: t, from: 0, length: padLength, gain: 0))
        s.music.append((t, t + 2))
        t += 2
        // The lead singer talks between songs, on their own mic.
        let welcomeAt = t
        s.clips.append(StressClip(channel: 6, source: add(normalised(welcomeAudio, to: -20, rate: rate)), at: t, from: 0, length: welcomeLen, gain: 0))
        s.speech.append((t, t + welcomeLen))
        t += welcomeLen + 2
        let pastorAt = t
        s.clips.append(StressClip(channel: 9, source: add(normalised(pastorAudio, to: -22, rate: rate)), at: t, from: 0,
                                  length: pastorAudio.seconds(rate), gain: 0))
        s.speech.append((t, t + pastorAudio.seconds(rate)))
        t += pastorAudio.seconds(rate) + 3
        let readerAt = t
        s.clips.append(StressClip(channel: 10, source: add(normalised(readerAudio, to: -33, rate: rate)), at: t, from: 0,
                                  length: readerAudio.seconds(rate), gain: 0))
        s.speech.append((t, t + readerAudio.seconds(rate)))
        t += readerAudio.seconds(rate) + 3
        // The announcements on a vocal mic (the tenor's), loud.
        let announcerAt = t
        s.clips.append(StressClip(channel: 8, source: add(normalised(announcerAudio, to: -15, rate: rate)), at: t, from: 0,
                                  length: announcerAudio.seconds(rate), gain: 0))
        s.speech.append((t, t + announcerAudio.seconds(rate)))
        t += announcerAudio.seconds(rate) + 4
        let thumpAt = t
        s.thumps.append((9, t))                                     // someone bumps the pastor's mic
        t += 8
        // Song 2, with a communion talk in the middle: the tenor hands their mic to the speaker, the band keeps playing
        // quietly underneath, and the singers stop until the song picks up again.
        let b = t
        let songBSource = songB ?? songA
        let lenB = try placeSong(songBSource, at: t, from: songB == nil ? min(150, max(0, duration(songA.recording) - 130)) : 0, length: 160)
        let cStart = b + lenB * 0.3, cLen = min(communionAudio.seconds(rate), lenB * 0.4), cEnd = cStart + cLen
        let sung = s.clips.indices.filter { s.clips[$0].at >= b - 0.1 && [6, 7, 8].contains(s.clips[$0].channel) }
        for i in sung.reversed() {
            let c = s.clips.remove(at: i)
            var before = c; before.length = cStart - c.at
            var after = c; after.at = cEnd; after.from = c.from + (cEnd - c.at); after.length = c.length - (cEnd - c.at)
            s.clips.append(before)
            if after.length > 1 { s.clips.append(after) }
        }
        s.clips.append(StressClip(channel: 8, source: add(normalised(Array(communionAudio.prefix(Int(cLen * rate))), to: -22, rate: rate)),
                                  at: cStart, from: 0, length: cLen, gain: 0))
        s.speech.append((cStart, cEnd))
        notes.append("Song 2: \(songBSource.title)\(songB == nil ? " (later in the song)" : "") (\(Int(lenB)) s), with a \(Int(cLen)) s communion talk in it")
        t += lenB + 5
        s.duration = t

        // The problems, and what's expected.
        let creepCh = [3, 4, 5].first { playing.contains($0) } ?? 2
        let touchCh = [4, 5, 2].first { playing.contains($0) && $0 != creepCh } ?? 2
        let bandNames = [1: "Drums", 2: "Bass", 3: "Guitar", 4: "Keys", 5: "Other"]
        func at(_ f: Double) -> Double { a + lenA * f }          // problems placed by how far into the song
        let roomStart = cEnd + 8, roomEnd = min(b + lenB - 5, roomStart + 40)
        s.gains = [
            StressGain(channels: [7], start: at(0.25), end: at(0.5), db: 8),
            StressGain(channels: [8], start: at(0.55), end: at(0.8), db: -10),
            StressGain(channels: [creepCh], start: at(0.12), end: at(0.93), db: 6, ramp: true),
            StressGain(channels: [6], start: at(0.68), end: at(0.93), db: -6),
            StressGain(channels: [1], start: at(0.65), end: at(0.65) + 1.5, db: 10),
            StressGain(channels: [1, 2, 3, 4, 5], start: cStart - 1, end: cEnd + 1, db: -12),   // the band plays quietly
        ]
        if roomEnd - roomStart >= 20 {
            // Only the room gets louder (the house PA, a full room): the stream's inputs don't change.
            s.gains.append(StressGain(channels: [0], start: roomStart, end: roomEnd, db: 6))
        }
        s.events = [
            .init(id: "alto", kind: .level, title: "Alto sings 8 dB louder", channels: [7], start: at(0.25), end: at(0.5), amount: 8),
            .init(id: "tenor", kind: .level, title: "Tenor backs off the mic (10 dB quieter)", channels: [8], start: at(0.55), end: at(0.8), amount: -10),
            .init(id: "creep", kind: .creep, title: "\(bandNames[creepCh] ?? "Band") creeps up 6 dB", channels: [creepCh], start: at(0.12), end: at(0.93), amount: 6),
            .init(id: "lead", kind: .level, title: "Lead vocal sinks 6 dB", channels: [6], start: at(0.68), end: at(0.93), amount: -6),
            .init(id: "fill", kind: .transient, title: "A loud drum fill", channels: [1], start: at(0.65), end: at(0.65) + 1.5),
            .init(id: "touch", kind: .manualTouch, title: "Someone moves the \(bandNames[touchCh] ?? "Bass") fader", channels: [touchCh], start: at(0.4), end: at(0.4), amount: -5),
            .init(id: "sing1", kind: .singing, title: "Singers in song 1 aren't taken for talking", channels: [6, 7, 8], start: a, end: a + lenA),
            .init(id: "welcome-talk", kind: .talking, title: "The leader talks between songs (on their vocal mic)", channels: [6], start: welcomeAt, end: welcomeAt + welcomeLen),
            .init(id: "welcome", kind: .speechOverMusic, title: "The leader's talking stays over the pad", channels: [6], start: welcomeAt, end: welcomeAt + welcomeLen),
            .init(id: "prayer", kind: .speechOverMusic, title: "Pastor prays over the pad", channels: [9], start: pastorAt, end: pastorAt + prayerLen),
            .init(id: "speakers", kind: .speakersMatch, title: "Quiet reader, then loud announcements on the tenor's mic", channels: [10, 8],
                  start: readerAt, end: readerAt + readerAudio.seconds(rate), start2: announcerAt, end2: announcerAt + announcerAudio.seconds(rate)),
            .init(id: "announce-talk", kind: .talking, title: "Announcements on a vocal mic are taken for talking", channels: [8], start: announcerAt, end: announcerAt + announcerAudio.seconds(rate)),
            .init(id: "thump", kind: .transient, title: "Someone bumps the pastor's mic", channels: [9], start: thumpAt, end: thumpAt + 0.3),
            .init(id: "communion-talk", kind: .talking, title: "Communion talk on the tenor's mic is taken for talking", channels: [8], start: cStart, end: cEnd),
            .init(id: "communion", kind: .speechOverMusic, title: "The communion talk stays over the quiet band", channels: [8], start: cStart, end: cEnd),
            .init(id: "sing2", kind: .singing, title: "Singers in song 2 aren't taken for talking", channels: [6, 7], start: b, end: b + lenB),
            .init(id: "sing3", kind: .singing, title: "The tenor's mic is a singer's again after communion", channels: [8], start: cEnd + 6, end: b + lenB),
            .init(id: "spare", kind: .openMic, title: "A spare vocal mic left on (it hears the band)", channels: [12], start: 0, end: s.duration),
            .init(id: "unused", kind: .openMic, title: "Unused inputs (hiss only)", channels: [20], start: 0, end: s.duration),
            .init(id: "leader", kind: .leadSinger, title: "Alto leads song 2 (chosen in the set)", channels: [7], start: b, end: cStart - 1),
            .init(id: "leader2", kind: .leadSinger, title: "Alto still leads song 2 after communion", channels: [7], start: cEnd + 1, end: b + lenB - 3),
        ]
        if roomEnd - roomStart >= 20 {
            s.events.append(.init(id: "room", kind: .roomLoud, title: "The room gets 6 dB louder", channels: [], start: roomStart, end: roomEnd, amount: 6))
        }
        // The starting mix: each band channel at the same level in the mix and the lead vocal `leadLift` over them, the
        // whole band at the stream target; every speaking mic set for a typical speaker (the reader comes in quiet and
        // the announcements loud, for the assistant to fix). The spare mic is up like a singer's.
        let nominal: [Int: Double] = [1: -18, 2: -21, 3: -23, 4: -25, 5: -22, 6: -20, 7: -25, 8: -27, 12: -25]
        let bandNow = s.channels.filter { [1, 2, 3, 4, 5, 7, 8].contains($0.number) && (playing.contains($0.number) || $0.number >= 6) }
        let base = settings.target - 10 * log10(Double(bandNow.count) + pow(10, settings.leadLift / 10))
        for i in s.channels.indices {
            let c = s.channels[i].number
            switch c {
            case 1...8 where c >= 6 || playing.contains(c):
                s.channels[i].fader = base + (c == 6 ? settings.leadLift : 0) - (nominal[c] ?? -25)
            case 9, 10, 11: s.channels[i].fader = settings.target - (-22)
            case 12: s.channels[i].fader = base - (nominal[12] ?? -25)
            default: break
            }
            s.channels[i].fader = (min(10, max(-30, s.channels[i].fader)) * 10).rounded() / 10
        }
        notes.append("Faders start at a balanced mix at your stream target (\(Int(settings.target)) LUFS).")
        if lenA < 100 { notes.append("Song 1 is short (\(Int(lenA)) s), so its problems overlap.") }
        notes.append("Running order: hiss, song 1, the leader talking over a pad, a prayer, a quiet reader, loud announcements on a vocal mic, a bumped mic, song 2 with a communion talk on a vocal mic. \(Int(s.duration / 60)) min \(Int(s.duration) % 60) s.")
        s.summary = notes
        return s
    }

    // MARK: Simulating

    /// Where the assistant wants each channel during the music (or speech), on average: the starting mix.
    nonisolated static func settledFaders(_ sim: AssistantSimulation, channels: [AssistantSimulation.Channel]) -> [AssistantSimulation.Channel] {
        channels.map { c in
            var c = c
            let wanted = sim.frames.compactMap { $0.playing.contains(c.number) ? $0.desired[c.number] : nil }.sorted()
            // Not for a channel that only plays now and then (a spare mic hearing the band), nor the speaking mics (set
            // for a typical speaker, so the quiet reader and loud announcements are the problem to fix): left as set.
            if wanted.count > 40, ![.ignore, .speech].contains(c.role), c.name != "Spare vocal mic" {
                c.fader = (min(10, max(-30, wanted[wanted.count / 2])) * 10).rounded() / 10
            }
            return c
        }
    }

    /// The sound classifier's readings of each vocal mic, from the whole session (as the console would send it).
    nonisolated static func classify(_ s: StressSession, channels: [Int]) -> [Int: [VoiceModes.Reading]] {
        let total = Int(s.duration * s.rate), chunk = Int(s.rate * 10)
        var out: [Int: [VoiceModes.Reading]] = [:]
        for c in channels {
            var samples = [Float](), buf = [Float](), seed = UInt32(c * 7919), bandSeed: UInt32 = 99
            samples.reserveCapacity(total)
            var i = 0
            while i < total {
                let n = min(chunk, total - i)
                let band = s.bleed[c] != nil ? s.band(start: i, count: n, seed: &bandSeed) : nil
                s.render(channel: c, start: i, count: n, into: &buf, seed: &seed, band: band)
                samples += buf
                i += n
            }
            out[c] = VoiceListener.readings(of: samples, rate: s.rate)
        }
        return out
    }

    nonisolated static func simulate(_ s: StressSession, channels: [AssistantSimulation.Channel], settings: AutoMixSettings,
                                     room: RoomLimitSettings, voices: [Int: [VoiceModes.Reading]] = [:],
                                     progress: @escaping @Sendable (Double) -> Void) -> AssistantSimulation {
        var sim = AssistantSimulation(settings: settings, room: room, channels: channels, events: s.events, voices: voices)
        var meters = Dictionary(uniqueKeysWithValues: channels.map { ($0.number, LoudnessMeter(sampleRate: s.rate)) })
        let block = Int(s.rate / 10)
        var buf: [Float] = []
        var seeds = Dictionary(uniqueKeysWithValues: channels.map { ($0.number, UInt32($0.number * 7919)) })
        var bandSeed: UInt32 = 99
        var i = 0, step = 0
        let total = Int(s.duration * s.rate)
        while i < total {
            let band = s.band(start: i, count: block, seed: &bandSeed)
            var levels: [Int: AssistantSimulation.Level] = [:]
            for c in channels {
                s.render(channel: c.number, start: i, count: block, into: &buf, seed: &seeds[c.number, default: 1], band: band)
                meters[c.number]!.process(buf)
                let m = meters[c.number]!
                levels[c.number] = .init(momentary: m.momentary, shortTerm: m.steady, noiseFloor: m.noiseFloor)
            }
            i += block
            sim.step(dt: 0.1, levels: levels, roomLevel: s.roomLevel(at: Double(i) / s.rate))
            step += 1
            if step % 50 == 0 { progress(Double(i) / Double(total)) }
        }
        return sim
    }

    // MARK: Exporting

    /// Writes the session as 32 mono WAV files (48 kHz, 16-bit), the script of problems, and how to play it into the
    /// console, into a new folder in the caches. Returns the folder.
    func export(songA: Song, songB: Song?, settings: AutoMixSettings) {
        phase = .exporting(0)
        let faders = Dictionary(uniqueKeysWithValues: simChannels.map { ($0.number, $0.fader) })
        Task {
            do {
                let s = try await Self.build(rate: Self.exportRate, songA: songA, songB: songB, settings: settings)
                for i in s.channels.indices { if let f = faders[s.channels[i].number] { s.channels[i].fader = f } }
                let folder = try await Task.detached(priority: .userInitiated) {
                    try Self.write(s) { f in Task { @MainActor in self.phase = .exporting(f) } }
                }.value
                exported = folder
                phase = results.isEmpty ? .idle : .done
            } catch {
                phase = .failed("Couldn't export: \(error.localizedDescription)")
            }
        }
    }

    nonisolated static func write(_ s: StressSession, progress: @escaping @Sendable (Double) -> Void) throws -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(16).replacingOccurrences(of: ":", with: ".")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mix assistant test \(stamp)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: s.rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let total = Int(s.duration * s.rate), chunk = Int(s.rate)
        // One pass through the session, writing every channel's file a second at a time (the band, for bleed, once).
        var files: [AVAudioFile] = []
        for c in s.channels {
            let name = String(format: "%02d %@.wav", c.number, c.name.replacingOccurrences(of: "/", with: "-"))
            files.append(try AVAudioFile(forWriting: folder.appendingPathComponent(name), settings: settings))
        }
        let buf = AVAudioPCMBuffer(pcmFormat: files[0].processingFormat, frameCapacity: AVAudioFrameCount(chunk))!
        var seeds = s.channels.map { UInt32($0.number * 7919) }
        var bandSeed: UInt32 = 99
        var samples: [Float] = []
        var i = 0
        while i < total {
            let count = min(chunk, total - i)
            try autoreleasepool {
            let band = s.band(start: i, count: count, seed: &bandSeed)
            for (n, c) in s.channels.enumerated() {
                s.render(channel: c.number, start: i, count: count, into: &samples, seed: &seeds[n], band: band)
                buf.frameLength = AVAudioFrameCount(count)
                let p = buf.floatChannelData![0]
                for k in 0..<count { p[k] = max(-1, min(1, samples[k])) }
                try files[n].write(from: buf)
            }
            }
            i += count
            progress(Double(i) / Double(total))
        }
        // Finish the files (their headers get the length), now rather than whenever they're released.
        if #available(iOS 18, macOS 15, *) { for f in files { f.close() } }
        files = []
        // The problems and what's expected, and the routing.
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Script: Encodable { let channels: [[String: String]]; let events: [AssistantSimulation.Event]; let seconds: Double }
        let script = Script(channels: s.channels.map { ["channel": "\($0.number)", "name": $0.name, "role": $0.role.title,
                                                         "fader": String(format: "%.1f", $0.fader)] },
                            events: s.events, seconds: s.duration)
        try enc.encode(script).write(to: folder.appendingPathComponent("script.json"))
        let leadNote = s.events.first { $0.kind == .leadSinger }.map {
            String(format: "\nSong 2 is led by channel %d from %.0f s: in the set, choose it as the song's lead singer.", $0.channels[0], $0.start)
        } ?? ""
        let readme = """
        StageCharts mix assistant test session
        \(s.summary.joined(separator: "\n"))

        32 mono WAV files, 48 kHz, one per console channel (01 Drums … 32), all the same length. Play them together
        from a multitrack player or DAW (Reaper, Logic) into the X32 over its USB card, track N to USB output N.

        On the X32 (save a scene first, and turn the main down or use headphones; never near a service):
          1. Routing → Card Output: leave as it is.
          2. Routing → Home → Inputs 1–8 … 25–32: set each block to Card 1–8 … Card 25–32.
          3. Set the faders to the starting mix below (or where you'd normally have them), then start the assistant
             (Production → Mix assistant) with each channel's role as listed.
          4. Afterwards, recall the scene to put the routing back.

        \(leadNote)
        Starting mix (channel, role, fader):
        \(s.channels.filter { $0.role != .ignore && !$0.name.contains("unused") }.map { String(format: "  %02d %@ (%@): %+.1f dB", $0.number, $0.name, $0.role.title, $0.fader) }.joined(separator: "\n"))

        What happens when (seconds into the files), and what the assistant should do, is in script.json.
        Only send recordings your church is licensed to use this way.
        """
        try readme.write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return folder
    }

    // MARK: Listening

    struct Mixdowns: Equatable {
        let folder: URL
        let without: URL
        let with: URL
    }

    /// Mixes the last run's session two ways, at full quality: with the faders left at the starting mix, and with the
    /// assistant's fader moves (and the main fader, for the room limit) as the simulation made them.
    func makeMixdowns(songA: Song, songB: Song?, settings: AutoMixSettings) {
        guard !frames.isEmpty else { return }
        phase = .mixing(0)
        let start = Dictionary(uniqueKeysWithValues: simChannels.map { ($0.number, $0.fader) })
        let frames = frames
        Task {
            do {
                let s = try await Self.build(rate: Self.exportRate, songA: songA, songB: songB, settings: settings)
                let m = try await Task.detached(priority: .userInitiated) {
                    try Self.writeMixdowns(s, start: start, frames: frames) { f in Task { @MainActor in self.phase = .mixing(f) } }
                }.value
                mixdowns = m
                phase = .done
            } catch {
                phase = .failed("Couldn't make the mixes: \(error.localizedDescription)")
            }
        }
    }

    /// Writes the two mixdowns (mono WAV, 48 kHz, 16-bit) into a new folder in the caches.
    nonisolated static func writeMixdowns(_ s: StressSession, start: [Int: Double], frames: [AssistantSimulation.Frame],
                                          progress: @escaping @Sendable (Double) -> Void) throws -> Mixdowns {
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(16).replacingOccurrences(of: ":", with: ".")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mix assistant mixes \(stamp)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: s.rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let withoutURL = folder.appendingPathComponent("1 Without the assistant.wav")
        let withURL = folder.appendingPathComponent("2 With the assistant.wav")
        var withoutFile: AVAudioFile? = try AVAudioFile(forWriting: withoutURL, settings: settings)
        var withFile: AVAudioFile? = try AVAudioFile(forWriting: withURL, settings: settings)
        let total = Int(s.duration * s.rate), chunk = Int(s.rate / 10)          // 100 ms at a time
        let a = AVAudioPCMBuffer(pcmFormat: withoutFile!.processingFormat, frameCapacity: AVAudioFrameCount(chunk))!
        let b = AVAudioPCMBuffer(pcmFormat: withFile!.processingFormat, frameCapacity: AVAudioFrameCount(chunk))!
        let numbers = s.channels.map(\.number)
        var seeds = numbers.map { UInt32($0 * 7919) }
        var bandSeed: UInt32 = 99
        var samples: [Float] = []
        var dry = [Float](repeating: 0, count: chunk), wet = [Float](repeating: 0, count: chunk)
        func gain(_ db: Double) -> Float { db <= -90 ? 0 : Float(pow(10, db / 20)) }
        // The assistant's faders at time t: between the two frames either side (frames are every half second).
        var k = 0
        func faders(at t: Double) -> (channels: [Int: Double], main: Double) {
            while k + 1 < frames.count, frames[k + 1].time <= t { k += 1 }
            guard !frames.isEmpty else { return ([:], 0) }
            let f0 = frames[k]
            guard k + 1 < frames.count, t > f0.time else { return (f0.faders, f0.main) }
            let f1 = frames[k + 1]
            let x = min(1, max(0, (t - f0.time) / max(0.001, f1.time - f0.time)))
            var out: [Int: Double] = [:]
            for (c, v) in f0.faders { out[c] = v + ((f1.faders[c] ?? v) - v) * x }
            return (out, f0.main + (f1.main - f0.main) * x)
        }
        // Soft limit near full scale, the same for both, so a loud moment doesn't crackle.
        func limit(_ x: Float) -> Float { abs(x) < 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((abs(x) - 0.8) / 0.2)) }
        var i = 0
        while i < total {
            let count = min(chunk, total - i)
            try autoreleasepool {
                for j in 0..<count { dry[j] = 0; wet[j] = 0 }
                let t0 = Double(i) / s.rate, t1 = Double(i + count) / s.rate
                let f0 = faders(at: t0)
                let kept = k
                let f1 = faders(at: t1)
                k = kept
                let band = s.band(start: i, count: count, seed: &bandSeed)
                for (n, c) in numbers.enumerated() {
                    s.render(channel: c, start: i, count: count, into: &samples, seed: &seeds[n], band: band)
                    let g = gain(start[c] ?? 0)
                    let w0 = gain((f0.channels[c] ?? start[c] ?? 0) + f0.main), w1 = gain((f1.channels[c] ?? start[c] ?? 0) + f1.main)
                    for j in 0..<count {
                        let x = samples[j]
                        dry[j] += x * g
                        wet[j] += x * (w0 + (w1 - w0) * Float(j) / Float(count))     // smooth within the 100 ms
                    }
                }
                a.frameLength = AVAudioFrameCount(count); b.frameLength = AVAudioFrameCount(count)
                let pa = a.floatChannelData![0], pb = b.floatChannelData![0]
                for j in 0..<count { pa[j] = limit(dry[j]); pb[j] = limit(wet[j]) }
                try withoutFile!.write(from: a)
                try withFile!.write(from: b)
            }
            i += count
            if (i / count) % 20 == 0 { progress(Double(i) / Double(total)) }
        }
        if #available(iOS 18, macOS 15, *) { withoutFile?.close(); withFile?.close() }
        withoutFile = nil; withFile = nil
        let readme = """
        StageCharts mix assistant test: two mixes of the same test service.

        1 Without the assistant: every fader stays at the starting mix, so you hear the scripted problems as they are.
        2 With the assistant: the same audio, with the fader moves the assistant made in the simulated run (and the
          main fader, when the room limit pulled it down).

        Both are mono, 48 kHz, with the same soft limit near full scale. What happens when is in the app's list
        (Mix assistant → Stress test → Listen). Only share recordings your church is licensed to use this way.
        """
        try readme.write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return Mixdowns(folder: folder, without: withoutURL, with: withURL)
    }

    // MARK: Audio helpers

    /// A soft pad: an open chord (root, fifth, octave, tenth) with a slow swell and a little movement.
    nonisolated static func pad(seconds: Double, rate: Double) -> [Float] {
        let n = Int(seconds * rate)
        let notes: [Double] = [146.83, 220.0, 293.66, 369.99]          // D, A, D, F#
        return (0..<n).map { i in
            let t = Double(i) / rate
            let swell = min(1, t / 2) * min(1, (seconds - t) / 2)
            let v = notes.enumerated().reduce(0.0) { sum, e in
                sum + sin(2 * .pi * e.element * (1 + 0.0015 * Double(e.offset)) * t) * (1 + 0.15 * sin(2 * .pi * 0.3 * t + Double(e.offset)))
            }
            return Float(v * swell * 0.1)
        }
    }

    nonisolated static func duration(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// A stretch of a file as mono samples at `rate`.
    nonisolated static func decode(_ url: URL, rate: Double, from: Double, seconds: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        file.framePosition = min(file.length, AVAudioFramePosition(from * inFormat.sampleRate))
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return [] }
        let want = Int(seconds * rate)
        var out: [Float] = []
        out.reserveCapacity(want + 4096)
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 16_384)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 16_384)!
        var done = false
        while out.count < want {
            outBuf.frameLength = 0
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, st in
                if done { st.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf) } catch { done = true; st.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { done = true; st.pointee = .endOfStream; return nil }
                st.pointee = .haveData
                return inBuf
            }
            if let err { throw err }
            out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
            if status == .endOfStream || status == .error || outBuf.frameLength == 0 { break }
        }
        return Array(out.prefix(want))
    }

    /// Scales audio so its loudness while sounding is about `lufs`; nil when it's silent most of the time (a track
    /// the song doesn't really have, e.g. guitar in a piano hymn), so it isn't boosted into noise.
    nonisolated static func sounding(_ x: [Float], to lufs: Double, rate: Double) -> [Float]? {
        var m = LoudnessMeter(sampleRate: rate)
        var values: [Double] = [], blocks = 0
        let block = Int(rate / 10)
        var i = 0
        while i + block <= x.count {
            x[i..<(i + block)].withUnsafeBufferPointer { _ = m.process($0) }
            blocks += 1
            if m.shortTerm > -45 { values.append(m.shortTerm) }
            i += block
        }
        guard blocks > 0, Double(values.count) / Double(blocks) > 0.5 else { return nil }
        return normalised(x, to: lufs, rate: rate)
    }

    /// Scales audio so its loudness while sounding (short-term, gated) is about `lufs`.
    nonisolated static func normalised(_ x: [Float], to lufs: Double, rate: Double) -> [Float] {
        var m = LoudnessMeter(sampleRate: rate)
        var values: [Double] = []
        let block = Int(rate / 10)
        var i = 0
        while i + block <= x.count {
            x[i..<(i + block)].withUnsafeBufferPointer { _ = m.process($0) }
            if m.shortTerm > -50 { values.append(m.shortTerm) }
            i += block
        }
        guard !values.isEmpty else { return x }
        values.sort()
        let typical = values[values.count / 2]
        let k = Float(pow(10, (lufs - typical) / 20))
        return x.map { $0 * k }
    }

    /// Text read by one of the device's voices, as mono samples at `rate`.
    static func speak(_ text: String, voice: Int, rate: Double) async throws -> [Float] {
        // Real voices only: the novelty ones (Bells, Cellos, Good News…) sing.
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") && !$0.voiceTraits.contains(.isNoveltyVoice) }
        let utterance = AVSpeechUtterance(string: text)
        if !voices.isEmpty { utterance.voice = voices[(voice * 3) % voices.count] }
        let synth = AVSpeechSynthesizer()
        let buffers: [AVAudioPCMBuffer] = await withCheckedContinuation { cont in
            var got: [AVAudioPCMBuffer] = []
            var finished = false
            synth.write(utterance) { buffer in
                guard !finished else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    finished = true; cont.resume(returning: got); return
                }
                got.append(pcm)
            }
        }
        _ = synth
        guard let first = buffers.first else { throw StressError.noVoice }
        // To float mono at `rate`.
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: first.format, to: outFormat) else { throw StressError.noVoice }
        var out: [Float] = []
        var index = 0
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 16_384)!
        while true {
            outBuf.frameLength = 0
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, st in
                guard index < buffers.count else { st.pointee = .endOfStream; return nil }
                st.pointee = .haveData
                index += 1
                return buffers[index - 1]
            }
            if let err { throw err }
            out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
            if status == .endOfStream || status == .error || outBuf.frameLength == 0 { break }
        }
        return out
    }

    enum StressError: LocalizedError {
        case noVoice
        var errorDescription: String? { "This device has no voice to read the spoken parts." }
    }
}

private extension Array where Element == Float {
    func seconds(_ rate: Double) -> Double { Double(count) / rate }
}

// MARK: - Screen

/// Plays the two mixdowns together, one heard at a time, so switching between them keeps your place.
@MainActor
final class MixdownPlayer: ObservableObject {
    @Published var assisted = true { didSet { applyVolumes() } }
    @Published private(set) var playing = false
    /// The playhead moves four times a second: in its own object, so only the time, slider and "Now" line redraw with it
    /// (an open menu on the screen would otherwise flicker).
    let clock = PlayheadClock()
    private(set) var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var problem: String?
    private var without: AVAudioPlayer?
    private var with: AVAudioPlayer?
    private var ticker: Timer?
    private(set) var loaded: AssistantStressTest.Mixdowns?

    func load(_ m: AssistantStressTest.Mixdowns) {
        guard m != loaded else { return }
        stop()
        do {
            without = try AVAudioPlayer(contentsOf: m.without)
            with = try AVAudioPlayer(contentsOf: m.with)
            without?.prepareToPlay(); with?.prepareToPlay()
            duration = min(without?.duration ?? 0, with?.duration ?? 0)
            position = 0
            loaded = m
            problem = nil
            applyVolumes()
        } catch {
            problem = "Couldn't open the mixes: \(error.localizedDescription)"
        }
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard let a = without, let b = with else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        if position >= duration - 0.1 { position = 0 }
        a.currentTime = position; b.currentTime = position
        let at = a.deviceCurrentTime + 0.1           // both start on the same instant
        a.play(atTime: at); b.play(atTime: at)
        playing = true
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func pause() {
        without?.pause(); with?.pause()
        if let t = with?.currentTime { position = t }
        playing = false
        ticker?.invalidate()
    }

    func stop() {
        pause()
        without = nil; with = nil; loaded = nil
    }

    func seek(to t: Double) {
        let was = playing
        if was { pause() }
        position = min(max(0, t), duration)
        if was { play() }
    }

    private func tick() {
        guard let b = with else { return }
        position = b.currentTime
        if !b.isPlaying && playing { playing = false; ticker?.invalidate(); position = duration }
    }

    private func applyVolumes() {
        without?.volume = assisted ? 0 : 1
        with?.volume = assisted ? 1 : 0
    }
}

@available(iOS 17, macOS 14, *)
struct AssistantStressTestView: View {
    @EnvironmentObject private var library: SongLibrary
    @ObservedObject private var assistant = StreamAssistant.shared
    @StateObject private var test = AssistantStressTest()
    @StateObject private var splitter = StemSplitter()
    @Environment(\.dismiss) private var dismiss
    @State private var songA: String?
    @State private var songB: String?
    @State private var chartFor: String?
    @State private var moving = false
    @State private var savingMixes = false
    @State private var debugStarted = false
    @StateObject private var listen = MixdownPlayer()

    private var songs: [AssistantStressTest.Song] { AssistantStressTest.songs(library) }
    private func song(_ id: String?) -> AssistantStressTest.Song? { songs.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Builds a 32-channel test service from your own songs (split into tracks), your recorded parts and spoken word, with problems scripted in: a singer too loud, a guitar creeping up, a quiet reader, a bumped mic, a fader someone moves… It runs the assistant against a simulated console, with your settings, and scores what it did. Nothing on your console changes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                songsSection
                runSection
                if !test.results.isEmpty { listenSection }
                if !test.results.isEmpty { resultsSection }
                if let id = chartFor, let r = test.results.first(where: { $0.id == id }) { chartSection(r) }
                exportSection
            }
            .formStyle(.grouped)
            .navigationTitle("Mix assistant stress test")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileMover(isPresented: $moving, file: test.exported) { _ in }
            .fileMover(isPresented: $savingMixes, file: test.mixdowns?.folder) { _ in }
            .onChange(of: test.mixdowns) { m in if let m { listen.load(m) } else { listen.stop() } }
            .onDisappear { listen.stop() }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 640)
        #endif
        .onAppear {
            if songA == nil { songA = songs.first { !$0.stems.isEmpty }?.id ?? songs.first?.id }
            #if DEBUG
            guard !debugStarted else { return }
            debugStarted = true
            if ProcessInfo.processInfo.arguments.contains("-stressRun"), let a = song(songA), !a.stems.isEmpty {
                test.run(songA: a, songB: song(songB), settings: assistant.settings, room: assistant.room)
            }
            if ProcessInfo.processInfo.arguments.contains("-stressMix"), let a = song(songA), !a.stems.isEmpty {
                Task {      // testing: run, then make the mixes, then note them in stress-mix.txt
                    while test.phase != .done { try? await Task.sleep(for: .seconds(1)); if case .failed = test.phase { return } }
                    test.makeMixdowns(songA: a, songB: song(songB), settings: assistant.settings)
                    while test.mixdowns == nil { try? await Task.sleep(for: .seconds(1)); if case .failed(let e) = test.phase { print(e); return } }
                    let m = test.mixdowns!
                    let d = { (u: URL) in (try? AVAudioFile(forReading: u)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0 }
                    try? await Task.sleep(for: .seconds(1))
                    listen.seek(to: 180); listen.play()
                    try? await Task.sleep(for: .seconds(2))
                    let p1 = listen.position
                    listen.assisted = false
                    try? await Task.sleep(for: .seconds(1))
                    let p2 = listen.position
                    listen.pause()
                    let r = "\(m.folder.path)\nwithout \(d(m.without)) s, with \(d(m.with)) s, events \(test.events.map(\.title))\nplaying from 180: \(p1) then \(p2) after switching"
                    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stress-mix.txt")
                    try? r.write(to: url, atomically: true, encoding: .utf8)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-stressExport"), let a = song(songA), !a.stems.isEmpty {
                test.export(songA: a, songB: song(songB), settings: assistant.settings)
            }
            #endif
        }
    }

    private var songsSection: some View {
        Section {
            if songs.isEmpty {
                Text("Add a recording to a song in Practice (Plan → a song → Practice) and split it into tracks. The test uses its drums, bass, keys, other and vocals as band channels.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("First song", selection: $songA) {
                    ForEach(songs) { s in Text(s.title + (s.stems.isEmpty ? " (not split)" : "")).tag(Optional(s.id)) }
                }
                Picker("Second song", selection: $songB) {
                    Text("The first song again (later in it)").tag(String?.none)
                    ForEach(songs) { s in Text(s.title + (s.stems.isEmpty ? " (not split)" : "")).tag(Optional(s.id)) }
                }
                ForEach([songA, songB].compactMap { song($0) }.filter { $0.stems.isEmpty }) { s in
                    if splitter.busy {
                        ProgressView { Text("Splitting \(s.title)…") }
                    } else if StemSplitter.available {
                        Button("Split “\(s.title)” into tracks", systemImage: "square.split.2x2") {
                            splitter.split(s.recording, sixStems: true) { songA = songA }
                        }
                    } else {
                        Text("“\(s.title)” needs splitting, on a Mac with Apple silicon or a recent iPad or iPhone.").foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Songs")
        } footer: {
            Text("Split into six tracks gives separate guitar and keys channels. Alto and Tenor come from the song's parts in Practice if it has them; otherwise from its vocals.")
        }
    }

    private var runSection: some View {
        Section {
            let ready = song(songA).map { !$0.stems.isEmpty } ?? false
            switch test.phase {
            case .building(let what): ProgressView { Text(what) }
            case .running(let f): ProgressView(value: f) { Text("Running the assistant…") }
            case .exporting(let f): ProgressView(value: f) { Text("Writing the 32 files…") }
            case .failed(let m): Text(m).foregroundStyle(.red)
            default: EmptyView()
            }
            Button(test.results.isEmpty ? "Run the stress test" : "Run it again", systemImage: "play.circle") {
                guard let a = song(songA) else { return }
                chartFor = nil
                test.run(songA: a, songB: song(songB), settings: assistant.settings, room: assistant.room)
            }
            .disabled(!ready || busy)
        } footer: {
            Text("Uses the assistant's settings from this page\(assistant.room.enabled ? ", including the room limit" : "; the room limit is off, so its test is skipped").")
        }
    }

    private var busy: Bool {
        switch test.phase { case .building, .running, .exporting, .mixing: return true; default: return false }
    }

    private var resultsSection: some View {
        Section {
            let passed = test.results.filter(\.passed).count
            LabeledContent("Result", value: "\(passed) of \(test.results.count) passed")
                .font(.headline)
            ForEach(test.results) { r in
                Button { chartFor = chartFor == r.id ? nil : r.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r.passed ? .green : .red)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).foregroundStyle(.primary)
                            Text("Should: \(r.expected)").font(.caption).foregroundStyle(.secondary)
                            Text("Did: \(r.actual)").font(.caption).foregroundStyle(r.passed ? Color.secondary : Color.red)
                        }
                        Spacer()
                        if !r.channels.isEmpty || r.id == "room" { Image(systemName: "chart.xyaxis.line").foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Results")
        } footer: {
            Text(test.summary.joined(separator: " ") + " Tap a result to see its faders over time.")
        }
    }

    private func chartSection(_ r: AssistantSimulation.Result) -> some View {
        Section(r.title) {
            let from = max(0, r.start - 20), to = r.end + 30
            let shown = test.frames.filter { $0.time >= from && $0.time <= to }
            Chart {
                RectangleMark(xStart: .value("Start", r.start), xEnd: .value("End", max(r.end, r.start + 1)))
                    .foregroundStyle(.yellow.opacity(0.15))
                ForEach(r.channels.isEmpty ? [0] : r.channels, id: \.self) { c in
                    let name = c == 0 ? "Main" : (test.channels.first { $0.number == c }?.name ?? "Ch \(c)")
                    ForEach(shown, id: \.time) { f in
                        LineMark(x: .value("Seconds", f.time), y: .value("Fader (dB)", c == 0 ? f.main : (f.faders[c] ?? 0)))
                            .foregroundStyle(by: .value("Channel", name))
                    }
                }
            }
            .chartYAxisLabel("Fader (dB)")
            .chartXAxisLabel("Seconds into the test")
            .frame(height: 220)
        }
    }

    @ViewBuilder private var listenSection: some View {
        Section {
            if test.mixdowns == nil {
                Button("Make the two mixes to listen to", systemImage: "headphones") {
                    guard let a = song(songA) else { return }
                    test.makeMixdowns(songA: a, songB: song(songB), settings: assistant.settings)
                }
                .disabled(busy)
                if case .mixing(let f) = test.phase {
                    ProgressView(value: f) { Text("Mixing all 32 channels…") }
                }
            } else {
                Picker("Hear", selection: $listen.assisted) {
                    Text("Without the assistant").tag(false)
                    Text("With the assistant").tag(true)
                }
                .pickerStyle(.segmented)
                HStack(spacing: 12) {
                    Button { listen.toggle() } label: {
                        Image(systemName: listen.playing ? "pause.fill" : "play.fill").frame(width: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    MixdownPlayhead(clock: listen.clock, duration: listen.duration) { listen.seek(to: $0) }
                }
                MixdownNow(clock: listen.clock, events: test.events)
                Menu {
                    ForEach(test.events) { e in
                        Button("\(clock(e.start))  \(e.title)") { listen.seek(to: max(0, e.start - 5)); if !listen.playing { listen.play() } }
                    }
                } label: {
                    Label("Jump to a problem…", systemImage: "list.bullet")
                }
                if let p = listen.problem { Text(p).foregroundStyle(.red) }
                Button("Save the two mixes…", systemImage: "square.and.arrow.down") { savingMixes = true }
            }
        } header: {
            Text("Listen")
        } footer: {
            Text("Two mixes of the same test service: one with every fader left at the starting mix, one with the fader moves the assistant made. Both play together, so switching keeps your place. Use headphones; jumping to a problem starts 5 s before it.")
        }
    }

    private func clock(_ t: Double) -> String { MixdownPlayhead.time(t) }

    private var exportSection: some View {
        Section {
            Button("Export the session as 32 files…", systemImage: "square.and.arrow.up") {
                guard let a = song(songA) else { return }
                test.export(songA: a, songB: song(songB), settings: assistant.settings)
            }
            .disabled(!(song(songA).map { !$0.stems.isEmpty } ?? false) || busy)
            if let folder = test.exported {
                Button("Save “\(folder.lastPathComponent)”…", systemImage: "folder") { moving = true }
            }
        } header: {
            Text("Play it into the X32")
        } footer: {
            Text("32 mono WAV files (48 kHz, about 40 MB each), the script of problems and a README with the X32 routing steps. Play them from a multitrack player into the console over USB, with the inputs set to Card, and run the assistant on the real faders.")
        }
    }
}

/// The mixdowns' time and slider, redrawn with the playhead on their own.
private struct MixdownPlayhead: View {
    @ObservedObject var clock: PlayheadClock
    let duration: Double
    let seek: (Double) -> Void

    var body: some View {
        Text(Self.time(clock.position)).monospacedDigit().frame(width: 52, alignment: .trailing)
        Slider(value: Binding(get: { clock.position }, set: { seek($0) }), in: 0...max(1, duration))
        Text(Self.time(duration)).monospacedDigit().foregroundStyle(.secondary)
    }

    static func time(_ t: Double) -> String {
        let s = Int(max(0, t).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Which scripted problems are happening at the playhead.
private struct MixdownNow: View {
    @ObservedObject var clock: PlayheadClock
    let events: [AssistantSimulation.Event]

    var body: some View {
        let t = clock.position
        let now = events.filter { t >= $0.start && t < max($0.end, $0.start + 2) }
        Text(now.isEmpty ? "Now: nothing scripted" : "Now: " + now.map(\.title).joined(separator: " · "))
            .font(.callout).foregroundStyle(now.isEmpty ? Color.secondary : Color.orange)
    }
}
