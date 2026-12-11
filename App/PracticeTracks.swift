import ChordProKit
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
// MLX runs on Apple silicon only, so Intel Macs get the player without splitting.
#if canImport(DemucsMLX) && arch(arm64)
import DemucsMLX
import MLX
#endif

// MARK: - Files

/// A song's practice recording (kept in the library, next to the charts), the tracks split from it
/// (kept on this device only: they can be split again from the recording), and its labelled parts
/// (files added or recorded for the song, such as alto and tenor guides, kept in the library too).
enum PracticeFiles {
    static let audioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]

    static func folder(base: URL) -> URL { base.appendingPathComponent("Recordings", isDirectory: true) }

    private static func key(_ songID: String) -> String { (songID as NSString).deletingPathExtension }

    /// The recording attached to this song, if any (named after the song's file; the song's parts folder has the
    /// same name, so folders are skipped).
    static func recording(for songID: String, base: URL) -> URL? {
        let dir = folder(base: base)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == key(songID) && !isFolder($0) }
    }

    private static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Copies `source` in as this song's recording, replacing any earlier one.
    static func attach(_ source: URL, to songID: String, base: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dir = folder(base: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let old = recording(for: songID, base: base) { try? FileManager.default.removeItem(at: old) }
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
        let target = dir.appendingPathComponent(key(songID)).appendingPathExtension(ext)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    static func remove(for songID: String, base: URL) {
        guard let url = recording(for: songID, base: base) else { return }
        try? FileManager.default.removeItem(at: stemsRoot(for: url))
        try? FileManager.default.removeItem(at: url)
    }

    // Parts

    private static let partExtensions: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac", "flac", "mp4"]

    /// `Recordings/<song>/`: one audio file per part, named by its label.
    static func partsFolder(for songID: String, base: URL) -> URL {
        folder(base: base).appendingPathComponent(key(songID), isDirectory: true)
    }

    /// The song's parts, voices in choir order (soprano to bass) and then everything else by name.
    static func parts(for songID: String, base: URL) -> [URL] {
        let dir = partsFolder(for: songID, base: base)
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && partExtensions.contains($0.pathExtension.lowercased()) }
            .sorted {
                let a = PartName.order(label($0)), b = PartName.order(label($1))
                return a != b ? a < b : label($0).localizedStandardCompare(label($1)) == .orderedAscending
            }
    }

    static func label(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// A label that works as a file name.
    static func cleanLabel(_ label: String) -> String {
        var s = label.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(60)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Part" : s
    }

    /// `<label>.<ext>` in `dir`, or "<label> 2" and so on if that's taken by another file.
    private static func freeURL(in dir: URL, label: String, ext: String, keeping current: URL? = nil) -> URL {
        var n = 1
        while true {
            let name = n == 1 ? label : "\(label) \(n)"
            let url = dir.appendingPathComponent(name).appendingPathExtension(ext)
            if url.standardizedFileURL == current?.standardizedFileURL || !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    /// Adds `source` as a part with `label` (moved if it's a take just recorded, copied otherwise).
    @discardableResult
    static func addPart(_ source: URL, label: String, to songID: String, base: URL, move: Bool = false) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dir = partsFolder(for: songID, base: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
        let target = freeURL(in: dir, label: cleanLabel(label), ext: ext)
        if move { try FileManager.default.moveItem(at: source, to: target) } else { try FileManager.default.copyItem(at: source, to: target) }
        return target
    }

    @discardableResult
    static func renamePart(_ url: URL, to label: String) throws -> URL {
        let target = freeURL(in: url.deletingLastPathComponent(), label: cleanLabel(label), ext: url.pathExtension, keeping: url)
        if target.standardizedFileURL != url.standardizedFileURL { try FileManager.default.moveItem(at: url, to: target) }
        return target
    }

    static func removePart(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// Where the split tracks for this exact recording live (a new recording gets a new folder).
    static func stemsRoot(for recording: URL) -> URL {
        let size = (try? recording.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let name = recording.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "/", with: "-")
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts/Stems/\(name)-\(size)", isDirectory: true)
    }

    static func stemsFolder(for recording: URL, sixStems: Bool) -> URL {
        stemsRoot(for: recording).appendingPathComponent(sixStems ? "6" : "4", isDirectory: true)
    }

    /// Split tracks already made for this recording, in a sensible listening order.
    static func stems(for recording: URL, sixStems: Bool) -> [URL] {
        let dir = stemsFolder(for: recording, sixStems: sixStems)
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
        let need = sixStems ? 6 : 4
        guard files.count == need else { return [] }
        return files.sorted { StemName.order($0) < StemName.order($1) }
    }

    /// The split models are downloaded once per device and kept out of the synced library.
    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StageCharts/Models", isDirectory: true)
    }
}

enum StemName {
    private static let names = ["vocals", "drums", "bass", "guitar", "piano", "other", "recording"]
    static func order(_ url: URL) -> Int { names.firstIndex(of: url.deletingPathExtension().lastPathComponent) ?? 99 }
    static func isDrums(_ url: URL) -> Bool { url.deletingPathExtension().lastPathComponent == "drums" }
    static func title(_ url: URL) -> String {
        switch url.deletingPathExtension().lastPathComponent {
        case "vocals": return "Vocals"
        case "drums": return "Drums"
        case "bass": return "Bass"
        case "guitar": return "Guitar"
        case "piano": return "Keys"
        case "other": return "Everything else"
        default: return "Full recording"
        }
    }
    static func icon(_ url: URL) -> String {
        switch url.deletingPathExtension().lastPathComponent {
        case "vocals": return "music.mic"
        case "drums": return "metronome"
        case "bass": return "speaker.wave.2"
        case "guitar": return "guitars"
        case "piano": return "pianokeys"
        case "other": return "ellipsis.circle"
        default: return "waveform"
        }
    }
}

/// Labels offered for parts, and their order in the mix.
enum PartName {
    static let suggestions = ["Lead", "Soprano", "Alto", "Tenor", "Baritone", "Bass", "Harmony", "Guide"]
    private static let voices = ["lead", "melody", "soprano", "high", "alto", "harmony", "tenor", "baritone", "bass", "low"]

    static func order(_ label: String) -> Int {
        let l = label.lowercased()
        return voices.firstIndex { l.hasPrefix($0) } ?? 99
    }

    static func icon(_ label: String) -> String { order(label) < 99 ? "music.mic" : "waveform.badge.mic" }
}

// MARK: - Splitting

/// Splits a recording into tracks on this device (Demucs). Nothing is uploaded.
@MainActor
final class StemSplitter: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case splitting(Double)
        case saving
        case done(seconds: Double)
        case failed(String)
    }
    @Published private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?

    var busy: Bool {
        switch phase {
        case .downloading, .splitting, .saving: return true
        default: return false
        }
    }

    /// Splitting needs MLX (Apple silicon Mac, or an iPhone/iPad from the last few years).
    static var available: Bool {
        #if canImport(DemucsMLX) && arch(arm64) && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    func split(_ recording: URL, sixStems: Bool, done: @escaping () -> Void) {
        #if canImport(DemucsMLX) && arch(arm64)
        guard !busy else { return }
        phase = .downloading(0)
        let out = PracticeFiles.stemsFolder(for: recording, sixStems: sixStems)
        let models = PracticeFiles.modelsFolder
        task = Task {
            do {
                let start = Date()
                var options = SeparationOptions()
                // One chunk at a time, uncompiled: the larger defaults hit GPU timeouts on a busy M2 Pro.
                options.batchSize = 1
                options.compilation = .eager
                // MLX keeps freed GPU buffers for reuse, which pushed a 5-minute song past 7 GB and got
                // StageCharts closed on iPad at the end of a split. A small cache keeps it to what's in use.
                Memory.cacheLimit = 256 << 20
                // MLX quits the app on GPU errors (e.g. a timeout on a busy machine) unless they're caught here.
                let separator = try await withError { try await Separator.load(
                    model: sixStems ? .htdemucs6s : .htdemucs, cacheDirectory: models, options: options
                ) { p in
                    let f = p.fractionCompleted
                    Task { @MainActor [weak self] in self?.phase = .downloading(f) }
                } }
                self.phase = .splitting(0)
                let rate = separator.sampleRate
                // The decoded PCM goes straight into MLX and isn't kept (the samples-array entry point also
                // reserves a full-size copy of the output, which isn't needed when writing one stem at a time).
                let mix = try await Task.detached(priority: .userInitiated) {
                    let input = try StemAudio.read(recording, sampleRate: rate)
                    return MLXArray(input.samples, [input.channels, input.samples.count / input.channels])
                }.value
                let result = try await withError { try await separator.separate(mix) { p in
                    let f = p.fractionCompleted
                    Task { @MainActor [weak self] in
                        if case .splitting = self?.phase { self?.phase = .splitting(f) }
                    }
                } }
                self.phase = .saving
                Memory.clearCache()
                try? FileManager.default.removeItem(at: out)
                let channels = separator.audioChannels
                try await Task.detached(priority: .userInitiated) {
                    try StemAudio.write(result, channels: channels, to: out)
                }.value
                Memory.clearCache()
                self.phase = .done(seconds: Date().timeIntervalSince(start))
                done()
            } catch is CancellationError {
                self.phase = .idle
            } catch MLXError.caught(let message) {
                self.phase = .failed(message.localizedCaseInsensitiveContains("timeout")
                    ? "The graphics chip was too busy and splitting stopped. Close other apps and try again."
                    : "Splitting stopped: \(message)")
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
        #else
        phase = .failed("Splitting isn't in this build.")
        #endif
    }

    func cancel() { task?.cancel() }
}

#if canImport(DemucsMLX) && arch(arm64)
/// Audio in and out of the splitter, with AVFoundation only (the package's own audio module doesn't build for Intel).
enum StemAudio {
    struct Input: Sendable { let samples: [Float]; let channels: Int }

    /// Decodes `url` to channels-first Float32 PCM at `sampleRate`.
    static func read(_ url: URL, sampleRate: Int) throws -> Input {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let inFormat = file.processingFormat
        let channels = Int(inFormat.channelCount)
        let chunk: AVAudioFrameCount = 65_536
        let ratio = Double(sampleRate) / inFormat.sampleRate
        guard file.length > 1, channels > 0,
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                            channels: inFormat.channelCount, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(chunk) * ratio) + 4_096)
        else { throw CocoaError(.fileReadCorruptFile) }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        var planes = [[Float]](repeating: [], count: channels)
        let expected = Int(Double(file.length) * ratio) + 4_096
        for c in 0..<channels { planes[c].reserveCapacity(expected) }
        var finished = false
        while true {
            try Task.checkCancellation()
            outBuffer.frameLength = 0
            var problem: NSError?
            let status = converter.convert(to: outBuffer, error: &problem) { _, state in
                if !finished {
                    inBuffer.frameLength = 0
                    try? file.read(into: inBuffer, frameCount: chunk)
                    if inBuffer.frameLength > 0 { state.pointee = .haveData; return inBuffer }
                    finished = true
                }
                state.pointee = .endOfStream
                return nil
            }
            if let problem { throw problem }
            let n = Int(outBuffer.frameLength)
            for c in 0..<channels {
                planes[c].append(contentsOf: UnsafeBufferPointer(start: outBuffer.floatChannelData![c], count: n))
            }
            if status == .endOfStream || status == .error || (n == 0 && finished) { break }
        }
        return Input(samples: Array(planes.joined()), channels: channels)
    }

    /// Writes each stem as `<name>.m4a` (AAC, 192 kbps) into `directory`, copying one stem at a time off the GPU
    /// so only that stem's PCM is in memory.
    static func write(_ result: SeparationResult, channels: Int, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = result.sources
        guard !names.isEmpty, channels > 0, result.audio.ndim == 3, result.audio.dim(1) == channels,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(result.sampleRate),
                                         channels: AVAudioChannelCount(channels))
        else { throw CocoaError(.fileWriteUnknown) }
        let frames = result.audio.dim(2)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(result.sampleRate),
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: 192_000,
        ]
        let chunk = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))
        else { throw CocoaError(.fileWriteUnknown) }
        for (s, name) in names.enumerated() {
            guard !name.contains("/"), !name.hasPrefix(".") else { continue }
            try Task.checkCancellation()
            let pcm = try withError { result.audio[s].asType(.float32).asArray(Float.self) }   // [channel, sample]
            Memory.clearCache()
            let file = try AVAudioFile(forWriting: directory.appendingPathComponent(name + ".m4a"),
                                       settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try pcm.withUnsafeBufferPointer { all in
                var start = 0
                while start < frames {
                    let n = min(chunk, frames - start)
                    for c in 0..<channels {
                        buffer.floatChannelData![c].update(from: all.baseAddress! + c * frames + start, count: n)
                    }
                    buffer.frameLength = AVAudioFrameCount(n)
                    try file.write(from: buffer)
                    start += n
                }
            }
        }
    }
}
#endif

