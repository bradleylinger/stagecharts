import Foundation
import AVFoundation
import MixerKit
#if os(macOS)
import CoreAudio
#endif

// Livestream mix assistant: listens to every channel of the console's USB feed (each USB channel carries one
// input before its fader), measures loudness, and moves the stream console's channel faders — slowly, within a
// set range of where you put them — to keep the band balanced, the lead vocal on top and the spoken word clear.
// It never touches mutes, preamp gains or anything but channel faders, and leaves a fader alone for a while
// after someone moves it.

/// Reads the USB channels and keeps a loudness meter per channel (audio thread → snapshot on the main thread),
/// and the room microphone's A-weighted level for the room limit (a USB channel, or a microphone on this device).
final class AssistantAudio: @unchecked Sendable {
    struct Level { var momentary: Double; var shortTerm: Double; var noiseFloor: Double; var peak: Double }

    /// What to listen to.
    struct Plan {
        /// The console's USB channels (for balancing channels).
        var usb = true
        /// The Mac's input for the USB channels (nil = the system input).
        var device: UInt32?
        /// The room mic is this USB channel (0-based).
        var roomChannel: Int?
        /// The room mic is a microphone on this device (iPad/iPhone built-in mic, or `micDevice` on the Mac).
        var roomMic = false
        var micDevice: UInt32?
    }

    private let engine = AVAudioEngine()
    #if os(macOS)
    private let micEngine = AVAudioEngine()     // the room mic, alongside the USB channels
    #endif
    private let lock = NSLock()
    private var meters: [LoudnessMeter] = []
    private var room: RoomLevelMeter?
    private var roomChannel: Int?
    private var testTimer: DispatchSourceTimer?
    /// Tells talking from singing on the vocal mics.
    private var voiceListener: VoiceListener?
    var voices: VoiceListener? { lock.lock(); defer { lock.unlock() }; return voiceListener }

    private(set) var channelCount = 0
    private(set) var sourceName = ""
    private(set) var roomName = ""

    #if os(macOS)
    struct Device: Identifiable, Hashable { var id: AudioDeviceID; var name: String; var channels: Int }

