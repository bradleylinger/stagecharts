import SwiftUI
import AVFoundation

/// A song's backing-track options (saved with the song, so every device plays it the same way).
struct TrackOptions: Codable, Hashable {
    /// Start the click with the track, on the track's beats (from `firstBeat`, at the song's tempo).
    var click = false
    /// Seconds into the track where the first beat falls.
    var firstBeat: Double = 0
    /// Scroll the chart along with the track (top when it starts, bottom when it ends).
    var scroll = true
}

/// The backing track file: a part named "Backing track" in the song's parts folder (`Recordings/<song>/`), so it
/// syncs with the library and can be practised with too.
enum BackingTrack {
    static let label = "Backing track"
    /// Longest track played (decoded into memory while its song is open).
    static let maxMinutes = 15.0

    static func url(for songID: String, base: URL) -> URL? {
        PracticeFiles.parts(for: songID, base: base).first {
            PracticeFiles.label($0).caseInsensitiveCompare(label) == .orderedSame
        }
    }

    /// Copies `source` in as the song's backing track (replacing the one it had).
    @discardableResult
    static func attach(_ source: URL, to songID: String, base: URL) throws -> URL {
        if let old = url(for: songID, base: base) { PracticeFiles.removePart(old) }
        return try PracticeFiles.addPart(source, label: label, to: songID, base: base)
    }

    static func remove(for songID: String, base: URL) {
        if let old = url(for: songID, base: base) { PracticeFiles.removePart(old) }
    }

    static func time(_ s: Double) -> String {
        let t = max(0, Int(s.rounded(.down)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// A backing track decoded for playing: 16-bit stereo, interleaved, at the rate it was decoded for (the output's).
/// Read by the audio thread while it plays; freed only once nothing points at it.
final class TrackBuffer: @unchecked Sendable {
    let samples: UnsafeMutablePointer<Int16>
    let frames: Int
    let rate: Double
    let url: URL
    var seconds: Double { Double(frames) / rate }

    private init(samples: UnsafeMutablePointer<Int16>, frames: Int, rate: Double, url: URL) {
        self.samples = samples; self.frames = frames; self.rate = rate; self.url = url
    }
    deinit { samples.deallocate() }

    enum LoadError: LocalizedError {
        case tooLong, unreadable
        var errorDescription: String? {
            switch self {
            case .tooLong: return "it's longer than \(Int(BackingTrack.maxMinutes)) minutes"
            case .unreadable: return "the file couldn't be decoded"
            }
        }
    }

    /// Decodes `url` (any format AVFoundation reads) to stereo at `rate`.
    static func load(_ url: URL, rate: Double) throws -> TrackBuffer {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard inFormat.sampleRate > 0 else { throw LoadError.unreadable }
        guard Double(file.length) / inFormat.sampleRate <= BackingTrack.maxMinutes * 60 else { throw LoadError.tooLong }
        let inChannels = Int(inFormat.channelCount)
        let outChannels = min(2, max(1, inChannels))
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(outChannels), interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { throw LoadError.unreadable }
        if inChannels > 2 { converter.downmix = true }

        let block: AVAudioFrameCount = 32_768
        let ratio = rate / inFormat.sampleRate
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: block),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(block) * ratio) + 1024)
        else { throw LoadError.unreadable }

        var capacity = Int(Double(file.length) * ratio) + 8192
        var samples = UnsafeMutablePointer<Int16>.allocate(capacity: capacity * 2)
        var frames = 0
        var inputDone = false
        while true {
            outBuf.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, outStatus in
                if inputDone { outStatus.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf, frameCount: block) } catch { inputDone = true; outStatus.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { inputDone = true; outStatus.pointee = .endOfStream; return nil }
                outStatus.pointee = .haveData
                return inBuf
            }
            if status == .error { samples.deallocate(); throw error ?? LoadError.unreadable }
            let n = Int(outBuf.frameLength)
            if n > 0, let ch = outBuf.floatChannelData {
                if frames + n > capacity {          // the estimate was short: grow
                    let bigger = UnsafeMutablePointer<Int16>.allocate(capacity: (frames + n + 8192) * 2)
                    bigger.update(from: samples, count: frames * 2)
                    samples.deallocate()
                    samples = bigger
                    capacity = frames + n + 8192
                }
                let l = ch[0], r = ch[outChannels > 1 ? 1 : 0]
                for i in 0..<n {
                    samples[(frames + i) * 2] = Int16(max(-1, min(1, l[i])) * 32_767)
                    samples[(frames + i) * 2 + 1] = Int16(max(-1, min(1, r[i])) * 32_767)
                }
                frames += n
            }
            if status == .endOfStream || (inputDone && n == 0) { break }
        }
        guard frames > 0 else { samples.deallocate(); throw LoadError.unreadable }
        return TrackBuffer(samples: samples, frames: frames, rate: rate, url: url)
    }
}

/// Where the backing track is, for the toolbar button only (updated a few times a second while it plays, so the
/// rest of the screen isn't redrawn).
@MainActor
final class TrackClock: ObservableObject {
    @Published var position: Double = 0
}

/// The chart toolbar's backing-track button: play / stop, with the time while it plays.
struct TrackToolbarButton: View {
    @ObservedObject var audio: StageAudio
    let songID: String

    var body: some View {
        TrackButtonBody(audio: audio, clock: audio.trackClock,
                        playing: audio.trackPlaying && audio.trackSongID == songID,
                        ready: audio.trackReady && audio.trackSongID == songID,
                        duration: audio.trackDuration)
    }
}

private struct TrackButtonBody: View {
    let audio: StageAudio
    @ObservedObject var clock: TrackClock
    let playing: Bool
    let ready: Bool
    let duration: Double

    var body: some View {
        Button { audio.toggleTrack() } label: {
            Label(playing ? "\(BackingTrack.time(clock.position)) / \(BackingTrack.time(duration))"
                  : ready ? "Track \(BackingTrack.time(duration))" : "Track…",
                  systemImage: playing ? "stop.circle.fill" : "play.circle")
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
                .foregroundStyle(playing ? Color.green : Color.primary)
        }
        .disabled(!ready && !playing)
        .help(playing ? "Stop the backing track" : ready ? "Play the backing track" : "Loading the backing track…")
    }
}

/// The song settings sheet's backing-track part: choose or remove the file, and how it plays.
struct TrackOptionsSection: View {
    let trackURL: URL?
    @Binding var options: TrackOptions
    let onChoose: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Section {
            if let trackURL {
                LabeledContent("File", value: trackURL.lastPathComponent)
                Toggle("Scroll the chart with the track", isOn: $options.scroll)
                Toggle("Start the click with the track", isOn: $options.click)
                if options.click {
                    Stepper(value: $options.firstBeat, in: 0...60, step: 0.05) {
                        LabeledContent("First beat at", value: String(format: "%.2f s", options.firstBeat))
                    }
                }
                Button("Choose another file…", systemImage: "waveform.badge.plus", action: onChoose)
                Button("Remove the backing track", systemImage: "trash", role: .destructive, action: onRemove)
            } else {
                Button("Choose a backing track…", systemImage: "waveform.badge.plus", action: onChoose)
            }
        } header: {
            Text("Backing track")
        } footer: {
            Text("Plays from the track button on the chart, or a pedal mapped to “Backing track play / stop”. It plays with the click and pad, through the outputs set in Settings → Click, pad & tracks (so the click can go to your in-ears and the track to the room), and alongside other apps' audio. The click can start with it on the track's beats: set where beat 1 falls. Opening another song fades the track out. The file is kept with the song (and synced), and shows in Practice as a part.")
        }
    }
}
