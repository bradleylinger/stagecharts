import Foundation
import AVFoundation
import SoundAnalysis
import MixerKit

/// Listens to the vocal mics in the console's USB feed with the device's built-in sound classifier (on the device,
/// nothing leaves it) and reports, every 0.75 s per mic, how sure it is that it's hearing speech and singing. The mix
/// assistant turns that into "someone's talking into this vocal mic" (`VoiceModes`).
final class VoiceListener: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "StageCharts.voices", qos: .utility)
    private let format: AVAudioFormat
    private var analyzers: [Int: (analyzer: SNAudioStreamAnalyzer, observer: Observer, position: AVAudioFramePosition)] = [:]
    private var wanted: Set<Int> = []
    private var readings: [Int: [VoiceModes.Reading]] = [:]
    private var pending = 0

    init?(sampleRate: Double) {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return nil }
        format = f
    }

    /// The USB channels (0-based) to listen to.
    func listen(to channels: Set<Int>) {
        lock.lock(); defer { lock.unlock() }
        guard channels != wanted else { return }
        wanted = channels
        for c in analyzers.keys where !channels.contains(c) { analyzers[c] = nil }
    }

    /// Readings since the last call, by USB channel (0-based).
    func take() -> [Int: [VoiceModes.Reading]] {
        lock.lock(); defer { lock.unlock() }
        let r = readings
        readings = [:]
        return r
    }

    /// From the audio thread: copies the wanted channels and classifies them off it.
    func feed(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames n: Int, channels have: Int) {
        lock.lock()
        let channels = wanted.filter { $0 < have }
        // If the classifier falls behind (a slow device), skip audio rather than pile it up.
        let behind = pending > 8
        lock.unlock()
        guard !channels.isEmpty, !behind, n > 0 else { return }
        var copies: [(Int, AVAudioPCMBuffer)] = []
        for c in channels {
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { continue }
            b.frameLength = AVAudioFrameCount(n)
            b.floatChannelData![0].update(from: data[c], count: n)
            copies.append((c, b))
        }
        lock.lock(); pending += 1; lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            for (c, b) in copies { self.analyze(b, channel: c) }
            self.lock.lock(); self.pending -= 1; self.lock.unlock()
        }
    }

    private func analyze(_ buffer: AVAudioPCMBuffer, channel c: Int) {
        lock.lock()
        var entry = analyzers[c]
        let stillWanted = wanted.contains(c)
        lock.unlock()
        guard stillWanted else { return }
        if entry == nil {
            let a = SNAudioStreamAnalyzer(format: format)
            let o = Observer { [weak self] r in
                self?.lock.lock(); self?.readings[c, default: []].append(r); self?.lock.unlock()
            }
            guard let req = Self.request(), (try? a.add(req, withObserver: o)) != nil else { return }
            entry = (a, o, 0)
        }
        guard var e = entry else { return }
        e.analyzer.analyze(buffer, atAudioFramePosition: e.position)
        e.position += AVAudioFramePosition(buffer.frameLength)
        lock.lock(); if wanted.contains(c) { analyzers[c] = e }; lock.unlock()
    }

    func stop() {
        lock.lock(); wanted = []; analyzers = [:]; readings = [:]; lock.unlock()
    }

    /// The built-in classifier, reading 1.5 s of sound every 0.75 s.
    static func request() -> SNClassifySoundRequest? {
        guard let r = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return nil }
        r.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48_000)
        r.overlapFactor = 0.5
        return r
    }

    final class Observer: NSObject, SNResultsObserving {
        let report: (VoiceModes.Reading) -> Void
        /// Times are the reading's end, from the start of its audio (the offline stress test) or now (live).
        var clock: ((CMTimeRange) -> Double)?
        init(_ report: @escaping (VoiceModes.Reading) -> Void) { self.report = report }
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult else { return }
            func c(_ id: String) -> Double { r.classification(forIdentifier: id)?.confidence ?? 0 }
            let time = clock?(r.timeRange) ?? Date().timeIntervalSinceReferenceDate
            report(.init(time: time, speech: c("speech"), singing: max(c("singing"), c("choir_singing"), c("humming"))))
        }
    }

    /// Classifies a whole recording offline (the stress test): readings by time into it.
    static func readings(of samples: [Float], rate: Double) -> [VoiceModes.Reading] {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1), let req = request(),
              let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(max(1, samples.count))) else { return [] }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var out: [VoiceModes.Reading] = []
        let o = Observer { out.append($0) }
        o.clock = { $0.end.seconds }
        let a = SNAudioStreamAnalyzer(format: f)
        guard (try? a.add(req, withObserver: o)) != nil else { return [] }
        a.analyze(b, atAudioFramePosition: 0)
        a.completeAnalysis()
        return out.sorted { $0.time < $1.time }
    }
}