// MARK: - Player

/// Plays a song's tracks together, each with its own volume, mute and solo; slows down without changing pitch;
/// records a new part from the microphone in time with what's playing.
@MainActor
final class StemPlayer: ObservableObject {
    struct Source {
        let url: URL
        let title: String
        let icon: String
        var isPart = false
        /// Semitones above the recording's key that this track is in (a part recorded or bought in another key);
        /// nil = never shifted (the click).
        var keyOffset: Int? = 0
    }

    struct Track: Identifiable {
        let url: URL
        let title: String
        let icon: String
        let isPart: Bool
        let keyOffset: Int?
        let file: AVAudioFile
        let node = AVAudioPlayerNode()
        var id: URL { url }
        var volume: Float = 1
        var muted = false
        var solo = false
        var sampleRate: Double { file.processingFormat.sampleRate }
        var seconds: Double { Double(file.length) / sampleRate }
    }

    enum RecordingProblem: LocalizedError {
        case noMicrophone, notAllowed
        var errorDescription: String? {
            switch self {
            case .noMicrophone: return "No microphone is available."
            case .notAllowed: return "StageCharts isn't allowed to use the microphone. Turn it on in Settings › Privacy › Microphone."
            }
        }
    }

    @Published var tracks: [Track] = []
    @Published private(set) var playing = false
    /// The playhead (seconds). It moves ten times a second, so it lives in its own object that only the time and slider
    /// watch: the rest of Practice (its part menus and pickers) isn't redrawn while playing.
    let clock = PlayheadClock()
    private(set) var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published private(set) var duration: Double = 0
    @Published var rate: Float = 1 { didSet { applyRateAndKey() } }
    /// How far the recording is shifted; each track is shifted to the same key from its own.
    @Published var semitones: Int = 0 { didSet { applyRateAndKey() } }
    private var beforeRecording: (Float, Int)?
    @Published private(set) var problem: String?
    /// When the current take started, while recording.
    @Published private(set) var recordingSince: Date?