    /// Audio inputs on this Mac with their channel counts.
    static func inputDevices() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput,
                                               mElement: kAudioObjectPropertyElementMain)
            var sz: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &sz) == noErr, sz > 0 else { return nil }
            let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(sz), alignment: 16)
            defer { raw.deallocate() }
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, raw) == noErr else { return nil }
            let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
            let n = list.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard n > 0 else { return nil }
            var name: CFString = "" as CFString
            var na = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            var nsz = UInt32(MemoryLayout<CFString>.size)
            _ = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &na, 0, nil, &nsz, $0) }
            return Device(id: id, name: name as String, channels: n)
        }
    }

    private static func use(_ device: UInt32?, on engine: AVAudioEngine) {
        guard let device, let unit = engine.inputNode.audioUnit else { return }
        var d = AudioDeviceID(device)
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d,
                             UInt32(MemoryLayout<AudioDeviceID>.size))
    }
    #endif

    func start(_ plan: Plan) throws {
        stop()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-assistantTestSignal") { startTestSignal(plan); return }
        #endif
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        // Record only: nothing this iPad plays can leak into the console's USB returns. Measurement mode turns
        // off the microphone's automatic gain, so the room level is real.
        try s.setCategory(.record, mode: .measurement)
        try s.setActive(true)
        if plan.roomMic {
            // iOS records from one input at a time: the built-in mic instead of the console's USB.
            if let mic = s.availableInputs?.first(where: { $0.portType == .builtInMic }) { try s.setPreferredInput(mic) }
            roomName = s.currentRoute.inputs.first?.portName ?? "Microphone"
            try startEngine(engine, usb: false, roomFromFirstChannel: true)
            return
        }
        try? s.setPreferredInput(nil)
        if s.maximumInputNumberOfChannels > 1 { try? s.setPreferredInputNumberOfChannels(s.maximumInputNumberOfChannels) }
        sourceName = s.currentRoute.inputs.first?.portName ?? "Audio input"
        roomChannel = plan.roomChannel
        try startEngine(engine, usb: true, roomFromFirstChannel: false)
        #else
        if plan.usb || plan.roomChannel != nil {
            Self.use(plan.device, on: engine)
            sourceName = Self.inputDevices().first { $0.id == plan.device }?.name ?? "System input"
            roomChannel = plan.roomChannel
            try startEngine(engine, usb: true, roomFromFirstChannel: false)
        }
        if plan.roomMic {
            Self.use(plan.micDevice, on: micEngine)
            roomName = Self.inputDevices().first { $0.id == plan.micDevice }?.name ?? "System input"
            try startEngine(micEngine, usb: false, roomFromFirstChannel: true)
        }
        #endif
    }

    /// Taps an engine's input: every channel into its loudness meter (USB), and the room mic into the room meter.
    private func startEngine(_ e: AVAudioEngine, usb: Bool, roomFromFirstChannel: Bool) throws {
        let input = e.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw AssistantError.noInput }
        let chans = Int(format.channelCount)
        lock.lock()
        if usb {
            channelCount = chans
            meters = (0..<chans).map { _ in LoudnessMeter(sampleRate: format.sampleRate) }
            voiceListener = VoiceListener(sampleRate: format.sampleRate)
        }
        if roomFromFirstChannel || (usb && (roomChannel ?? chans) < chans) { room = RoomLevelMeter(sampleRate: format.sampleRate) }
        lock.unlock()
        let roomIndex = roomFromFirstChannel ? 0 : (usb ? roomChannel : nil)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength), have = Int(buffer.format.channelCount)
            self.lock.lock()
            if usb { for c in 0..<min(have, self.meters.count) { _ = self.meters[c].process(UnsafeBufferPointer(start: data[c], count: n)) } }
            if let r = roomIndex, r < have { _ = self.room?.process(UnsafeBufferPointer(start: data[r], count: n)) }
            let voices = usb ? self.voiceListener : nil
            self.lock.unlock()
            voices?.feed(data, frames: n, channels: have)
        }
        e.prepare()
        try e.start()
    }

    func stop() {
        testTimer?.cancel(); testTimer = nil
        let wasRunning = channelCount > 0 || room != nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        #if os(macOS)
        if micEngine.isRunning { micEngine.stop() }
        micEngine.inputNode.removeTap(onBus: 0)
        #endif
        #if os(iOS)
        if wasRunning { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #else
        _ = wasRunning
        #endif
        lock.lock(); meters = []; room = nil; voiceListener?.stop(); voiceListener = nil; lock.unlock()
        channelCount = 0; roomChannel = nil; sourceName = ""; roomName = ""
    }

    func levels() -> [Level] {
        lock.lock(); defer { lock.unlock() }
        // The assistant rides faders from the steady short-term loudness (short hits barely move it).
        return meters.map { Level(momentary: $0.momentary, shortTerm: $0.steady, noiseFloor: $0.noiseFloor, peak: $0.peak) }
    }

    /// The room mic's A-weighted level, dBFS (add the calibration for dBA): last second, and the average the limit uses.
    func roomLevel() -> (fast: Double, average: Double)? {
        lock.lock(); defer { lock.unlock() }
        return room.map { ($0.fast, $0.average) }
    }

    #if DEBUG
    /// -assistantTestSignal: eight made-up channels instead of a USB feed (lead vocal quiet, a loud guitar,
    /// a speaker who talks every 20 s, an unused input) for testing against the stand-in console. The room mic
    /// hears a 1 kHz tone that's loud (-8 dBFS) for 20 s, then quiet (-30 dBFS) for 20 s.
    private func startTestSignal(_ plan: Plan) {
        let rate = 48000.0
        let usb = plan.usb || plan.roomChannel != nil
        channelCount = usb ? 8 : 0
        sourceName = usb ? "Test signal (8 channels)" : ""
        roomName = plan.roomMic ? "Test room mic" : ""
        let hasRoom = plan.roomMic || plan.roomChannel != nil
        lock.lock()
        meters = usb ? (0..<8).map { _ in LoudnessMeter(sampleRate: rate) } : []
        room = hasRoom ? RoomLevelMeter(sampleRate: rate) : nil
        lock.unlock()
        let levels: [Double] = [-34, -30, -18, -24, -26, -28, -99, -30]     // dBFS per channel
        var t = 0.0
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let n = Int(rate / 10)
            let talking = Int(t / 10) % 2 == 1                              // channel 8 talks every other 10 s
            func tone(_ db: Double, _ hz: Double) -> [Float] {
                let a = db <= -99 ? 0.00001 : pow(10, db / 20)
                return (0..<n).map { i in Float(a * sin(2 * .pi * hz * (t + Double(i) / rate))) }
            }
            self.lock.lock()
            for c in 0..<self.meters.count {
                var db = levels[c]
                if c == 7 && !talking { db = -99 }
                tone(db, 220.0 * Double(c + 1)).withUnsafeBufferPointer { _ = self.meters[c].process($0) }
            }
            if hasRoom { self.room?.process(tone(Int(t / 20) % 2 == 0 ? -8 : -30, 1000)) }
            self.lock.unlock()
            t += 0.1
        }
        timer.resume()
        testTimer = timer
    }
    #endif
}

