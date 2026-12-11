import SwiftUI
import AVFoundation
import ChordProKit
#if os(macOS)
import CoreAudio
#endif

/// The click's sound.
enum ClickSound: String, CaseIterable, Identifiable {
    case beep, wood, stick
    var id: String { rawValue }
    var title: String {
        switch self {
        case .beep: return "Beep"
        case .wood: return "Woodblock"
        case .stick: return "Stick"
        }
    }
}

/// Where the click, the pad and backing tracks go.
enum AudioRouting: String, CaseIterable, Identifiable {
    case together, clickLeft, clickRight, outputs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .together: return "Click, pad and tracks together (stereo)"
        case .clickLeft: return "Click left, pad and tracks right"
        case .clickRight: return "Click right, pad and tracks left"
        case .outputs: return "Separate outputs (audio interface)"
        }
    }
}

/// How long the click plays once started.
enum ClickLength: String, CaseIterable, Identifiable {
    case continuous, countIn
    var id: String { rawValue }
    var title: String { self == .continuous ? "Until stopped" : "Count-in, then stops" }
}

/// A song's own click and pad choices (saved with the song's settings, so every device follows them).
struct SongAudio: Codable, Equatable {
    enum Choice: String, Codable, CaseIterable, Identifiable {
        case auto, start, stop
        var id: String { rawValue }
    }
    /// auto: as set in Settings → Click & pad.
    var click: Choice = .auto
    var pad: Choice = .auto
    /// The pad sound for this song (`PadSound.raw`); nil = the usual one.
    var padSound: String?

    var isDefault: Bool { self == SongAudio() }
    /// For view task ids: changes when any choice does.
    var signature: String { "\(click.rawValue)/\(pad.rawValue)/\(padSound ?? "")" }
}

/// Shared between the main thread (settings) and the audio thread (rendering). Plain word-sized values: a
/// render that reads a half-updated setting just plays one buffer with the old value.
final class ClickRenderState: @unchecked Sendable {
    // Settings
    var running = false
    var bpm: Double = 120
    var beatsPerBar = 4
    var volume: Float = 0.8
    var accent = true
    var sound: ClickSound = .beep
    var stopAfterBeats = 0              // 0 = until stopped
    var linked = false
    var routing: AudioRouting = .together
    var clickChannel = 0                // first channel of the click's pair (outputs routing)
    var padChannel = 0                  // first channel of the pad's pair (outputs routing)
    var latencyHost: UInt64 = 0         // output latency, in host ticks (Link alignment)
    // Backing track
    var track: UnsafeMutableRawPointer? // Unmanaged<TrackBuffer>, kept alive by StageAudio
    var trackPlaying = false
    var trackPos: Double = 0            // frames into the track (fractional when its rate differs from the output's)
    var trackGain: Float = 0.8
    var trackChannel = 0                // first channel of the tracks' pair (outputs routing)
    var trackFade: Float = 1
    var trackFading = false
    var trackFadeStep: Float = 0
    var trackClock = false              // the click follows the track's beats
    var trackFirstBeat: Double = 0      // seconds into the track of beat 1
    // Render state
    var beat: Double = 0
    var lastBeat = Int.min
    var clicksPlayed = 0
    var voiceAge = Int.max
    var voiceAccent = false
    var noise: UInt32 = 22222
    // For the screen: the latest beat in the bar (0-based) and a counter that moves with every click.
    var shownBeat = 0
    var clickCount = 0
}

/// StageCharts' own audio: a click that follows the song's tempo (or Ableton Link's beat), routed to the outputs
/// the player picks. One AVAudioSourceNode renders everything straight into the output's channels, so on an
/// interface with more than two outputs the click can go to its own pair (in-ear mixes).
@MainActor
final class StageAudio: ObservableObject {
    private let link: LinkSession
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let state = ClickRenderState()
    private let pad = PadSynth()
    private var releaseScheduled = false
    private var ticker: Timer?
    private var lastSongID: String?
    private var taps: [Date] = []
    private var songPadSound: PadSound?
    private var playingSound: PadSound?
    private var wantedSerial = 0
    private var loopCache: [URL: (loop: PadLoop, used: Date)] = [:]

    // MARK: Published state

