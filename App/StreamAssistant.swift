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

/// Reads the USB channels and keeps a loudness meter per channel (audio thread → snapshot on the main thread).
final class AssistantAudio: @unchecked Sendable {
    struct Level { var momentary: Double; var shortTerm: Double; var noiseFloor: Double; var peak: Double }

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var meters: [LoudnessMeter] = []
    private var testTimer: DispatchSourceTimer?

    private(set) var channelCount = 0
    private(set) var sourceName = ""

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
    #endif

    /// Starts listening. On the Mac, `device` picks the input (nil = the system input).
    func start(device: UInt32? = nil) throws {
        stop()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-assistantTestSignal") { startTestSignal(); return }
        #endif
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        // Record only: nothing this iPad plays can leak into the console's USB returns.
        try s.setCategory(.record, mode: .measurement)
        try s.setActive(true)
        if s.maximumInputNumberOfChannels > 1 { try? s.setPreferredInputNumberOfChannels(s.maximumInputNumberOfChannels) }
        sourceName = s.currentRoute.inputs.first?.portName ?? "Audio input"
        #else
        if let device, let unit = engine.inputNode.audioUnit {
            var d = AudioDeviceID(device)
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        sourceName = Self.inputDevices().first { $0.id == device }?.name ?? "System input"
        #endif
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw AssistantError.noInput }
        channelCount = Int(format.channelCount)
        lock.lock(); meters = (0..<channelCount).map { _ in LoudnessMeter(sampleRate: format.sampleRate) }; lock.unlock()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self, let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength), chans = min(Int(buffer.format.channelCount), self.channelCount)
            self.lock.lock()
            for c in 0..<chans { _ = self.meters[c].process(UnsafeBufferPointer(start: data[c], count: n)) }
            self.lock.unlock()
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        testTimer?.cancel(); testTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        #if os(iOS)
        if channelCount > 0 { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
        channelCount = 0
    }

    func levels() -> [Level] {
        lock.lock(); defer { lock.unlock() }
        return meters.map { Level(momentary: $0.momentary, shortTerm: $0.shortTerm, noiseFloor: $0.noiseFloor, peak: $0.peak) }
    }

    #if DEBUG
    /// -assistantTestSignal: eight made-up channels instead of a USB feed (lead vocal quiet, a loud guitar,
    /// a speaker who talks every 20 s, an unused input) for testing against the stand-in console.
    private func startTestSignal() {
        let rate = 48000.0
        channelCount = 8
        sourceName = "Test signal (8 channels)"
        lock.lock(); meters = (0..<8).map { _ in LoudnessMeter(sampleRate: rate) }; lock.unlock()
        let levels: [Double] = [-34, -30, -18, -24, -26, -28, -99, -30]     // dBFS per channel
        var t = 0.0
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: 0.1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let n = Int(rate / 10)
            let talking = Int(t / 10) % 2 == 1                              // channel 8 talks every other 10 s
            self.lock.lock()
            for c in 0..<8 {
                var db = levels[c]
                if c == 7 && !talking { db = -99 }
                let a = db <= -99 ? 0.00001 : pow(10, db / 20)
                let hz = 220.0 * Double(c + 1)
                let block = (0..<n).map { i in Float(a * sin(2 * .pi * hz * (t + Double(i) / rate))) }
                block.withUnsafeBufferPointer { _ = self.meters[c].process($0) }
            }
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
    }

    @Published private(set) var running = false
    @Published var paused = false
    @Published private(set) var sourceName = ""
    @Published private(set) var channelCount = 0
    @Published var problem: String?
    @Published var settings: AutoMixSettings { didSet { save() } }
    @Published var channels: [Int: AssistantChannel] { didSet { save() } }
    @Published private(set) var live: [Int: Live] = [:]
    #if os(macOS)
    /// The Mac's input to listen to, by name (device ids change between restarts); nil = system input.
    @Published var deviceName: String? = UserDefaults.standard.string(forKey: "assistant.device") {
        didSet { UserDefaults.standard.set(deviceName, forKey: "assistant.device") }
    }
    #endif

    private let audio = AssistantAudio()
    private let store = MixerStore.shared
    private var timer: Timer?
    private var lastTick = Date()
    private var moving: Set<Int> = []
    private var home: [Int: Double] = [:]
    /// The fader position we last set or saw (to notice someone else moving it).
    private var expected: [Int: Float] = [:]
    private var heldUntil: [Int: Date] = [:]
    private var silentSince: Date?
    private var lastSignal: [Int: Date] = [:]