    private let engine = AVAudioEngine()
    /// Tracks in the same key share a mixer and a time-pitch unit (it has only one input): the recording and its
    /// split tracks, each part recorded in another key, and the click (never shifted).
    private struct Group { let mix = AVAudioMixerNode(); let pitch = AVAudioUnitTimePitch() }
    private var groups: [Int: Group] = [:]
    private static let unshifted = Int.min
    private var startPosition: Double = 0
    private var ticker: Timer?
    private var mic: AVAudioEngine?
    private var take: TakeWriter?

    init() {}

    /// The shift for tracks `offset` semitones above the recording, the short way round.
    private func shift(for offset: Int) -> Int {
        guard offset != Self.unshifted else { return 0 }
        let d = ((semitones - offset) % 12 + 12) % 12
        return d > 6 ? d - 12 : d
    }

    /// Speed for every group, each group's key shift; a group at normal speed and its own key is skipped (no
    /// processing, and no extra delay for recording).
    private func applyRateAndKey() {
        for (offset, g) in groups {
            g.pitch.rate = rate
            let k = shift(for: offset)
            g.pitch.pitch = Float(k * 100)
            g.pitch.bypass = rate == 1 && k == 0
        }
    }

    /// The processing delay the time-pitch adds to what you hear (only when shifting): taken off a take.
    private var shiftLatency: Double {
        let main = groups[0].map { $0.pitch.bypass ? 0 : $0.pitch.latency }
        return main ?? groups.values.map { $0.pitch.bypass ? 0 : $0.pitch.latency }.max() ?? 0
    }

    /// Loads `sources`, keeping each track's volume, mute and solo if it was already loaded.
    func load(_ sources: [Source]) {
        let previous = Dictionary(tracks.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        stop()
        for t in tracks { engine.detach(t.node) }
        for g in groups.values { engine.detach(g.mix); engine.detach(g.pitch) }
        groups = [:]
        tracks = []
        problem = nil
        for source in sources {
            do {
                let file = try AVAudioFile(forReading: source.url)
                var t = Track(url: source.url, title: source.title, icon: source.icon, isPart: source.isPart,
                              keyOffset: source.keyOffset, file: file)
                if let old = previous[source.url] { t.volume = old.volume; t.muted = old.muted; t.solo = old.solo }
                let key = source.keyOffset ?? Self.unshifted
                let g = groups[key] ?? {
                    let g = Group()
                    engine.attach(g.mix)
                    engine.attach(g.pitch)
                    engine.connect(g.mix, to: g.pitch, format: nil)
                    engine.connect(g.pitch, to: engine.mainMixerNode, format: nil)
                    groups[key] = g
                    return g
                }()
                engine.attach(t.node)
                engine.connect(t.node, to: g.mix, fromBus: 0, toBus: g.mix.nextAvailableInputBus, format: file.processingFormat)
                tracks.append(t)
            } catch {
                problem = "Couldn't open “\(source.title)”: \(error.localizedDescription)"
            }
        }
        applyRateAndKey()
        duration = tracks.map(\.seconds).max() ?? 0
        position = min(position, duration)
        applyVolumes()
    }

    func toggle() { if playing { pause() } else { play() } }

    /// Starts every track from `position`. Returns the host time (seconds) at which that position is played.
    @discardableResult
    func play() -> Double? {
        guard !tracks.isEmpty else { return nil }
        #if os(iOS)
        if recordingSince == nil {
            let s = AVAudioSession.sharedInstance()
            try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? s.setActive(true)
        }
        #endif
        if !engine.isRunning {
            do { try engine.start() } catch { problem = "Couldn't start audio: \(error.localizedDescription)"; return nil }
        }
        if position >= duration - 0.05 && recordingSince == nil { position = 0 }
        startPosition = position
        for t in tracks {
            let first = AVAudioFramePosition(position * t.sampleRate)
            let remaining = t.file.length - first
            guard remaining > 0 else { continue }
            t.node.scheduleSegment(t.file, startingFrame: first, frameCount: AVAudioFrameCount(remaining), at: nil)
        }
        // Start every track on the same render cycle so they stay locked together.
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.1)
        let start = AVAudioTime(hostTime: host)
        for t in tracks { t.node.play(at: start) }
        playing = true
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        return AVAudioTime.seconds(forHostTime: host)
    }

