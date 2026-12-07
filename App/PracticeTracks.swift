import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
#if canImport(DemucsAudio)
import DemucsMLX
import DemucsAudio
#endif

// MARK: - Files

/// A song's practice recording (kept in the library, next to the charts) and the tracks split from it
/// (kept on this device only: they can be split again from the recording).
enum PracticeFiles {
    static let audioTypes: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]

    static func folder(base: URL) -> URL { base.appendingPathComponent("Recordings", isDirectory: true) }

    private static func key(_ songID: String) -> String { (songID as NSString).deletingPathExtension }

    /// The recording attached to this song, if any (named after the song's file).
    static func recording(for songID: String, base: URL) -> URL? {
        let dir = folder(base: base)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.deletingPathExtension().lastPathComponent == key(songID) }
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
        #if canImport(DemucsAudio) && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    func split(_ recording: URL, sixStems: Bool, done: @escaping () -> Void) {
        #if canImport(DemucsAudio)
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
                let separator = try await Separator.load(
                    model: sixStems ? .htdemucs6s : .htdemucs, cacheDirectory: models, options: options
                ) { p in
                    let f = p.fractionCompleted
                    Task { @MainActor [weak self] in self?.phase = .downloading(f) }
                }
                self.phase = .splitting(0)
                let result = try await DemucsAudio.separate(recording, using: separator) { p in
                    let f = p.fractionCompleted
                    Task { @MainActor [weak self] in
                        if case .splitting = self?.phase { self?.phase = .splitting(f) }
                    }
                }
                self.phase = .saving
                try? FileManager.default.removeItem(at: out)
                try await Task.detached(priority: .userInitiated) {
                    try DemucsAudio.export(result, to: out, format: .aac(bitRate: 192_000))
                }.value
                self.phase = .done(seconds: Date().timeIntervalSince(start))
                done()
            } catch is CancellationError {
                self.phase = .idle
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

// MARK: - Player

/// Plays the split tracks together, each with its own volume, mute and solo; slows down without changing pitch.
@MainActor
final class StemPlayer: ObservableObject {
    struct Track: Identifiable {
        let url: URL
        let file: AVAudioFile
        let node = AVAudioPlayerNode()
        var id: URL { url }
        var volume: Float = 1
        var muted = false
        var solo = false
    }

    @Published var tracks: [Track] = []
    @Published private(set) var playing = false
    @Published private(set) var position: Double = 0     // seconds
    @Published private(set) var duration: Double = 0
    @Published var rate: Float = 1 { didSet { timePitch.rate = rate } }
    @Published var semitones: Int = 0 { didSet { timePitch.pitch = Float(semitones * 100) } }
    @Published private(set) var problem: String?

    private let engine = AVAudioEngine()
    private let submix = AVAudioMixerNode()          // one input bus per track (time-pitch has only one)
    private let timePitch = AVAudioUnitTimePitch()
    private var sampleRate: Double = 44100
    private var startFrame: AVAudioFramePosition = 0
    private var ticker: Timer?

    init() {
        engine.attach(submix)
        engine.attach(timePitch)
        engine.connect(submix, to: timePitch, format: nil)
        engine.connect(timePitch, to: engine.mainMixerNode, format: nil)
    }

    func load(_ urls: [URL]) {
        stop()
        for t in tracks { engine.detach(t.node) }
        tracks = []
        problem = nil
        do {
            for url in urls {
                let file = try AVAudioFile(forReading: url)
                let t = Track(url: url, file: file)
                engine.attach(t.node)
                engine.connect(t.node, to: submix, fromBus: 0, toBus: submix.nextAvailableInputBus, format: file.processingFormat)
                tracks.append(t)
            }
        } catch {
            problem = "Couldn't open the recording: \(error.localizedDescription)"
        }
        if let f = tracks.first?.file {
            sampleRate = f.processingFormat.sampleRate
            duration = Double(f.length) / sampleRate
        } else {
            duration = 0
        }
        position = 0
        startFrame = 0
        applyVolumes()
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        guard !tracks.isEmpty else { return }
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
        #endif
        if !engine.isRunning {
            do { try engine.start() } catch { problem = "Couldn't start audio: \(error.localizedDescription)"; return }
        }
        if position >= duration - 0.05 { position = 0 }
        startFrame = AVAudioFramePosition(position * sampleRate)
        for t in tracks {
            let remaining = AVAudioFrameCount(max(0, t.file.length - startFrame))
            guard remaining > 0 else { continue }
            t.node.scheduleSegment(t.file, startingFrame: startFrame, frameCount: remaining, at: nil)
        }
        // Start every track on the same render cycle so they stay locked together.
        let start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for t in tracks { t.node.play(at: start) }
        playing = true
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func pause() {
        guard playing else { return }
        tick()
        for t in tracks { t.node.stop() }
        playing = false
        ticker?.invalidate()
    }

    func stop() {
        for t in tracks { t.node.stop() }
        playing = false
        ticker?.invalidate()
        if engine.isRunning { engine.stop() }
    }

    func seek(to seconds: Double) {
        let wasPlaying = playing
        if playing { for t in tracks { t.node.stop() }; playing = false }
        position = min(max(0, seconds), duration)
        if wasPlaying { play() }
    }

    func skip(_ delta: Double) { seek(to: position + delta) }

    private func tick() {
        guard playing, let node = tracks.first?.node,
              let nodeTime = node.lastRenderTime, let t = node.playerTime(forNodeTime: nodeTime) else { return }
        let p = Double(startFrame + max(0, t.sampleTime)) / sampleRate
        position = min(p, duration)
        if position >= duration - 0.02 { pause(); position = duration }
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

// MARK: - View

/// Practice tracks for one song: attach a recording, split it into instruments, and play along.
@available(iOS 18, macOS 14, *)
struct PracticeView: View {
    let file: SongFile
    @EnvironmentObject private var library: SongLibrary
    @Environment(\.dismiss) private var dismiss
    @StateObject private var splitter = StemSplitter()
    @StateObject private var player = StemPlayer()
    @AppStorage("practice.sixStems") private var sixStems = false
    @State private var recording: URL?
    @State private var stems: [URL] = []
    @State private var importing = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                recordingSection
                if let recording {
                    splitSection(recording)
                    playerSection
                    mixSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Practice: \(file.song.title.isEmpty ? file.id : file.song.title)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { player.stop(); dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: PracticeFiles.audioTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        _ = try PracticeFiles.attach(url, to: file.id, base: library.base)
                        refresh()
                    } catch { problem = "Couldn't add the recording: \(error.localizedDescription)" }
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .onAppear {
                refresh()
                let a = ProcessInfo.processInfo.arguments   // testing: play, solo the first track, at 75%
                if a.contains("-practicePlay"), let first = player.tracks.first {
                    player.rate = 0.75; player.only(first.url); player.play()
                }
            }
            .onDisappear { player.stop(); splitter.cancel() }
            .onChange(of: sixStems) { _, _ in refresh() }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 640)
        #endif
    }

    private func refresh() {
        recording = PracticeFiles.recording(for: file.id, base: library.base)
        stems = recording.map { PracticeFiles.stems(for: $0, sixStems: sixStems) } ?? []
        player.load(stems.isEmpty ? (recording.map { [$0] } ?? []) : stems)
    }

    // Recording

    private var recordingSection: some View {
        Section {
            if let recording {
                LabeledContent("Recording", value: recording.lastPathComponent)
                Button("Replace the recording…", systemImage: "arrow.triangle.2.circlepath") { importing = true }
                Button("Remove the recording", systemImage: "trash", role: .destructive) {
                    player.stop()
                    PracticeFiles.remove(for: file.id, base: library.base)
                    refresh()
                }
            } else {
                Button("Add a recording…", systemImage: "plus") { importing = true }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        } footer: {
            Text("Use a recording your church can share for rehearsal (for example, one you've bought, a Planning Center attachment, or under a CCLI Rehearsal License). The recording stays with the song in your library; splitting happens on this device and nothing is uploaded.")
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
                Slider(value: Binding(get: { player.position }, set: { player.seek(to: $0) }),
                       in: 0...max(player.duration, 1))
                Text("\(clock(player.position)) / \(clock(player.duration))")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            LabeledContent("Speed") {
                HStack {
                    Slider(value: $player.rate, in: 0.5...1.0, step: 0.05)
                    Text("\(Int((player.rate * 100).rounded()))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
            Stepper(value: $player.semitones, in: -6...6) {
                LabeledContent("Key", value: player.semitones == 0 ? "As recorded" : String(format: "%+d semitones", player.semitones))
            }
            if let p = player.problem { Text(p).foregroundStyle(.red) }
        } footer: {
            Text("Slowing down keeps the pitch; changing the key keeps the speed.")
        }
    }

    // Mix

    @ViewBuilder private var mixSection: some View {
        if player.tracks.count > 1 {
            Section {
                ForEach(player.tracks) { t in
                    HStack(spacing: 12) {
                        Label(StemName.title(t.url), systemImage: StemName.icon(t.url))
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