    private init() {
        let d = UserDefaults.standard
        settings = d.data(forKey: "assistant.settings").flatMap { try? JSONDecoder().decode(AutoMixSettings.self, from: $0) } ?? AutoMixSettings()
        channels = d.data(forKey: "assistant.channels").flatMap { try? JSONDecoder().decode([Int: AssistantChannel].self, from: $0) } ?? [:]
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(settings), forKey: "assistant.settings")
        d.set(try? JSONEncoder().encode(channels), forKey: "assistant.channels")
    }

    /// The role a channel probably has, from its name on the console.
    static func guessRole(_ name: String, named: Bool) -> AutoMixRole {
        guard named else { return .ignore }
        let n = name.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if has(["click", "cue", "talkback", "tb ", "tb", "guide", "count"]) { return .ignore }
        if has(["pastor", "preach", "speak", "sermon", "host", "announce", "podium", "pulpit", "lav", "headset", "mc"]) { return .speech }
        if has(["lead", "ld ", "wl", "worship leader"]) { return .leadVocal }
        if has(["vox", "voc", "bgv", "choir", "sing", "harm"]) { return .vocal }
        return .instrument
    }

    func role(_ input: Int) -> AutoMixRole { channels[input]?.role ?? .ignore }

    func strip(_ input: Int) -> StripID { StripID(.channel, channels[input]?.channel ?? input) }

    /// Fills in roles for USB channels not set up yet, from the console's channel names.
    func guessMissingRoles() {
        guard let m = store.active else { return }
        let count = min(channelCount, m.family.count(.channel))
        guard count > 0 else { return }
        var c = channels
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

    // MARK: Running

    func start() {
        problem = nil
        guard store.active != nil else { problem = "Choose the livestream console in the mixer first."; return }
        do {
            #if os(macOS)
            try audio.start(device: AssistantAudio.inputDevices().first { $0.name == deviceName }?.id)
            #else
            try audio.start()
            #endif
        } catch {
            problem = error.localizedDescription
            return
        }
        sourceName = audio.sourceName
        channelCount = audio.channelCount
        if channelCount < 2 {
            problem = "\(sourceName) has only \(channelCount) channel. Connect the console's USB, with each USB channel carrying one input."
        }
        store.panelOpened()
        home = [:]; expected = [:]; heldUntil = [:]; moving = []; silentSince = nil; lastSignal = [:]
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
    }

    /// Puts every fader the assistant moved back where you had it.
    func restoreFaders() {
        guard let a = store.addresses else { return }
        for (i, h) in home {
            let addr = a.fader(strip(i))
            guard let cur = store.float(addr).flatMap(MixerScale.faderDB), abs(Double(cur) - h) > 0.05 else { continue }
            let p = MixerScale.faderPosition(Float(h))
            store.set(addr, .float(p), force: true)
            expected[i] = p
        }
    }

    private func tick() {
        let now = Date()
        let dt = min(0.5, now.timeIntervalSince(lastTick))
        lastTick = now
        guard let a = store.addresses, case .connected = store.status else { return }
        let levels = audio.levels()

        // A dead feed (USB unplugged, console rebooted): stop moving faders.
        if levels.allSatisfy({ $0.momentary < -100 }) {
            if silentSince == nil { silentSince = now }
            if let s = silentSince, now.timeIntervalSince(s) > 5, !paused {
                paused = true
                problem = "No signal from \(sourceName) for 5 seconds; paused."
            }
        } else { silentSince = nil }

        var inputs: [Int: AutoMixChannel] = [:]
        var newLive: [Int: Live] = [:]
        for (idx, level) in levels.enumerated() {
            let i = idx + 1
            let cfg = channels[i]
            let addr = a.fader(strip(i))
            var l = Live(momentary: level.momentary)
            guard let pos = store.float(addr) else { newLive[i] = l; continue }
            let db = MixerScale.faderDB(pos).map(Double.init)
            l.fader = db
            // Someone moved it (here or on the console): leave it, and work from their setting afterwards.
            if let e = expected[i], abs(pos - e) > 0.003 {
                heldUntil[i] = now.addingTimeInterval(settings.holdAfterTouch)
                if let db { home[i] = db }
                moving.remove(i)
            }
            expected[i] = pos
            if home[i] == nil, let db { home[i] = db }
            if let until = heldUntil[i], until > now { l.heldFor = Int(until.timeIntervalSince(now).rounded(.up)) }
            if let db, let h = home[i] { l.moved = db - h }
            // A fader pulled all the way down stays down.
            if let role = cfg?.role, role != .ignore, let db, db > -60, let h = home[i] {
                var c = AutoMixChannel(role: role, offset: cfg?.offset ?? 0, momentary: level.momentary, shortTerm: level.shortTerm,
                                       noiseFloor: level.noiseFloor, muted: store.isMuted(strip(i)) ?? false, fader: db, home: h)
                if AutoMix.hasSignal(c, settings) { lastSignal[i] = now }
                c.quietFor = lastSignal[i].map { now.timeIntervalSince($0) } ?? .infinity
                inputs[i] = c
            }
            newLive[i] = l
        }

        let d = AutoMix.step(inputs, settings: settings, dt: dt, moving: moving)
        moving = d.moving
        for i in d.playing { newLive[i]?.playing = true }
        for (i, t) in d.targets { newLive[i]?.target = t }
        if !paused {
            for (i, f) in d.moves where (heldUntil[i] ?? .distantPast) <= now {
                let p = MixerScale.faderPosition(Float(f))
                store.set(a.fader(strip(i)), .float(p), force: true)
                expected[i] = p
            }
        }
        if newLive != live { live = newLive }
    }
}