    func pause() {
        guard playing else { return }
        tick()
        halt()
    }

    /// Stops the tracks where they are (the playhead stays put).
    private func halt() {
        guard playing else { return }
        playing = false
        for t in tracks { t.node.stop() }
        ticker?.invalidate()
    }

    func stop() {
        if recordingSince != nil { _ = finishRecording() }
        for t in tracks { t.node.stop() }
        playing = false
        ticker?.invalidate()
        if engine.isRunning { engine.stop() }
    }

    func seek(to seconds: Double) {
        guard recordingSince == nil else { return }
        let wasPlaying = playing
        if playing { for t in tracks { t.node.stop() }; playing = false }
        position = min(max(0, seconds), duration)
        if wasPlaying { play() }
    }

    func skip(_ delta: Double) { seek(to: position + delta) }

    private func tick() {
        if let since = recordingSince, tracks.isEmpty {     // recording with nothing playing: the clock is the take
            position = Date().timeIntervalSince(since)
            return
        }
        guard playing, let node = tracks.first?.node,
              let nodeTime = node.lastRenderTime, let t = node.playerTime(forNodeTime: nodeTime) else { return }
        position = startPosition + Double(max(0, t.sampleTime)) / t.sampleRate
        // The end: stop here, not through pause() (which ticks, which would stop again, and so on).
        if recordingSince == nil, position >= duration - 0.02 { halt(); position = duration }
    }

    // Recording

    /// Asks for the microphone if needed, then records from the playhead while the other tracks play.
    func startRecording() async throws {
        guard recordingSince == nil else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw RecordingProblem.notAllowed }
        pause()
        beforeRecording = (rate, semitones)
        rate = 1                // the take has to line up with the song as recorded (the key can stay as chosen)
        #if os(iOS)
        if engine.isRunning { engine.stop() }
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try s.setActive(true)
        #endif
        let mic = AVAudioEngine()
        let input = mic.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecordingProblem.noMicrophone }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Take \(UUID().uuidString).m4a")
        let take = try TakeWriter(url: url, sampleRate: format.sampleRate)
        Self.tap(input, format: format, into: take)
        try mic.start()
        self.mic = mic
        self.take = take
        recordingSince = Date()
        if tracks.isEmpty {
            take.begin(songTime: 0, heardAt: nil, latency: 0)
            ticker?.invalidate()
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } else if let heard = play() {
            // A sound played at host time h reaches the ears `output` later; the singer's reply reaches the
            // file `input` after it's sung. Both are taken off so the take lines up with what they heard.
            let latency = input.presentationLatency + engine.outputNode.presentationLatency + shiftLatency
            take.begin(songTime: startPosition, heardAt: heard, latency: latency)
        } else {
            _ = finishRecording()
            throw RecordingProblem.noMicrophone
        }
    }

    /// The tap runs on an audio thread, so it's set up outside the main actor.
    nonisolated private static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into take: TakeWriter) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in take.append(buffer, at: when) }
    }

    /// Stops recording and playback. Returns the take (lined up to the start of the song), if anything was recorded.
    func finishRecording() -> URL? {
        guard recordingSince != nil else { return nil }
        mic?.inputNode.removeTap(onBus: 0)
        mic?.stop()
        mic = nil
        let url = take?.finish()
        take = nil
        recordingSince = nil
        if let (r, k) = beforeRecording { rate = r; semitones = k; beforeRecording = nil }   // back to how you were practising
        for t in tracks { t.node.stop() }
        playing = false
        ticker?.invalidate()
        #if os(iOS)
        if engine.isRunning { engine.stop() }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        #endif
        return url
    }

    // Mix

    func setVolume(_ v: Float, for id: URL) { edit(id) { $0.volume = v } }
    func toggleMute(_ id: URL) { edit(id) { $0.muted.toggle() } }
    func toggleSolo(_ id: URL) { edit(id) { $0.solo.toggle() } }

    /// Only this track (or back to everything if it's already the only one).
    func only(_ id: URL) {
        let alreadyOnly = tracks.allSatisfy { $0.solo == ($0.id == id) }
        for i in tracks.indices { tracks[i].solo = alreadyOnly ? false : tracks[i].id == id; tracks[i].muted = false }
        applyVolumes()
    }

    /// Everything except this track (a "minus one" mix to play along with).
    func without(_ id: URL) {
        for i in tracks.indices { tracks[i].solo = false; tracks[i].muted = tracks[i].id == id }
        applyVolumes()
    }

    func resetMix() {
        for i in tracks.indices { tracks[i].solo = false; tracks[i].muted = false; tracks[i].volume = 1 }
        applyVolumes()
    }

    private func edit(_ id: URL, _ change: (inout Track) -> Void) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        change(&tracks[i])
        applyVolumes()
    }

    func audible(_ t: Track) -> Bool {
        let anySolo = tracks.contains { $0.solo }
        return anySolo ? t.solo : !t.muted
    }

    private func applyVolumes() {
        for t in tracks { t.node.volume = audible(t) ? t.volume : 0 }
    }
}