enum AssistantError: LocalizedError {
    case noInput
    var errorDescription: String? { "No audio input. Connect the console's USB to this device." }
}

/// A USB channel's job in the mix.
struct AssistantChannel: Codable, Hashable {
    var role: AutoMixRole
    /// Console channel this USB channel carries (normally the same number).
    var channel: Int
    /// Louder or quieter than the others in its role (LU).
    var offset: Double = 0
}

@MainActor
final class StreamAssistant: ObservableObject {
    static let shared = StreamAssistant()

    struct Live: Equatable {
        var momentary = -120.0
        var playing = false
        var target: Double?
        var fader: Double?
        var moved: Double = 0          // from where you set it (dB)
        var heldFor: Int = 0           // seconds left after someone moved it
        /// Why the assistant isn't counting this channel, when it isn't.
        var reason: String?
    }

    /// Where the room level comes from.
    enum RoomSource: String, Codable, CaseIterable, Identifiable {
        case deviceMic, consoleChannel
        var id: String { rawValue }
    }

    /// The room limit as it's working now.
    struct RoomLive: Equatable {
        var fast: Double               // dBA, last second
        var average: Double            // dBA, what the limit works from
        var cut: Double = 0            // main fader below where you set it (dB)
        var state: RoomLimiter.State = .under
        var heldFor: Int = 0
        var note: String?
    }