    @Published private(set) var running = false
    /// The beat in the bar now sounding (1-based), while the click runs.
    /// The beat changes on every click, so it lives in its own object that only the flashing click button watches:
    /// menus and pickers elsewhere (the pad's toolbar menu, Settings → Click & pad) aren't redrawn on every beat.
    let beat = ClickBeat()
    private(set) var beatInBar: Int {
        get { beat.inBar }
        set { beat.inBar = newValue }
    }
    /// Bumps on every click (the screen flashes on it).
    private(set) var clickCount: Int {
        get { beat.count }
        set { beat.count = newValue }
    }
    /// The tempo the click is at (the song's, tapped, or Link's).
    @Published private(set) var bpm: Double = 120
    @Published private(set) var beatsPerBar = 4
    /// Output channels of the current device (2 for most; more on an audio interface).
    @Published private(set) var outputChannels = 2
    @Published private(set) var outputName = ""
    @Published private(set) var problem: String?
    /// The pad is playing (or fading in).
    @Published private(set) var padOn = false
    /// The key the pad is in, and a key waiting for Engage (when the pad waits for a switch).
    @Published private(set) var padKey: Key?
    @Published private(set) var pendingKey: Key?
    /// The sounding key of the song on screen (after transpose; capo doesn't change it).
    @Published private(set) var songKey: Key?
    /// The song whose backing track is loaded (the one on screen), whether it's decoded, playing, and how long.
    @Published private(set) var trackSongID: String?
    @Published private(set) var trackReady = false
    @Published private(set) var trackPlaying = false
    @Published private(set) var trackDuration: Double = 0
    /// Where the track is (for the toolbar button).
    let trackClock = TrackClock()
    private var trackCache: [URL: TrackBuffer] = [:]
    private var currentTrack: (songID: String, url: URL, options: TrackOptions)?
    private var loadingTrack: URL?
    /// The click was started by the track (so it stops with it).
    private var clickFromTrack = false
    private var playingTrackSong: String?
    /// Sample rate the engine renders at (0 until it's connected).
    private var renderRate: Double = 0

    // MARK: Settings (this device only: audio hardware differs per machine)

    @Published var sound: ClickSound { didSet { save(sound.rawValue, "clickSound"); state.sound = sound } }
    @Published var volume: Double { didSet { save(volume, "clickVolume"); state.volume = Float(volume) } }
    @Published var accent: Bool { didSet { save(accent, "clickAccent"); state.accent = accent } }
    @Published var length: ClickLength { didSet { save(length.rawValue, "clickLength") } }
    @Published var countInBars: Int { didSet { save(countInBars, "clickCountInBars") } }
    @Published var startOnSong: Bool { didSet { save(startOnSong, "clickStartOnSong") } }
    /// Lock the click to Ableton Link's beat when Link is on.
    @Published var followLink: Bool { didSet { save(followLink, "clickFollowLink"); updateLinked() } }
    @Published var routing: AudioRouting { didSet { save(routing.rawValue, "audioRouting"); state.routing = routing } }
    /// First output of the click's pair (1, 3, 5…), for the outputs routing.
    @Published var clickOutput: Int { didSet { save(clickOutput, "clickOutput"); state.clickChannel = clickOutput - 1 } }
    /// First output of the pad's pair, for the outputs routing.
    @Published var padOutput: Int { didSet { save(padOutput, "padOutput"); state.padChannel = padOutput - 1 } }
    @Published var padVolume: Double { didSet { save(padVolume, "padVolume"); pad.volume = Float(padVolume) } }
    /// The usual pad sound (a song can choose its own).
    @Published var padSound: PadSound {
        didSet { save(padSound.raw, "padPatch"); if songPadSound == nil, padOn, let k = padKey { request(k) } }
    }
    /// Pad packs loaded on this device.
    @Published private(set) var packs: [PadPack] = PadPacks.list()
    @Published var padChord: PadChord { didSet { save(padChord.rawValue, "padChord"); pad.chord = padChord } }
    /// Seconds a key change crossfades over.
    @Published var padFade: Double { didSet { save(padFade, "padFade"); pad.fadeSeconds = padFade } }
    /// A new song's key waits for Engage (a switch or the pad button) instead of changing as the song opens.
    @Published var padWaits: Bool { didSet { save(padWaits, "padWaits"); if !padWaits, let k = pendingKey { setPadKey(k) } } }
    @Published var trackVolume: Double { didSet { save(trackVolume, "trackVolume"); state.trackGain = Float(trackVolume) } }
    /// First output of the backing tracks' pair, for the outputs routing.
    @Published var trackOutput: Int { didSet { save(trackOutput, "trackOutput"); state.trackChannel = trackOutput - 1 } }
    #if os(macOS)
    /// The output device's UID; empty = the Mac's default output.
    @Published var deviceUID: String { didSet { save(deviceUID, "audioDeviceUID"); rebuild() } }
    #endif