/// Writes the microphone (first input channel) to an AAC file whose time 0 is the start of the song: silence
/// first if recording began mid-song, so a part recorded from the chorus plays back at the chorus.
final class TakeWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let mono: AVAudioFormat
    private let url: URL
    private var origin: (songTime: Double, heardAt: Double?, latency: Double)?
    private var skip = 0              // frames still to drop (recorded before the song position started)
    private var started = false
    private var frames: AVAudioFramePosition = 0

    init(url: URL, sampleRate: Double) throws {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { throw CocoaError(.fileWriteUnknown) }
        self.mono = mono
        self.url = url
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// `songTime` is heard at host time `heardAt` (nil: the take starts the song).
    func begin(songTime: Double, heardAt: Double?, latency: Double) {
        lock.lock(); defer { lock.unlock() }
        origin = (songTime, heardAt, latency)
    }

    func append(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        lock.lock(); defer { lock.unlock() }
        guard let file, let origin, let input = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        let rate = mono.sampleRate
        if !started {
            started = true
            var t = origin.songTime
            if let heard = origin.heardAt {
                let captured = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime)
                                                    : AVAudioTime.seconds(forHostTime: mach_absolute_time())
                t += captured - heard - origin.latency
            }
            if t > 0 { writeSilence(AVAudioFramePosition(t * rate), to: file) } else { skip = Int(-t * rate) }
        }
        let drop = min(skip, count)
        skip -= drop
        guard count - drop > 0, let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(count - drop)) else { return }
        out.floatChannelData![0].update(from: input[0] + drop, count: count - drop)
        out.frameLength = AVAudioFrameCount(count - drop)
        try? file.write(from: out)
        frames += AVAudioFramePosition(count - drop)
    }

    private func writeSilence(_ total: AVAudioFramePosition, to file: AVAudioFile) {
        guard total > 0, let zeros = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8192) else { return }
        zeros.floatChannelData![0].update(repeating: 0, count: 8192)
        var left = total
        while left > 0 {
            let n = min(left, 8192)
            zeros.frameLength = AVAudioFrameCount(n)
            try? file.write(from: zeros)
            left -= n
        }
    }

    /// Closes the file. Nil (and the file deleted) if nothing was recorded.
    func finish() -> URL? {
        lock.lock(); defer { lock.unlock() }
        file = nil
        if frames == 0 { try? FileManager.default.removeItem(at: url); return nil }
        return url
    }
}

// MARK: - View

/// Practice tracks for one song: attach a recording, split it into instruments, add or record labelled parts,
/// and play along.
@available(iOS 18, macOS 14, *)
struct PracticeView: View {
    let file: SongFile
    /// How far the band plays it from the chart's key: the set's key for this song, or nil for the song's own
    /// setting (read live).
    var semitones: Int? = nil
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @StateObject private var splitter = StemSplitter()
    @StateObject private var player = StemPlayer()
    @AppStorage("practice.sixStems") private var sixStems = false
    @State private var recording: URL?
    @State private var stems: [URL] = []
    @State private var parts: [URL] = []
    @State private var importing: ImportKind?
    @State private var problem: String?
    @State private var naming: PartNaming?
    @State private var removingPart: URL?
    @State private var appliedShift: Int?
    @AppStorage("practice.click") private var clickOn = ProcessInfo.processInfo.arguments.contains("-practiceClick")
    @AppStorage("clickSound") private var clickSoundRaw = ClickSound.beep.rawValue
    @State private var clickGrid: BeatGrid?
    @State private var clickBusy = false
    @State private var clickRendering = false
    @State private var clickQueued: PracticeClick.Change?
    @State private var clickProblem: String?

    private enum ImportKind { case recording, parts }

    /// Naming a take just recorded, or renaming a part.
    struct PartNaming: Identifiable {
        let id = UUID()
        let url: URL
        let isNewTake: Bool
        let label: String
        var keyShift = 0          // a new take: semitones above the recording's key it was sung in
    }

    var body: some View {
        NavigationStack {
            Form {
                // While a take is recording, only Stop and the mix can be changed.
                let busy = player.recordingSince != nil
                recordingSection.disabled(busy)
                if let recording { splitSection(recording).disabled(busy) }
                partsSection
                if !player.tracks.isEmpty || busy {
                    playerSection.disabled(busy)
                    clickSection.disabled(busy)
                    mixSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Practice: \(file.song.title.isEmpty ? file.id : file.song.title)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { player.stop(); dismiss() }.disabled(player.recordingSince != nil)
                }
            }
            .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                          allowedContentTypes: PracticeFiles.audioTypes,
                          allowsMultipleSelection: importing == .parts) { result in
                let kind = importing
                importing = nil
                switch result {
                case .success(let urls):
                    do {
                        if kind == .parts {
                            for url in urls { try PracticeFiles.addPart(url, label: PracticeFiles.label(url), to: file.id, base: library.base) }
                        } else if let url = urls.first {
                            _ = try PracticeFiles.attach(url, to: file.id, base: library.base)
                        }
                        changed()
                    } catch { problem = "Couldn't add the file: \(error.localizedDescription)" }
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .sheet(item: $naming) { n in
                PartNameSheet(label: n.label, isNewTake: n.isNewTake) { label in
                    do {
                        if n.isNewTake {
                            let saved = try PracticeFiles.addPart(n.url, label: label, to: file.id, base: library.base, move: true)
                            setPartShift(PracticeFiles.label(saved), n.keyShift)
                        } else {
                            let old = PracticeFiles.label(n.url)
                            let saved = try PracticeFiles.renamePart(n.url, to: label)
                            let shift = library.settings(for: file.id).partShifts[old] ?? 0
                            setPartShift(old, 0)
                            setPartShift(PracticeFiles.label(saved), shift)
                        }
                    } catch { problem = "Couldn't save the part: \(error.localizedDescription)" }
                    changed()
                } onDiscard: {
                    if n.isNewTake { try? FileManager.default.removeItem(at: n.url) }
                }
            }
            .confirmationDialog("Remove “\(removingPart.map(PracticeFiles.label) ?? "")”?",
                                isPresented: Binding(get: { removingPart != nil }, set: { if !$0 { removingPart = nil } }),
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    if let url = removingPart {
                        player.stop(); PracticeFiles.removePart(url); setPartShift(PracticeFiles.label(url), 0); changed()
                    }
                    removingPart = nil
                }
            } message: {
                Text("The part's audio file is deleted from your library.")
            }
            .onAppear {
                refresh()
                let a = ProcessInfo.processInfo.arguments   // testing: play, solo the first track, at 75%
                if a.contains("-practicePlay"), let first = player.tracks.first {
                    player.rate = 0.75; player.only(first.url); player.play()
                }
                #if DEBUG
                if a.contains("-practiceEnd") {     // testing: play the last 3 s and write what happened at the end
                    Task {
                        player.seek(to: max(0, player.duration - 3))
                        player.play()
                        try? await Task.sleep(for: .seconds(6))
                        let r = "playing \(player.playing), at \(String(format: "%.2f", player.position)) of \(String(format: "%.2f", player.duration))"
                        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("practice-end.txt")
                        try? r.write(to: url, atomically: true, encoding: .utf8)
                        player.play()           // from the end: starts over at the top
                        try? await Task.sleep(for: .seconds(1))
                        try? (r + "\nagain: playing \(player.playing), at \(String(format: "%.2f", player.position))").write(to: url, atomically: true, encoding: .utf8)
                        player.pause()
                    }
                }
                if a.contains("-practiceRecordTest") {   // testing: record 6 s from 0:02 as "Loopback"
                    Task {
                        player.seek(to: 2)
                        do { try await player.startRecording() } catch { problem = error.localizedDescription; return }
                        try? await Task.sleep(for: .seconds(6))
                        if let take = player.finishRecording() {
                            try? PracticeFiles.addPart(take, label: "Loopback", to: file.id, base: library.base, move: true)
                            refresh()
                        }
                    }
                }
                #endif
            }
            .onDisappear { player.stop(); splitter.cancel() }
            .onChange(of: sixStems) { _, _ in refresh() }
            .onChange(of: bandShift) { _, _ in applyBandKey() }
            .onChange(of: clickOn) { _, _ in refresh() }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 640)
        #endif
    }