    @Published private(set) var running = false
    @Published var paused = false
    @Published private(set) var sourceName = ""
    @Published private(set) var channelCount = 0
    @Published var problem: String?
    @Published var settings: AutoMixSettings { didSet { save() } }
    @Published var channels: [Int: AssistantChannel] { didSet { save() } }
    /// Levels and the room reading change ten times a second, so they live in their own object that only the meters and
    /// readouts watch: the rest of the assistant's screen (with its Role menus) isn't redrawn by every tick.
    let readouts = AssistantReadouts()
    private(set) var live: [Int: Live] {
        get { readouts.live }
        set { readouts.live = newValue }
    }
    /// Balance channel faders from the USB channels (off: only the room limit runs).
    @Published var balance: Bool = UserDefaults.standard.object(forKey: "assistant.balance") as? Bool ?? true {
        didSet { UserDefaults.standard.set(balance, forKey: "assistant.balance") }
    }
    @Published var room: RoomLimitSettings { didSet { save() } }
    @Published var roomSource: RoomSource = RoomSource(rawValue: UserDefaults.standard.string(forKey: "assistant.roomSource") ?? "") ?? .deviceMic {
        didSet { UserDefaults.standard.set(roomSource.rawValue, forKey: "assistant.roomSource") }
    }
    /// The USB channel carrying a room mic on the console (1-based).
    @Published var roomChannel: Int = UserDefaults.standard.object(forKey: "assistant.roomChannel") as? Int ?? 32 {
        didSet { UserDefaults.standard.set(roomChannel, forKey: "assistant.roomChannel") }
    }
    /// dB SPL that reads 0 dBFS, per room-mic source (set by Calibrate).
    @Published private(set) var calibrations: [String: Double] =
        UserDefaults.standard.dictionary(forKey: "assistant.roomCalibration") as? [String: Double] ?? [:] {
        didSet { UserDefaults.standard.set(calibrations, forKey: "assistant.roomCalibration") }
    }
    private(set) var roomLive: RoomLive? {
        get { readouts.room }
        set { readouts.room = newValue }
    }
    @Published private(set) var roomName = ""
    #if os(macOS)
    /// The Mac's input to listen to, by name (device ids change between restarts); nil = system input.
    @Published var deviceName: String? = UserDefaults.standard.string(forKey: "assistant.device") {
        didSet { UserDefaults.standard.set(deviceName, forKey: "assistant.device") }
    }
    /// The Mac's input for the room mic; nil = system input.
    @Published var roomMicName: String? = UserDefaults.standard.string(forKey: "assistant.roomMic") {
        didSet { UserDefaults.standard.set(roomMicName, forKey: "assistant.roomMic") }
    }
    #endif

    /// On iPad and iPhone, the built-in mic replaces the USB input, so the channels can't be balanced at the same time.
    var micExcludesBalance: Bool {
        #if os(iOS)
        return room.enabled && roomSource == .deviceMic
        #else
        return false
        #endif
    }
    /// Balancing channels in this run.
    var balancing: Bool { balance && !micExcludesBalance }

    /// The calibration key for the room source in use (a microphone by name, or the console channel).
    private var roomKey: String {
        switch roomSource {
        case .consoleChannel: return "console:\(roomChannel)"
        case .deviceMic:
            #if os(macOS)
            return "mic:" + (roomMicName ?? "system")
            #else
            return "mic:builtin"
            #endif
        }
    }
    /// dB SPL at 0 dBFS for the room source; a guess until calibrated.
    var calibration: Double { calibrations[roomKey] ?? 110 }
    var isCalibrated: Bool { calibrations[roomKey] != nil }

    /// "My sound level meter reads `reading` dBA right now": sets the room mic's calibration from its last second.
    func calibrate(reading: Double) {
        guard let r = audio.roomLevel(), r.fast > -100 else { return }
        calibrations[roomKey] = reading - r.fast
    }

    private let audio = AssistantAudio()
    private let store = MixerStore.shared
    private var timer: Timer?
    private var lastTick = Date()
    /// The channel bookkeeping and decisions (shared with the stress test's simulated console).
    private var core = AssistantCore(settings: AutoMixSettings())
    /// The console channel leading the song on stage (from the set), if it isn't the usual lead vocal.
    var leadForCurrentSong: (() -> Int?)?
    /// The mics a moment on stage (Communion, Announcements…) has someone speaking into (console channels).
    var speakersNow: (() -> [Int])?
    /// Those mics now, by USB channel (for the screen).
    @Published private(set) var momentSpeakers: Set<Int> = []
    /// The channel leading now, when a song's leader differs from the usual one (for the screen).
    @Published private(set) var songLead: Int?
    /// Vocal mics someone is talking into now (mixed as speaking), by USB channel.
    @Published private(set) var talking: Set<Int> = []
    private var voiceModes = VoiceModes()
    /// The fader position we last set or saw (to notice someone else moving it).
    private var expected: [Int: Float] = [:]
    private var silentSince: Date?
    // The main fader, for the room limit: where you set it, what we last sent / saw, and the level we're steering.
    private var limiter = RoomLimiter(settings: RoomLimitSettings())
    private var mainHome: Double?
    private var mainExpected: Float?
    private var mainCommanded: Double?
    private var mainHeldUntil: Date?