    init(link: LinkSession) {
        self.link = link
        let d = UserDefaults.standard
        sound = ClickSound(rawValue: d.string(forKey: "clickSound") ?? "") ?? .beep
        volume = d.object(forKey: "clickVolume") as? Double ?? 0.8
        accent = d.object(forKey: "clickAccent") as? Bool ?? true
        length = ClickLength(rawValue: d.string(forKey: "clickLength") ?? "") ?? .continuous
        countInBars = d.object(forKey: "clickCountInBars") as? Int ?? 1
        startOnSong = d.bool(forKey: "clickStartOnSong")
        followLink = d.object(forKey: "clickFollowLink") as? Bool ?? true
        routing = AudioRouting(rawValue: d.string(forKey: "audioRouting") ?? "") ?? .together
        clickOutput = d.object(forKey: "clickOutput") as? Int ?? 3
        padOutput = d.object(forKey: "padOutput") as? Int ?? 1
        padVolume = d.object(forKey: "padVolume") as? Double ?? 0.6
        padSound = PadSound(raw: d.string(forKey: "padPatch") ?? "warm")
        padChord = PadChord(rawValue: d.string(forKey: "padChord") ?? "") ?? .open
        padFade = d.object(forKey: "padFade") as? Double ?? 4
        padWaits = d.bool(forKey: "padWaits")
        trackVolume = d.object(forKey: "trackVolume") as? Double ?? 0.85
        trackOutput = d.object(forKey: "trackOutput") as? Int ?? 1
        #if os(macOS)
        deviceUID = d.string(forKey: "audioDeviceUID") ?? ""
        #endif
        pad.volume = Float(padVolume); pad.chord = padChord; pad.fadeSeconds = padFade
        state.padChannel = padOutput - 1
        state.sound = sound; state.volume = Float(volume); state.accent = accent
        state.routing = routing; state.clickChannel = clickOutput - 1
        state.trackGain = Float(trackVolume); state.trackChannel = trackOutput - 1
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began
            Task { @MainActor in if began { self?.stop(); self?.stopTrack() } }
        }
        #endif
    }

    private func save(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }

    private var isLinked: Bool { followLink && link.enabled }
    private func updateLinked() { state.linked = isLinked }

    // MARK: Song

    /// The song on screen: its tempo and time signature. Starts the click if set to, when the song is new.
    func songChanged(id: String, bpm newBPM: Int?, time: String?, key: Key? = nil, choices: SongAudio = SongAudio()) {
        songPadSound = choices.padSound.map(PadSound.init(raw:))
        if let key { songKey = key }
        padFollow(key)
        let fresh = id != lastSongID
        lastSongID = id
        beatsPerBar = Self.beats(in: time)
        state.beatsPerBar = beatsPerBar
        if let newBPM, newBPM >= 20, newBPM <= 400 { bpm = Double(newBPM) } else if fresh { bpm = 120 }
        state.bpm = bpm
        guard fresh else { return }
        switch choices.click {
        case .start: if !running { start() }
        case .stop: if running { stop() }
        case .auto: if startOnSong { start() }
        }
        switch choices.pad {
        case .start: if !padOn { startPad() }
        case .stop: if padOn { stopPad() }
        case .auto: break
        }
    }

    /// Clicks per bar for a time signature: 4/4 → 4, 3/4 → 3, 6/8 → 2 (dotted quarters), 7/8 → 7.
    static func beats(in time: String?) -> Int {
        let parts = (time ?? "4/4").split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let top = parts.first, top >= 1, top <= 32 else { return 4 }
        if parts.count == 2, parts[1] == 8, top > 3, top % 3 == 0 { return top / 3 }
        return top
    }

    // MARK: Transport

    func toggle() { running ? stop() : start() }

    func start() {
        updateLinked()
        state.bpm = bpm
        state.beatsPerBar = beatsPerBar
        state.stopAfterBeats = length == .countIn ? max(1, countInBars) * beatsPerBar : 0
        state.beat = -0.000_001
        state.lastBeat = isLinked ? Int.min : -1      // linked: set from Link's beat on the first render
        state.clicksPlayed = 0
        state.voiceAge = .max
        if isLinked {
            link.quantum = Double(beatsPerBar)
            if link.startStopSync { link.start() }
        }
        guard startEngine() else { return }
        state.running = true
        running = true
        beatInBar = 0
        startTicker()
    }

    func stop() {
        state.running = false
        running = false
        clickFromTrack = false
        beatInBar = 0
        if !padOn && !trackPlaying { ticker?.invalidate(); ticker = nil }
        releaseEngineWhenQuiet()
    }

    /// Lets the audio hardware go once neither the click nor the pad (or its reverb) is sounding.
    private func releaseEngineWhenQuiet() {
        guard !releaseScheduled else { return }
        releaseScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.releaseScheduled = false
            guard !self.running, !self.padOn, !self.trackPlaying else { return }
            if self.pad.audible || self.state.trackPlaying { self.releaseEngineWhenQuiet(); return }
            self.engine.stop()
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    // MARK: Pad

    func togglePad() { padOn ? stopPad() : startPad() }

    func startPad() {
        guard startEngine() else { return }
        if padKey == nil, let k = songKey { padKey = k }
        if let k = pendingKey { padKey = k; pendingKey = nil }
        if let k = padKey { request(k) }
        pad.on = true
        padOn = true
        if ticker == nil { startTicker() }
    }

    func stopPad() {
        pad.on = false
        padOn = false
        pendingKey = nil
        if !running && !trackPlaying { ticker?.invalidate(); ticker = nil }
        releaseEngineWhenQuiet()
    }

    /// Engage: move the pad to the key that's waiting (or, if the pad is off, start it).
    func engagePad() {
        if !padOn { startPad(); return }
        if let k = pendingKey { setPadKey(k) }
    }

    /// The song's key changed: the pad follows now, or stages the key for Engage.
    /// Also follows a song's own pad sound (crossfading to it), even for a song with no key.
    private func padFollow(_ key: Key?) {
        guard padOn else { if let key { padKey = key }; pendingKey = nil; return }
        guard let k = key ?? padKey else { return }
        if k == padKey {
            pendingKey = nil
            if effectiveSound != playingSound { request(k) }
            return
        }
        if padWaits { pendingKey = k } else { setPadKey(k) }
    }

    private func setPadKey(_ key: Key) {
        padKey = key
        pendingKey = nil
        if padOn { request(key) }
    }

    /// The pad sound for the song on screen.
    var effectiveSound: PadSound { songPadSound ?? padSound }

    /// Moves the pad to a key in the current sound. A pack's recording is decoded off the main thread the first
    /// time; the pad stays where it is until it's ready.
    private func request(_ key: Key) {
        let sound = effectiveSound
        playingSound = sound
        wantedSerial &+= 1
        guard case .pack(let name) = sound else {
            if case .synth(let patch) = sound { send(key, patch: patch) }
            return
        }
        guard let pack = packs.first(where: { $0.name == name }), let (url, shift) = pack.file(for: key.root) else {
            problem = "The pad pack “\(name)” isn't on this device, so the pad plays Warm."
            send(key, patch: .warm)
            return
        }
        let pitch = pow(2, Double(shift) / 12)
        if loopCache[url] != nil {
            loopCache[url]?.used = Date()
            send(key, loop: loopCache[url]?.loop, pitch: pitch)
            return
        }
        let serial = wantedSerial
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try PadLoop.load(url) } }.value
            guard let self else { return }
            switch result {
            case .success(let loop):
                self.loopCache[url] = (loop, Date())
                if serial == self.wantedSerial { self.send(key, loop: loop, pitch: pitch) }
            case .failure(let error):
                self.problem = "Couldn't play the pad: \(error.localizedDescription)"
            }
            self.trimLoops()
        }
    }

    private func send(_ key: Key, patch: PadPatch = .warm, loop: PadLoop? = nil, pitch: Double = 1) {
        pad.requestRoot = key.root
        pad.requestMinor = key.isMinor
        pad.requestPatch = patch
        pad.requestLoop = loop.map { Unmanaged.passUnretained($0).toOpaque() }
        pad.requestPitch = pitch
        pad.requestSerial &+= 1
        trimLoops()
    }

    /// Keeps the three most recently used recordings decoded; frees others once the pad has stopped playing them.
    private func trimLoops() {
        guard loopCache.count > 3 else { return }
        let keep = Set(loopCache.sorted { $0.value.used > $1.value.used }.prefix(3).map(\.key))
        for (url, entry) in loopCache where !keep.contains(url) && !pad.isUsing(Unmanaged.passUnretained(entry.loop).toOpaque()) {
            loopCache[url] = nil
        }
    }

    // MARK: Pad packs

    /// Adds a pad pack from a picked folder (or files); returns its name.
    @discardableResult
    func importPack(from urls: [URL]) throws -> String {
        let pack = try PadPacks.importPack(from: urls)
        packs = PadPacks.list()
        return pack.name
    }

    func deletePack(_ name: String) {
        PadPacks.delete(name)
        packs = PadPacks.list()
        if padSound == .pack(name) { padSound = .synth(.warm) }
    }

    /// Sounds to choose from: the built-in ones, then this device's packs.
    var soundChoices: [PadSound] { PadPatch.allCases.map { .synth($0) } + packs.map { .pack($0.name) } }

    /// Tap tempo: two or more taps under two seconds apart set the click's tempo (and Link's, when following it).
    func tap() {
        let now = Date()
        taps = taps.filter { now.timeIntervalSince($0) < 2.5 } + [now]
        if taps.count > 5 { taps.removeFirst(taps.count - 5) }
        guard taps.count >= 2 else { return }
        let gaps = zip(taps.dropFirst(), taps).map { $0.timeIntervalSince($1) }
        let t = (60 / (gaps.reduce(0, +) / Double(gaps.count))).rounded()
        guard t >= 30, t <= 300 else { return }
        bpm = t
        state.bpm = t
        if isLinked { link.setTempo(t) }
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        if loopCache.count > 3 { trimLoops() }
        if state.clickCount != clickCount {
            clickCount = state.clickCount
            beatInBar = state.shownBeat + 1
        }
        if isLinked, abs(link.tempo - bpm) > 0.01 { bpm = link.tempo }
        if running && !state.running { stop() }       // a count-in finished
        if trackPlaying {
            if state.trackPlaying, let raw = state.track {
                let t = Unmanaged<TrackBuffer>.fromOpaque(raw).takeUnretainedValue()
                let p = state.trackPos / t.rate
                if Int(p * 4) != Int(trackClock.position * 4) { trackClock.position = p }
            } else {
                trackEnded()                           // played to the end
            }
        }
    }

    // MARK: Backing track

    /// The song on screen and its backing track (nil: it has none). Decodes it ahead so it starts at once.
    /// Another song opening fades out a track that's playing.
    func setTrack(songID: String, url: URL?, options: TrackOptions) {
        if trackPlaying, playingTrackSong != songID { stopTrack(fade: 2) }
        trackSongID = songID
        guard let url else {
            currentTrack = nil; trackReady = false; trackDuration = 0
            return
        }
        currentTrack = (songID, url, options)
        if let b = trackCache[url] {
            trackReady = true; trackDuration = b.seconds
            return
        }
        trackReady = false; trackDuration = 0
        guard loadingTrack != url else { return }
        loadingTrack = url
        let rate = outputRate
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try TrackBuffer.load(url, rate: rate) } }.value
            guard let self else { return }
            if self.loadingTrack == url { self.loadingTrack = nil }
            switch result {
            case .success(let b):
                self.trackCache[url] = b
                self.trimTracks()
                if self.currentTrack?.url == url { self.trackReady = true; self.trackDuration = b.seconds }
            case .failure(let error):
                if self.currentTrack?.url == url { self.problem = "Couldn't play the backing track: \(error.localizedDescription)." }
            }
        }
    }

    func toggleTrack() { trackPlaying ? stopTrack() : startTrack() }

    /// Plays the song's backing track from the top (and the click with it, if the song says so).
    func startTrack() {
        guard let c = currentTrack else { problem = "This song has no backing track."; return }
        guard let buffer = trackCache[c.url] else { problem = "The backing track is still loading."; return }
        guard startEngine() else { return }
        problem = nil
        state.trackPlaying = false
        state.track = Unmanaged.passUnretained(buffer).toOpaque()
        state.trackPos = 0
        state.trackFade = 1
        state.trackFading = false
        state.trackGain = Float(trackVolume)
        state.trackFirstBeat = c.options.firstBeat
        state.trackClock = c.options.click
        if c.options.click {
            updateLinked()
            state.bpm = bpm
            state.beatsPerBar = beatsPerBar
            state.stopAfterBeats = length == .countIn ? max(1, countInBars) * beatsPerBar : 0
            state.lastBeat = Int(floor(-c.options.firstBeat * bpm / 60 - 1e-9))
            state.clicksPlayed = 0
            state.voiceAge = .max
            state.running = true
            running = true
            clickFromTrack = true
        }
        state.trackPlaying = true
        trackPlaying = true
        playingTrackSong = c.songID
        trackClock.position = 0
        if ticker == nil { startTicker() }
        if c.options.scroll {
            AutoScroller.shared.start(songID: c.songID, seconds: max(10, buffer.seconds - c.options.firstBeat),
                                      wait: c.options.firstBeat, withTrack: true)
        }
    }

    /// Stops the track, fading over `fade` seconds (a short fade so it doesn't click).
    func stopTrack(fade: Double = 0.15) {
        guard trackPlaying else { return }
        state.trackFadeStep = Float(1 / (max(0.01, fade) * (renderRate > 0 ? renderRate : 48_000)))
        state.trackFading = true
        trackEnded()
    }

    private func trackEnded() {
        trackPlaying = false
        state.trackClock = false
        if clickFromTrack { stop() }
        if let id = playingTrackSong { AutoScroller.shared.trackStopped(songID: id) }
        playingTrackSong = nil
        if !running && !padOn { ticker?.invalidate(); ticker = nil }
        releaseEngineWhenQuiet()
    }

    /// Keeps the current song's track and the one playing; frees the rest.
    private func trimTracks() {
        let playing = state.track
        for (url, b) in trackCache where url != currentTrack?.url {
            if Unmanaged.passUnretained(b).toOpaque() == playing { continue }
            trackCache[url] = nil
        }
    }

    /// The output's sample rate (tracks are decoded at it).
    private var outputRate: Double {
        if renderRate > 0 { return renderRate }
        #if os(iOS)
        let r = AVAudioSession.sharedInstance().sampleRate
        #else
        let r = engine.outputNode.outputFormat(forBus: 0).sampleRate
        #endif
        return r > 0 ? r : 48_000
    }

    // MARK: Engine

    private func startEngine() -> Bool {
        problem = nil
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            // Mixes with other apps (Playback, a music app) rather than stopping them.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if session.maximumOutputNumberOfChannels > 2 {
                try? session.setPreferredOutputNumberOfChannels(session.maximumOutputNumberOfChannels)
            }
        } catch {
            problem = "Couldn't start audio: \(error.localizedDescription)"
            return false
        }
        #endif
        if source == nil { connect() }
        if engine.isRunning { return true }
        do {
            try engine.start()
            return true
        } catch {
            problem = "Couldn't start audio: \(error.localizedDescription)"
            return false
        }
    }

    /// Output device or channels changed: reconnect with the new format, carrying on if the click was running.
    private func rebuild() {
        let wasRunning = engine.isRunning
        engine.stop()
        if let source { engine.disconnectNodeOutput(source); engine.detach(source) }
        source = nil
        if running || wasRunning {
            if startEngine() == false { stop() }
        } else {
            refreshOutputInfo()
        }
    }

    private func refreshOutputInfo() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        outputChannels = max(2, s.outputNumberOfChannels)
        outputName = s.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        #else
        outputChannels = max(2, Int(engine.outputNode.outputFormat(forBus: 0).channelCount))
        outputName = AudioDevices.outputs().first { $0.uid == deviceUID }?.name ?? "Default output"
        #endif
    }

    private func connect() {
        #if os(macOS)
        AudioDevices.select(uid: deviceUID, on: engine)
        #endif
        let hw = engine.outputNode.outputFormat(forBus: 0)
        let channels = max(2, Int(hw.channelCount))
        let rate = hw.sampleRate > 0 ? hw.sampleRate : 48000
        renderRate = rate
        let format: AVAudioFormat
        if channels > 2, let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) {
            format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        } else {
            format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        }
        refreshOutputInfo()
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        let latency = s.outputLatency + s.ioBufferDuration
        #else
        let latency = engine.outputNode.presentationLatency
        #endif
        state.latencyHost = MIDIClockEngine.host(nanos: max(0, latency) * 1e9)
        let st = state, link = link, sr = rate, pad = pad
        let node = AVAudioSourceNode(format: format) { _, timestamp, frames, abl -> OSStatus in
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : mach_absolute_time()
            StageAudio.render(st, pad: pad, link: link, host: host, frames: Int(frames), rate: sr, buffers: UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.outputNode, format: format)
        source = node
    }

    // MARK: Rendering (audio thread)

    nonisolated private static let voiceLength = 0.09     // seconds a click rings

    nonisolated private static func render(_ s: ClickRenderState, pad: PadSynth, link: LinkSession, host: UInt64, frames: Int, rate: Double,
                                           buffers: UnsafeMutableAudioBufferListPointer) {
        for b in buffers {
            guard let p = b.mData else { continue }
            memset(p, 0, Int(b.mDataByteSize))
        }
        guard buffers.count >= 2 else { return }
        // Where the track is at the start of this buffer (the click follows it, when it's started with the track).
        var trackSeconds: Double?
        if s.trackPlaying, s.trackClock, let raw = s.track {
            trackSeconds = s.trackPos / Unmanaged<TrackBuffer>.fromOpaque(raw).takeUnretainedValue().rate
        }
        if pad.on || pad.audible { mixPad(s, pad: pad, frames: frames, rate: rate, buffers: buffers) }
        if s.trackPlaying { mixTrack(s, frames: frames, rate: rate, buffers: buffers) }
        guard s.running else { return }
        var beat = s.beat
        var tempo = s.bpm
        if let trackSeconds {
            beat = (trackSeconds - s.trackFirstBeat) * tempo / 60
        } else if s.linked {
            let l = link.audioBeat(host: host &+ s.latencyHost, quantum: Double(s.beatsPerBar))
            beat = l.beat; tempo = l.tempo
            if s.lastBeat == Int.min { s.lastBeat = Int(floor(beat)) }    // first click on the next beat
        }
        let step = tempo / 60 / rate
        let length = Int(voiceLength * rate)
        let (left, right) = channels(s, count: buffers.count)
        let l = buffers[left].mData!.assumingMemoryBound(to: Float.self)
        let r = buffers[right].mData!.assumingMemoryBound(to: Float.self)
        let gain = s.volume * s.volume
        for i in 0..<frames {
            let whole = Int(floor(beat))
            if whole > s.lastBeat {
                s.lastBeat = whole
                if s.stopAfterBeats > 0 && s.clicksPlayed >= s.stopAfterBeats {
                    s.running = false
                    break
                }
                let inBar = ((whole % s.beatsPerBar) + s.beatsPerBar) % s.beatsPerBar
                s.voiceAge = 0
                s.voiceAccent = s.accent && inBar == 0
                s.clicksPlayed += 1
                s.shownBeat = inBar
                s.clickCount &+= 1
            }
            if s.voiceAge < length {
                let v = voice(s, t: Double(s.voiceAge) / rate) * gain
                s.voiceAge += 1
                switch s.routing {
                case .together, .outputs: l[i] += v; r[i] += v
                case .clickLeft: l[i] += v
                case .clickRight: r[i] += v
                }
            }
            beat += step
        }
        s.beat = beat
    }

    #if DEBUG
    /// Testing: renders `seconds` of click offline and returns each click's start (sample index) and peak per channel.
    static func debugRender(bpm: Double, time: String, countInBars: Int?, routing: AudioRouting, channels: Int = 2,
                            seconds: Double, link: LinkSession) -> (onsets: [Int], peaks: [Float]) {
        let s = ClickRenderState()
        s.running = true; s.bpm = bpm; s.beatsPerBar = beats(in: time); s.routing = routing; s.clickChannel = 2
        s.stopAfterBeats = countInBars.map { $0 * s.beatsPerBar } ?? 0
        s.beat = -0.000_001; s.lastBeat = -1
        let rate = 48000.0, frames = 512
        var onsets: [Int] = [], peaks = [Float](repeating: 0, count: channels)
        let bufs = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
        defer { bufs.forEach { $0.deallocate() } }
        let abl = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(abl.unsafeMutablePointer) }
        var count = 0
        for block in 0..<Int(seconds * rate) / frames {
            for c in 0..<channels { abl[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: bufs[c]) }
            let before = s.clickCount
            render(s, pad: PadSynth(), link: link, host: mach_absolute_time(), frames: frames, rate: rate, buffers: abl)
            if s.clickCount != before {
                // find the first non-silent sample of this block on any channel
                let i = (0..<frames).first { f in bufs.contains { abs($0[f]) > 0.0001 } } ?? 0
                onsets.append(block * frames + i)
                _ = count; count += 1
            }
            for c in 0..<channels { for f in 0..<frames { peaks[c] = max(peaks[c], abs(bufs[c][f])) } }
        }
        return (onsets, peaks)
    }
    #endif

    #if DEBUG
    /// Testing: renders a backing track (and the click started with it) offline. Returns each click's start (sample
    /// index), peaks per channel for the click alone and the track alone, and whether the track stopped at its end.
    static func debugTrackRender(_ track: TrackBuffer, bpm: Double, firstBeat: Double, routing: AudioRouting,
                                 seconds: Double, link: LinkSession) -> (onsets: [Int], peaks: [Float], ended: Bool) {
        let s = ClickRenderState()
        s.routing = routing; s.bpm = bpm; s.beatsPerBar = 4; s.volume = 1
        s.track = Unmanaged.passUnretained(track).toOpaque()
        s.trackPos = 0; s.trackGain = 1; s.trackClock = true; s.trackFirstBeat = firstBeat
        s.lastBeat = Int(floor(-firstBeat * bpm / 60 - 1e-9))
        s.running = true; s.trackPlaying = true
        let rate = 48000.0, frames = 480
        var onsets: [Int] = [], peaks = [Float](repeating: 0, count: 2)
        let bufs = (0..<2).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: frames) }
        defer { bufs.forEach { $0.deallocate() } }
        let abl = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(abl.unsafeMutablePointer) }
        for block in 0..<Int(seconds * rate) / frames {
            for c in 0..<2 { abl[c] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: bufs[c]) }
            let before = s.clickCount
            render(s, pad: PadSynth(), link: link, host: mach_absolute_time(), frames: frames, rate: rate, buffers: abl)
            if s.clickCount != before {
                // the click's first sample in this block: the first big jump on the click's side
                let side = routing == .clickRight ? 1 : 0
                let i = (1..<frames).first { f in abs(bufs[side][f] - bufs[side][f - 1]) > 0.05 } ?? 0
                onsets.append(block * frames + i)
            }
            for c in 0..<2 { for f in 0..<frames { peaks[c] = max(peaks[c], abs(bufs[c][f])) } }
        }
        return (onsets, peaks, !s.trackPlaying)
    }

    /// Testing: runs the real engine silently for a moment; returns (running, clicks, channels, problem).
    func debugSilentRun() async -> String {
        start()
        state.volume = 0
        pad.volume = 0
        startPad()
        try? await Task.sleep(nanoseconds: 1_600_000_000)
        var r = "engine=\(engine.isRunning) clicks=\(state.clickCount) beatInBar=\(beatInBar) channels=\(outputChannels) output=\(outputName) padKey=\(padKey?.description ?? "-") padSounding=\(pad.audible) problem=\(problem ?? "none")"
        stop(); state.volume = Float(volume)
        stopPad()
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        r += " | after stopping both: engine=\(engine.isRunning)"
        pad.volume = Float(padVolume)
        return r
    }
    #endif

    /// Renders the pad and adds it to its channels: stereo on its pair, or summed to the side opposite the click.
    nonisolated private static func mixPad(_ s: ClickRenderState, pad: PadSynth, frames: Int, rate: Double,
                                           buffers: UnsafeMutableAudioBufferListPointer) {
        var done = 0
        while done < frames {
            let n = min(4096, frames - done)
            pad.render(frames: n, rate: rate)
            func out(_ c: Int) -> UnsafeMutablePointer<Float> { buffers[c].mData!.assumingMemoryBound(to: Float.self) + done }
            switch s.routing {
            case .together, .outputs:
                let first = s.routing == .outputs && buffers.count > 2 ? max(0, min(buffers.count - 2, s.padChannel)) : 0
                let l = out(first), r = out(first + 1)
                for i in 0..<n { l[i] += pad.scratchL[i]; r[i] += pad.scratchR[i] }
            case .clickLeft, .clickRight:
                let o = out(s.routing == .clickLeft ? 1 : 0)
                for i in 0..<n { o[i] += (pad.scratchL[i] + pad.scratchR[i]) * 0.7 }
            }
            done += n
        }
    }

    /// Adds the backing track: stereo on its pair, or summed to the side opposite the click. Plays through to the
    /// end (or a fade-out), then marks itself stopped.
    nonisolated private static func mixTrack(_ s: ClickRenderState, frames: Int, rate: Double,
                                             buffers: UnsafeMutableAudioBufferListPointer) {
        guard let raw = s.track else { s.trackPlaying = false; return }
        let t = Unmanaged<TrackBuffer>.fromOpaque(raw).takeUnretainedValue()
        let step = t.rate / rate, last = t.frames - 1, sm = t.samples
        let gain = s.trackGain * s.trackGain / 32_768
        func out(_ c: Int) -> UnsafeMutablePointer<Float> { buffers[c].mData!.assumingMemoryBound(to: Float.self) }
        var pos = s.trackPos
        var fade = s.trackFade
        let split = s.routing == .clickLeft || s.routing == .clickRight
        let first = s.routing == .outputs && buffers.count > 2 ? max(0, min(buffers.count - 2, s.trackChannel)) : 0
        let l = out(split ? (s.routing == .clickLeft ? 1 : 0) : first)
        let r = out(split ? (s.routing == .clickLeft ? 1 : 0) : first + 1)
        for i in 0..<frames {
            let idx = Int(pos)
            if idx >= last { s.trackPlaying = false; break }
            if s.trackFading {
                fade -= s.trackFadeStep
                if fade <= 0 { s.trackPlaying = false; fade = 0; break }
            }
            let frac = Float(pos - Double(idx)), a = idx * 2
            let lv = (Float(sm[a]) + (Float(sm[a + 2]) - Float(sm[a])) * frac) * gain * fade
            let rv = (Float(sm[a + 1]) + (Float(sm[a + 3]) - Float(sm[a + 1])) * frac) * gain * fade
            if split { l[i] += (lv + rv) * 0.7 } else { l[i] += lv; r[i] += rv }
            pos += step
        }
        s.trackPos = pos
        s.trackFade = fade
    }

    /// The two channels the click plays on.
    nonisolated private static func channels(_ s: ClickRenderState, count: Int) -> (Int, Int) {
        guard s.routing == .outputs, count > 2 else { return (0, 1) }
        let first = max(0, min(count - 2, s.clickChannel))
        return (first, first + 1)
    }

    /// One sample of the click, `t` seconds after it starts.
    nonisolated private static func voice(_ s: ClickRenderState, t: Double) -> Float {
        let a = s.voiceAccent
        switch s.sound {
        case .beep:
            let f = a ? 1760.0 : 1320.0
            return Float(sin(2 * .pi * f * t) * exp(-t / 0.018) * (a ? 0.9 : 0.6))
        case .wood:
            let f = a ? 1250.0 : 900.0
            let x = sin(2 * .pi * f * t) * 0.7 + sin(2 * .pi * f * 2.76 * t) * 0.3
            return Float(x * exp(-t / 0.012) * (a ? 1.0 : 0.7))
        case .stick:
            s.noise = s.noise &* 1_664_525 &+ 1_013_904_223
            let n = Double(Int32(bitPattern: s.noise)) / Double(Int32.max)
            let f = a ? 2600.0 : 2100.0
            return Float((n * 0.6 + sin(2 * .pi * f * t) * 0.5) * exp(-t / 0.006) * (a ? 1.0 : 0.7))
        }
    }
}

#if os(macOS)
/// The Mac's audio output devices, and choosing one for the engine.
enum AudioDevices {
    struct Device: Identifiable, Hashable { var uid: String; var name: String; var channels: Int; var id: String { uid } }

    static func outputs() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = channels(id)
            guard ch > 0, let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return Device(uid: uid, name: name, channels: ch)
        }
    }

    /// Points the engine's output at the device with `uid` (empty = system default).
    static func select(uid: String, on engine: AVAudioEngine) {
        guard !uid.isEmpty, let id = deviceID(uid), let unit = engine.outputNode.audioUnit else { return }
        var dev = id
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private static func deviceID(_ uid: String) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids.first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    private static func channels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
#endif

/// The click's current beat (see `StageAudio.beat`).
@MainActor
final class ClickBeat: ObservableObject {
    @Published var inBar = 0
    @Published var count = 0
}