    /// After adding, renaming or removing a file: reload, and let Google Drive sync pick it up.
    private func changed() {
        refresh()
        library.onLocalChange?()
    }

    private func refresh() {
        guard player.recordingSince == nil else { return }
        recording = PracticeFiles.recording(for: file.id, base: library.base)
        stems = recording.map { PracticeFiles.stems(for: $0, sixStems: sixStems) } ?? []
        parts = PracticeFiles.parts(for: file.id, base: library.base)
        var sources: [StemPlayer.Source] = stems.isEmpty
            ? (recording.map { [StemPlayer.Source(url: $0, title: "Full recording", icon: "waveform")] } ?? [])
            : stems.map { StemPlayer.Source(url: $0, title: StemName.title($0), icon: StemName.icon($0)) }
        let shifts = library.settings(for: file.id).partShifts
        sources += parts.map {
            let label = PracticeFiles.label($0)
            return StemPlayer.Source(url: $0, title: label, icon: PartName.icon(label), isPart: true, keyOffset: shifts[label] ?? 0)
        }
        if clickOn, let rec = recording {
            let drums = stems.contains { StemName.isDrums($0) }
            let grid = PracticeClick.grid(for: rec)
            if let url = PracticeClick.existingClick(for: rec, sound: clickSound), grid?.fromDrums == true || !drums {
                sources.append(StemPlayer.Source(url: url, title: "Click", icon: "metronome", keyOffset: nil))
                clickGrid = grid
            } else {
                makeClick()
            }
        }
        let wasPlaying = player.playing                      // e.g. the click was just remade: keep listening
        player.load(sources)
        applyBandKey()
        if wasPlaying { player.play() }
    }

    // Click

    private var clickSound: ClickSound { ClickSound(rawValue: clickSoundRaw) ?? .beep }

    @ViewBuilder private var clickSection: some View {
        if recording != nil {
            Section {
                Toggle(isOn: $clickOn) { Label("Click track", systemImage: "metronome") }
                    .disabled(clickBusy)
                if clickBusy {
                    ProgressView { Text("Finding the tempo…") }
                } else if clickOn, stems.isEmpty, splitter.busy {
                    Text("Splitting the recording first, to find the tempo from the drums (once per song).").foregroundStyle(.secondary)
                } else if clickOn, let g = clickGrid {
                    Stepper(value: Binding(get: { g.bpm }, set: { changeClick(.init(bpm: ($0 * 10).rounded() / 10)) }), step: 0.1) {
                        LabeledContent("Tempo", value: String(format: "%.1f BPM", g.bpm) + (abs(g.bpm - g.foundBPM) < 0.05 ? "" : String(format: " (found %.2f)", g.foundBPM)))
                    }
                    Stepper(value: Binding(get: { g.offset * 1000 }, set: { changeClick(.init(offset: $0 / 1000)) }), in: -500...500, step: 10) {
                        LabeledContent("Click earlier / later", value: abs(g.offset) < 0.001 ? "As found" : String(format: "%+.0f ms", g.offset * 1000))
                    }
                    Button("Move beat 1 to the next beat", systemImage: "arrow.right.to.line") { changeClick(.init(moveDownbeat: 1)) }
                    Button("Find the tempo again", systemImage: "arrow.clockwise") { changeClick(.init(findAgain: true)) }
                }
                if let clickProblem { Text(clickProblem).foregroundStyle(.red) }
            } footer: {
                Text("A steady click at one tempo, lined up with the recording's drums (it splits the recording first if needed), starting from the tempo on the chart. A live recording that speeds up or drags will drift from it in places. If the accent is on the wrong beat, move beat 1. Set its level in the mix. It uses the click sound from Settings → Click, pad & tracks.")
            }
        }
    }