    private init() {
        let d = UserDefaults.standard
        room = d.data(forKey: "assistant.roomLimit").flatMap { try? JSONDecoder().decode(RoomLimitSettings.self, from: $0) } ?? RoomLimitSettings()
        settings = d.data(forKey: "assistant.settings").flatMap { try? JSONDecoder().decode(AutoMixSettings.self, from: $0) } ?? AutoMixSettings()
        channels = d.data(forKey: "assistant.channels").flatMap { try? JSONDecoder().decode([Int: AssistantChannel].self, from: $0) } ?? [:]
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(settings), forKey: "assistant.settings")
        d.set(try? JSONEncoder().encode(channels), forKey: "assistant.channels")
        d.set(try? JSONEncoder().encode(room), forKey: "assistant.roomLimit")
    }

    /// The role a channel probably has, from its name on the console.
    static func guessRole(_ name: String, named: Bool) -> AutoMixRole {
        // Unnamed channels mix as instruments: one with no signal still isn't moved, so unused inputs stay put.
        guard named else { return .instrument }
        let n = name.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if has(["click", "cue", "talkback", "tb ", "tb", "guide", "count"]) { return .ignore }
        if has(["pastor", "preach", "speak", "sermon", "host", "announce", "podium", "pulpit", "lav", "headset", "mc"]) { return .speech }
        if has(["lead", "ld ", "wl", "worship leader"]) { return .leadVocal }
        if has(["vox", "voc", "bgv", "choir", "sing", "harm"]) { return .vocal }
        return .instrument
    }

    func role(_ input: Int) -> AutoMixRole { channels[input]?.role ?? .ignore }

    /// A console channel's name: from the console when connected, else as last seen (planning devices often aren't).
    func channelName(_ channel: Int) -> String? {
        let s = StripID(.channel, channel), n = store.name(s)
        if n != s.label { return n }
        return (UserDefaults.standard.dictionary(forKey: "assistant.channelNames") as? [String: String])?[String(channel)]
    }

    /// The singers' console channels for choosing a song's leader: the vocal channels set up here (the usual lead
    /// first), or every channel when this device hasn't set up the assistant.
    func singerChannels() -> [(channel: Int, name: String, usualLead: Bool)] {
        let vocal = channels.values.filter { $0.role == .leadVocal || $0.role == .vocal }
            .sorted { ($0.role == .leadVocal ? 0 : 1, $0.channel) < ($1.role == .leadVocal ? 0 : 1, $1.channel) }
        if !vocal.isEmpty {
            return vocal.map { ($0.channel, channelName($0.channel) ?? "Channel \($0.channel)", $0.role == .leadVocal) }
        }
        return (1...32).map { ($0, channelName($0) ?? "Channel \($0)", false) }
    }

    func strip(_ input: Int) -> StripID { StripID(.channel, channels[input]?.channel ?? input) }

    /// Fills in roles for USB channels not set up yet, from the console's channel names.
    func guessMissingRoles() {
        guard let m = store.active else { return }
        let count = min(channelCount, m.family.count(.channel))
        guard count > 0 else { return }
        var c = channels
        // Before 1.6.3, unnamed channels were guessed as "Leave alone"; guess those again once.
        let loaded = store.addresses.map { store.float($0.fader(StripID(.channel, 1))) != nil } ?? false
        if loaded, !UserDefaults.standard.bool(forKey: "assistant.unnamedRoles2") {
            UserDefaults.standard.set(true, forKey: "assistant.unnamedRoles2")
            for (i, cfg) in c where cfg.role == .ignore && i <= count && store.name(StripID(.channel, i)) == StripID(.channel, i).label {
                c[i]?.role = .instrument
            }
        }
        var names = UserDefaults.standard.dictionary(forKey: "assistant.channelNames") as? [String: String] ?? [:]
        for i in 1...count {
            let s = StripID(.channel, i), n = store.name(s)
            if n != s.label { names[String(i)] = n }
        }
        UserDefaults.standard.set(names, forKey: "assistant.channelNames")
        for i in 1...count where c[i] == nil {
            let s = StripID(.channel, i)
            let name = store.name(s)
            c[i] = AssistantChannel(role: Self.guessRole(name, named: name != s.label), channel: i)
        }
        if c != channels { channels = c }
    }

    #if DEBUG
    /// -assistantSelfTest (with -mixerHost and -assistantTestSignal): runs 45 s against the stand-in console and
    /// writes what it saw to assistant-selftest.txt in Documents.
    func selfTest() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-mixerHost"), i + 1 < args.count,
              let m = store.mixers.first(where: { $0.host == args[i + 1] }) else { return }
        store.select(m.id)
        channels = [1: .init(role: .leadVocal, channel: 1), 2: .init(role: .vocal, channel: 2), 3: .init(role: .instrument, channel: 3),
                    4: .init(role: .instrument, channel: 4), 5: .init(role: .instrument, channel: 5), 6: .init(role: .instrument, channel: 6),
                    7: .init(role: .instrument, channel: 7), 8: .init(role: .speech, channel: 8)]
        start()
        var log: [String] = []
        for t in stride(from: 5, through: 45, by: 5) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let rows = (1...8).map { i -> String in
                let l = live[i] ?? .init()
                return String(format: "%d:%@%@ %.1f", i, l.playing ? "on" : "--", l.heldFor > 0 ? "(held)" : "", l.fader ?? -99)
            }
            log.append("t=\(t)s " + rows.joined(separator: "  "))
        }
        stop()
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("assistant-selftest.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    #if DEBUG
    /// -assistantRoomTest (with -mixerHost and -assistantTestSignal): the room limit alone for 70 s against the
    /// stand-in console (room tone loud for 20 s, quiet for 20 s), logging to assistant-roomtest.txt in Documents.
    func roomSelfTest() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-mixerHost"), i + 1 < args.count,
              let m = store.mixers.first(where: { $0.host == args[i + 1] }) else { return }
        store.select(m.id)
        balance = false
        room.enabled = true; room.limit = 92; room.maxCut = 6
        roomSource = .deviceMic
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        start()
        var log: [String] = [problem.map { "problem: \($0)" } ?? "started"]
        for t in stride(from: 5, through: 70, by: 5) {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let main = store.addresses.flatMap { store.float($0.fader(Self.main)) }.flatMap(MixerScale.faderDB)
            log.append(String(format: "t=%ds room %.1f dBA (now %.1f) main %.2f dB cut %.2f %@", t, roomLive?.average ?? -1,
                              roomLive?.fast ?? -1, main ?? -99, roomLive?.cut ?? -1, "\(roomLive?.state ?? .under)"))
        }
        stop()
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("assistant-roomtest.txt")
        try? log.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
    #endif

    // MARK: Running

    func start() {
        problem = nil
        guard store.active != nil else { problem = "Choose the console in the mixer first."; return }
        guard balancing || room.enabled else { problem = "Turn on Balance channels or the room limit."; return }
        var plan = AssistantAudio.Plan()
        plan.usb = balancing
        plan.roomMic = room.enabled && roomSource == .deviceMic
        plan.roomChannel = room.enabled && roomSource == .consoleChannel ? roomChannel - 1 : nil
        #if os(macOS)
        let devices = AssistantAudio.inputDevices()
        plan.device = devices.first { $0.name == deviceName }?.id
        plan.micDevice = devices.first { $0.name == roomMicName }?.id
        #endif
        do {
            try audio.start(plan)
        } catch {
            problem = error.localizedDescription
            return
        }
        sourceName = audio.sourceName
        roomName = audio.roomName
        channelCount = audio.channelCount
        if balancing && channelCount < 2 {
            problem = "\(sourceName) has only \(channelCount) channel. Connect the console's USB, with each USB channel carrying one input."
        } else if let c = plan.roomChannel, c >= channelCount {
            problem = "The room mic is set to USB \(roomChannel), but \(sourceName) has \(channelCount) channels."
        }
        store.panelOpened()
        core = AssistantCore(settings: settings); expected = [:]; silentSince = nil; voiceModes = VoiceModes(); talking = []
        limiter = RoomLimiter(settings: room)
        mainHome = nil; mainExpected = nil; mainCommanded = nil; mainHeldUntil = nil; roomLive = nil
        running = true
        paused = false
        lastTick = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.guessMissingRoles() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        audio.stop()
        if running { store.panelClosed() }
        running = false
        live = [:]
        roomLive = nil
    }

    /// Puts every fader the assistant moved back where you had it.
    func restoreFaders() {
        guard let a = store.addresses else { return }
        for (i, h) in core.home {
            let addr = a.fader(strip(i))
            guard let cur = store.float(addr).flatMap(MixerScale.faderDB), abs(Double(cur) - h) > 0.05 else { continue }
            let p = MixerScale.faderPosition(Float(h))
            store.set(addr, .float(p), force: true)
            expected[i] = p
        }
        // And the main fader, if the room limit pulled it down.
        if let h = mainHome, let cur = store.float(a.fader(Self.main)).flatMap(MixerScale.faderDB), abs(Double(cur) - h) > 0.05 {
            let p = MixerScale.faderPosition(Float(h))
            store.set(a.fader(Self.main), .float(p), force: true)
            mainExpected = p; mainCommanded = h
        }
    }

    static let main = StripID(.main, 1)

    /// The room limit: reads the room mic, and moves the main fader down when the room is over the limit.
    private func limitRoom(_ a: MixerAddresses, now: Date, dt: Double) {
        guard room.enabled, let r = audio.roomLevel() else { if roomLive != nil { roomLive = nil }; return }
        var l = RoomLive(fast: r.fast + calibration, average: r.average + calibration)
        defer { if l != roomLive { roomLive = l } }
        let addr = a.fader(Self.main)
        guard let pos = store.float(addr), let db = MixerScale.faderDB(pos).map(Double.init) else {
            l.note = "Can't read the main fader"; return
        }
        // Someone moved the main fader: leave it, and work from their setting afterwards.
        if let e = mainExpected, abs(pos - e) > 0.003 {
            mainHeldUntil = now.addingTimeInterval(settings.holdAfterTouch)
            mainHome = db; mainCommanded = db
        }
        mainExpected = pos
        if mainHome == nil { mainHome = db; mainCommanded = db }
        guard let home = mainHome else { return }
        l.cut = max(0, home - db)
        if let until = mainHeldUntil, until > now { l.heldFor = Int(until.timeIntervalSince(now).rounded(.up)); return }
        guard r.average > -100 else { l.note = "No sound from \(roomName.isEmpty ? "the room mic" : roomName)"; return }
        limiter.settings = room
        let (move, state) = limiter.step(level: l.average, fader: mainCommanded ?? db, home: home, dt: dt)
        l.state = state
        guard !paused, let m = move else { return }
        mainCommanded = m
        // The console's fader has steps: send once the change is worth a step, or to land exactly on where you set it
        // or on the most it may cut.
        let atEnd = abs(m - home) < 0.001 || abs(m - (home - room.maxCut)) < 0.001
        if abs(m - db) >= 0.1 || (atEnd && abs(m - db) > 0.01) {
            let p = MixerScale.faderPosition(Float(m))
            store.set(addr, .float(p), force: true)
            mainExpected = p
        }
    }

    private func tick() {
        let now = Date()
        let dt = min(0.5, now.timeIntervalSince(lastTick))
        lastTick = now
        guard let a = store.addresses, case .connected = store.status else { return }
        limitRoom(a, now: now, dt: dt)
        guard balancing else { if !live.isEmpty { live = [:] }; return }
        let levels = audio.levels()

        // A dead feed (USB unplugged, console rebooted): stop moving faders.
        if levels.allSatisfy({ $0.momentary < -100 }) {
            if silentSince == nil { silentSince = now }
            if let s = silentSince, now.timeIntervalSince(s) > 5, !paused {
                paused = true
                problem = "No signal from \(sourceName) for 5 seconds; paused."
            }
        } else { silentSince = nil }

        var inputs: [Int: AssistantCore.Input] = [:]
        // A song led by someone else: their channel leads, and the usual lead sings backing.
        let lead = leadForCurrentSong?()
        let leading = lead.flatMap { l in channels.first { $0.value.channel == l && $0.value.role != .ignore }?.key }
        if leading != songLead { songLead = leading }
        // Someone talking into a vocal mic (the leader between songs, announcements, a communion talk): it mixes as
        // speaking while they talk, with the music under them.
        let vocalMics = Set(channels.filter { $0.value.role == .vocal || $0.value.role == .leadVocal }.keys).union(leading.map { [$0] } ?? [])
        audio.voices?.listen(to: Set(vocalMics.map { $0 - 1 }))
        for (c, rs) in audio.voices?.take() ?? [:] { for r in rs { voiceModes.add(r, for: c + 1) } }
        let nowTalking = voiceModes.talking.intersection(vocalMics)
        if nowTalking != talking { talking = nowTalking }
        // A moment in the set (Communion, Announcements…) names the mics used for speaking: they mix as speaking.
        let speakingChannels = Set(speakersNow?() ?? [])
        let speaking = Set(channels.filter { speakingChannels.contains($0.value.channel) && $0.value.role != .ignore }.keys)
        if speaking != momentSpeakers { momentSpeakers = speaking }
        for (idx, level) in levels.enumerated() {
            let i = idx + 1
            // The room mic on the console is measured, never mixed.
            let isRoomMic = room.enabled && roomSource == .consoleChannel && i == roomChannel
            let cfg = isRoomMic ? nil : channels[i]
            guard let pos = store.float(a.fader(strip(i))) else {
                inputs[i] = .init(role: cfg?.role, momentary: level.momentary, shortTerm: level.shortTerm,
                                  noiseFloor: level.noiseFloor, fader: nil, faderKnown: false)
                continue
            }
            // Someone moved it (here or on the console): the core leaves it, and works from their setting afterwards.
            let touched = expected[i].map { abs(pos - $0) > 0.003 } ?? false
            expected[i] = pos
            var role = cfg?.role
            if let leading {
                if i == leading { role = .leadVocal } else if role == .leadVocal { role = .vocal }
            }
            role = voiceModes.role(role, channel: i)
            if speaking.contains(i) { role = .speech }
            inputs[i] = .init(role: role, offset: cfg?.offset ?? 0, momentary: level.momentary, shortTerm: level.shortTerm,
                              noiseFloor: level.noiseFloor, fader: MixerScale.faderDB(pos).map(Double.init),
                              muted: store.isMuted(strip(i)) ?? false, touched: touched, isRoomMic: isRoomMic)
        }
        core.settings = settings
        let out = core.tick(now: now.timeIntervalSinceReferenceDate, dt: dt, inputs: inputs, paused: paused)
        for (i, f) in out.moves {
            let p = MixerScale.faderPosition(Float(f))
            store.set(a.fader(strip(i)), .float(p), force: true)
            expected[i] = p
        }
        var newLive: [Int: Live] = [:]
        for (i, c) in out.states {
            newLive[i] = Live(momentary: c.momentary, playing: c.playing, target: c.target, fader: c.fader, moved: c.moved,
                              heldFor: c.heldFor, reason: c.reason)
        }
        if newLive != live { live = newLive }
    }
}

/// The assistant's live readouts (see `StreamAssistant.readouts`).
@MainActor
final class AssistantReadouts: ObservableObject {
    @Published var live: [Int: StreamAssistant.Live] = [:]
    @Published var room: StreamAssistant.RoomLive?
}