    /// The tempo on the chart, or written in the song's document, or the band's: where the search for the
    /// recording's tempo starts.
    private var tempoHint: Double? {
        if let t = file.song.tempo.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), t >= 40, t <= 240 { return t }
        if let t = PracticeClick.writtenTempo(in: file.raw.components(separatedBy: .newlines)) { return t }
        if let lines = SongSearchIndex.shared.documentLines(for: file), let t = PracticeClick.writtenTempo(in: lines) { return t }
        return library.settings(for: file.id).tempo.map(Double.init)
    }

    /// A change while the click is being remade waits for it (changes made meanwhile are combined).
    private func changeClick(_ change: PracticeClick.Change) {
        guard clickRendering else { makeClick(change); return }
        var q = clickQueued ?? .init()
        q.moveDownbeat += change.moveDownbeat
        if let b = change.bpm { q.bpm = b }
        if let o = change.offset { q.offset = o }
        q.findAgain = q.findAgain || change.findAgain
        clickQueued = q
    }

    /// Finds the recording's tempo (once) and makes the click file, then adds it to the mix.
    private func makeClick(_ change: PracticeClick.Change = .init()) {
        guard let rec = recording, !clickBusy else { return }
        // The beat is found far more reliably in the drums than in the full mix (where bass and strums between the
        // beats can pull it half a beat off), so split first where this device can.
        var splitFailed = false
        if case .failed = splitter.phase { splitFailed = true }       // then use the full mix
        if stems.isEmpty, StemSplitter.available, !splitFailed {
            if !splitter.busy { splitter.split(rec, sixStems: sixStems) { refresh() } }
            return
        }
        clickBusy = change.findAgain || clickGrid == nil
        clickRendering = true
        clickProblem = nil
        let drums = stems.first { StemName.isDrums($0) }
        let hint = tempoHint
        let perBar = StageAudio.beats(in: file.song.time)
        let sound = clickSound
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PracticeClick.make(recording: rec, drums: drums, bpmHint: hint, beatsPerBar: perBar,
                                                sound: sound, change: change) }
            }.value
            clickBusy = false
            clickRendering = false
            switch result {
            case .success(let g): clickGrid = g; refresh()
            case .failure(let e): clickProblem = e.localizedDescription; clickOn = false
            }
            if let q = clickQueued { clickQueued = nil; makeClick(q) }
        }
    }

    // Parts

    private var partsSection: some View {
        Section {
            ForEach(parts, id: \.self) { url in
                let label = PracticeFiles.label(url)
                let shift = library.settings(for: file.id).partShifts[label] ?? 0
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(label)
                            if shift != 0 { Text("In \(keyName(shift))").font(.caption).foregroundStyle(.secondary) }
                        }
                    } icon: { Image(systemName: PartName.icon(label)) }
                    Spacer()
                    Menu {
                        Picker("Key of this part", selection: Binding(get: { shift }, set: { setPartShift(label, $0); refresh() })) {
                            ForEach(-6...6, id: \.self) { n in Text(n == 0 ? "\(keyName(0)) (the recording's key)" : keyName(n)).tag(n) }
                        }
                        Button("Rename…", systemImage: "pencil") { naming = PartNaming(url: url, isNewTake: false, label: label) }
                        Button("Remove…", systemImage: "trash", role: .destructive) { removingPart = url }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .fixedSize()
                    .disabled(player.recordingSince != nil)
                }
            }
            if let since = player.recordingSince {
                TimelineView(.periodic(from: since, by: 0.5)) { context in
                    Label("Recording  \(clock(context.date.timeIntervalSince(since)))", systemImage: "record.circle")
                        .foregroundStyle(.red).monospacedDigit()
                }
                Button("Stop recording", systemImage: "stop.circle.fill") {
                    let shift = player.semitones                     // the key it was sung in
                    if let take = player.finishRecording() {
                        naming = PartNaming(url: take, isNewTake: true, label: "", keyShift: shift)
                    }
                }
            } else {
                Button("Record a part", systemImage: "record.circle") {
                    problem = nil
                    Task {
                        do { try await player.startRecording() } catch { problem = error.localizedDescription }
                    }
                }
                Button("Add part files…", systemImage: "plus") { importing = .parts }
            }
        } header: {
            Text("Parts")
        } footer: {
            Text(player.tracks.isEmpty
                 ? "Record a part, or add audio files such as alto and tenor guide tracks. Each part has a label and stays with the song in your library."
                 : "Recording starts at the playhead while the other tracks play, in the key you've chosen, and lines up with them; the part remembers that key, so it follows when the key changes. Wear headphones so they don't end up in your part. Added files should start at the same point as the recording; if one is in another key, set it in its ⋯ menu.")
        }
    }

    // Recording

    private var recordingSection: some View {
        Section {
            if let recording {
                LabeledContent("Recording", value: recording.lastPathComponent)
                if let rec = recordingKey {
                    Picker("Key of this recording", selection: Binding(get: { rec.root }, set: { setRecordingKey(Key(root: $0, isMinor: rec.isMinor)) })) {
                        ForEach(0..<12, id: \.self) { r in
                            let k = Key(root: r, isMinor: rec.isMinor)
                            Text(k == file.song.key ? "\(k) (the chart's key)" : k.description).tag(r)
                        }
                    }
                }
                Button("Replace the recording…", systemImage: "arrow.triangle.2.circlepath") { importing = .recording }
                Button("Remove the recording", systemImage: "trash", role: .destructive) {
                    player.stop()
                    PracticeFiles.remove(for: file.id, base: library.base)
                    changed()
                }
            } else {
                Button("Add a recording…", systemImage: "plus") { importing = .recording }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        } footer: {
            Text("Set the key the recording is in, and Practice plays it in whatever key the set has for the song (also on band members' devices when you send the set). Use recordings your church has the rights to use for rehearsal. Sending them to the band (Plan → a set → Send set list) needs a license that covers sharing, such as a CCLI Rehearsal License or a MultiTracks RehearsalPack. The recording and parts stay with the song in your library, and sync to your church's Google Drive if the library does. Splitting happens on this device.")
        }
    }

    // Split

    @ViewBuilder private func splitSection(_ recording: URL) -> some View {
        Section {
            Picker("Tracks", selection: $sixStems) {
                Text("Vocals, drums, bass, everything else").tag(false)
                Text("Also guitar and keys").tag(true)
            }
            .disabled(splitter.busy)
            switch splitter.phase {
            case .downloading(let f):
                ProgressView(value: f) { Text("Downloading the splitter (once, about 160 MB)…") }
            case .splitting(let f):
                ProgressView(value: f) { Text("Splitting…") }
            case .saving:
                ProgressView { Text("Saving the tracks…") }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
            case .done(let seconds):
                Text("Split in \(Int(seconds.rounded())) seconds.").foregroundStyle(.secondary)
            case .idle:
                EmptyView()
            }
            if splitter.busy {
                Button("Cancel", role: .cancel) { splitter.cancel() }
            } else if StemSplitter.available {
                Button(stems.isEmpty ? "Split into tracks" : "Split again", systemImage: "wand.and.stars") {
                    player.stop()
                    splitter.split(recording, sixStems: sixStems) { refresh() }
                }
            } else {
                Text("Splitting needs a Mac with Apple silicon, or an iPad or iPhone from the last few years.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Split by instrument")
        } footer: {
            Text("Guitar and keys come out rougher than vocals, drums and bass. The split tracks stay on this device.")
        }
    }

    // Transport

    private var playerSection: some View {
        Section {
            HStack(spacing: 20) {
                Button { player.skip(-10) } label: { Image(systemName: "gobackward.10") }
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.largeTitle)
                }
                Button { player.skip(10) } label: { Image(systemName: "goforward.10") }
                PlayheadReadout(clock: player.clock, duration: player.duration, recording: player.recordingSince != nil) { player.seek(to: $0) }
            }
            .buttonStyle(.borderless)
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $player.rate, in: 0.5...1.0, step: 0.05)
                    Text("\(Int((player.rate * 100).rounded()))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
            if let rec = recordingKey {
                Picker("Play in", selection: $player.semitones) {
                    ForEach(-6...6, id: \.self) { n in
                        Text(keyLabel(rec.transposed(by: n), shift: n)).tag(n)
                    }
                }
            } else {
                Stepper(value: $player.semitones, in: -6...6) {
                    LabeledContent("Key", value: player.semitones == 0 ? "As recorded" : String(format: "%+d semitones", player.semitones))
                }
            }
            if let p = player.problem { Text(p).foregroundStyle(.red) }
        } footer: {
            if let rec = recordingKey, let band = bandKey {
                Text("Practice opens in \(band), the key the band plays it in\(rec == band ? " (the same as the recording)" : ""). If the recording isn't in \(rec), set its key at the top. Slowing down keeps the pitch; changing the key keeps the speed. Recording a part plays at full speed, in this key.")
            } else {
                Text("Slowing down keeps the pitch; changing the key keeps the speed. Recording a part plays at full speed, in this key.")
            }
        }
    }

    // Key

    /// The key the band plays it in.
    private var bandKey: Key? { file.song.key?.transposed(by: semitones ?? library.settings(for: file.id).semitones) }
    /// The key the recording is in: as set for this song, or the chart's written key.
    private var recordingKey: Key? {
        guard let chart = file.song.key else { return nil }
        return library.settings(for: file.id).recordingKey.flatMap { Key($0) }.map { Key(root: $0.root, isMinor: chart.isMinor) } ?? chart
    }
    /// The shift from the recording to the band's key, the short way round (e.g. down 2 rather than up 10).
    private var bandShift: Int? {
        guard let rec = recordingKey, let band = bandKey else { return nil }
        let up = ((band.root - rec.root) % 12 + 12) % 12
        return up > 6 ? up - 12 : up
    }

    private func keyLabel(_ key: Key, shift n: Int) -> String {
        var notes: [String] = []
        if n == 0 { notes.append("as recorded") }
        if n == bandShift { notes.append("the band's key") }
        let move = n == 0 ? "" : String(format: " %+d", n)
        return "\(key)\(move)" + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))")
    }

    /// A part's key, `n` semitones above the recording's: "A", or "+2 semitones" when the chart has no key.
    private func keyName(_ n: Int) -> String {
        if let rec = recordingKey { return rec.transposed(by: n).description + (n == 0 ? "" : String(format: " (%+d)", n)) }
        return n == 0 ? "As recorded" : String(format: "%+d semitones", n)
    }

    private func setPartShift(_ label: String, _ shift: Int) {
        let current = library.settings(for: file.id).partShifts[label] ?? 0
        guard current != shift else { return }
        library.update(file.id) { $0.partShifts[label] = shift == 0 ? nil : shift }
    }

    private func setRecordingKey(_ key: Key) {
        library.update(file.id) { $0.recordingKey = key == file.song.key ? nil : key.description }
    }

    /// Plays in the band's key: once there's something to play, and again if that key or the recording's key
    /// changes, unless you've picked another key yourself.
    private func applyBandKey() {
        guard !player.tracks.isEmpty, let n = bandShift, n != appliedShift else { return }
        if appliedShift == nil || player.semitones == appliedShift { player.semitones = n }
        appliedShift = n
    }

    // Mix

    @ViewBuilder private var mixSection: some View {
        if player.tracks.count > 1 {
            Section {
                ForEach(player.tracks) { t in
                    HStack(spacing: 12) {
                        Label(t.title, systemImage: t.icon)
                            .frame(width: 160, alignment: .leading)
                            .foregroundStyle(player.audible(t) ? .primary : .secondary)
                        Slider(value: Binding(get: { Double(t.volume) }, set: { player.setVolume(Float($0), for: t.id) }), in: 0...1)
                        Toggle("M", isOn: Binding(get: { t.muted }, set: { _ in player.toggleMute(t.id) }))
                            .toggleStyle(.button).tint(.orange).help("Mute")
                        Toggle("S", isOn: Binding(get: { t.solo }, set: { _ in player.toggleSolo(t.id) }))
                            .toggleStyle(.button).tint(.yellow).help("Solo")
                        Menu {
                            Button("Only this", systemImage: "person") { player.only(t.id) }
                            Button("Everything but this", systemImage: "person.2.slash") { player.without(t.id) }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .fixedSize()
                    }
                }
                Button("Reset the mix", systemImage: "arrow.counterclockwise") { player.resetMix() }
            } header: {
                Text("Mix")
            } footer: {
                Text("“Only this” helps you hear your part; “Everything but this” leaves a gap to play or sing into.")
            }
        }
    }

    private func clock(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Names a take just recorded, or renames a part.
@available(iOS 18, macOS 14, *)
private struct PartNameSheet: View {
    @State var label: String
    let isNewTake: Bool
    let onSave: (String) -> Void
    let onDiscard: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Label, for example Alto", text: $label)
                    .focused($focused)
                    .onSubmit(save)
                Section("Suggestions") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(PartName.suggestions, id: \.self) { s in
                                Button(s) { label = s }.buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNewTake ? "Name this part" : "Rename part")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isNewTake ? "Discard" : "Cancel", role: isNewTake ? .destructive : .cancel) { onDiscard(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(label.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .interactiveDismissDisabled(isNewTake)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 240)
        #endif
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
    }

    private func save() {
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onSave(label)
        dismiss()
    }
}

/// The practice player's playhead (see `StemPlayer.clock`).
@MainActor
final class PlayheadClock: ObservableObject {
    @Published var position: Double = 0
}

/// The position slider and time, redrawn with the playhead on their own.
private struct PlayheadReadout: View {
    @ObservedObject var clock: PlayheadClock
    let duration: Double
    let recording: Bool
    let seek: (Double) -> Void

    var body: some View {
        Slider(value: Binding(get: { min(clock.position, max(duration, 1)) }, set: { seek($0) }),
               in: 0...max(duration, 1))
            .disabled(recording)
        Text("\(Self.time(clock.position)) / \(Self.time(duration))")
            .monospacedDigit().foregroundStyle(.secondary)
    }

    static func time(_ s: Double) -> String {
        let t = Int(max(0, s).rounded(.down))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
