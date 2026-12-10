import Foundation
import AVFoundation
import Accelerate

/// A steady click for a practice recording: one tempo and a starting point fitted to the whole recording (from its
/// drums where it's been split), which you can then nudge. Kept in this device's caches next to the split tracks.
struct BeatGrid: Codable, Equatable {
    var bpm: Double            // the tempo the click plays at
    var foundBPM: Double       // the tempo found in the recording (before any change)
    var first: Double          // seconds into the recording of the first click
    var last: Double           // no clicks after this (the music's end)
    var offset: Double = 0     // your nudge, seconds (+ = later)
    var downbeat: Int          // which of the first clicks is beat 1 (0..<beatsPerBar)
    var beatsPerBar: Int
    var fromDrums: Bool        // found from the split drums (better) rather than the full recording
    var sound: String? = nil   // the click sound the click file was made with

    /// Click times, seconds into the recording.
    var beats: [Double] {
        let p = 60 / bpm
        var out: [Double] = []
        var t = first + offset
        while t <= last + offset { if t >= 0 { out.append(t) }; t += p }
        return out
    }
}

enum PracticeClick {
    // MARK: Files

    static func folder(for recording: URL) -> URL { PracticeFiles.stemsRoot(for: recording).appendingPathComponent("click", isDirectory: true) }
    static func gridURL(for recording: URL) -> URL { folder(for: recording).appendingPathComponent("grid.json") }
    static func clickURL(for recording: URL) -> URL { folder(for: recording).appendingPathComponent("click.caf") }

    static func grid(for recording: URL) -> BeatGrid? {
        (try? Data(contentsOf: gridURL(for: recording))).flatMap { try? JSONDecoder().decode(BeatGrid.self, from: $0) }
    }

    /// The click file for this recording, if it's been made with this grid and sound.
    static func existingClick(for recording: URL, sound: ClickSound) -> URL? {
        guard let g = grid(for: recording), g.sound == sound.rawValue,
              FileManager.default.fileExists(atPath: clickURL(for: recording).path) else { return nil }
        return clickURL(for: recording)
    }

    /// What to change about an existing click.
    struct Change {
        var moveDownbeat = 0
        var bpm: Double? = nil
        var offset: Double? = nil
        var findAgain = false
    }

    /// Finds the tempo (unless it's already known and as good as it'll get), applies `change`, and writes the click.
    nonisolated static func make(recording: URL, drums: URL?, bpmHint: Double?, beatsPerBar: Int, sound: ClickSound,
                                 change: Change = Change()) throws -> BeatGrid {
        var g: BeatGrid
        if !change.findAgain, let old = grid(for: recording), old.beatsPerBar == beatsPerBar, old.fromDrums || drums == nil {
            g = old
        } else {
            g = try findGrid(in: drums ?? recording, bpmHint: bpmHint, beatsPerBar: beatsPerBar)
            g.fromDrums = drums != nil
        }
        g.downbeat = ((g.downbeat + change.moveDownbeat) % beatsPerBar + beatsPerBar) % beatsPerBar
        if let bpm = change.bpm { g.bpm = min(300, max(30, bpm)) }
        if let o = change.offset { g.offset = o }
        let duration = try AVAudioFile(forReading: recording).duration
        try FileManager.default.createDirectory(at: folder(for: recording), withIntermediateDirectories: true)
        try render(g, duration: duration, sound: sound, to: clickURL(for: recording))
        g.sound = sound.rawValue
        try JSONEncoder().encode(g).write(to: gridURL(for: recording), options: .atomic)
        return g
    }

    /// A tempo written on a chart or in its document: "Tempo - 127", "Tempo: 72", "127 BPM", "♩ = 90".
    static func writtenTempo(in lines: [String]) -> Double? {
        let patterns = [#"(?i)tempo\s*[-:=–]?\s*(\d{2,3}(?:\.\d+)?)"#, #"(?i)(\d{2,3}(?:\.\d+)?)\s*bpm"#, #"[♩♪]\s*=\s*(\d{2,3})"#]
        for pattern in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            for line in lines {
                let r = NSRange(line.startIndex..., in: line)
                if let m = re.firstMatch(in: line, range: r), let g = Range(m.range(at: 1), in: line),
                   let v = Double(line[g]), v >= 40, v <= 240 { return v }
            }
        }
        return nil
    }

    enum ClickProblem: LocalizedError {
        case noBeat
        var errorDescription: String? { "Couldn't find a steady beat in this recording." }
    }

    // MARK: Click file

    private static let clickRate = 22_050.0

    nonisolated static func render(_ g: BeatGrid, duration: Double, sound: ClickSound, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: clickRate,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        let out = try AVAudioFile(forWriting: url, settings: settings)
        let total = Int(duration * clickRate)
        let chunk = 1 << 16
        guard let buf = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else { return }
        let length = Int(0.06 * clickRate)                 // each click rings for 60 ms at most
        var next = 0                                       // first beat that may still sound in this chunk
        var start = 0
        while start < total {
            let n = min(chunk, total - start)
            buf.frameLength = AVAudioFrameCount(n)
            let p = buf.floatChannelData![0]
            p.update(repeating: 0, count: n)
            while next < g.beats.count, Int(g.beats[next] * clickRate) + length < start { next += 1 }
            var i = next
            while i < g.beats.count {
                let at = Int(g.beats[i] * clickRate)
                if at >= start + n { break }
                let accent = (i - g.downbeat) % g.beatsPerBar == 0
                var noise: UInt32 = 22_222
                for k in max(0, start - at)..<length {
                    let f = at + k - start
                    if f >= n { break }
                    p[f] += voice(sound, accent: accent, t: Double(k) / clickRate, noise: &noise)
                }
                i += 1
            }
            try out.write(from: buf)
            start += n
        }
    }

    /// The same sounds as the stage click (Settings → Click & pad).
    private static func voice(_ sound: ClickSound, accent a: Bool, t: Double, noise: inout UInt32) -> Float {
        switch sound {
        case .beep:
            let f = a ? 1760.0 : 1320.0
            return Float(sin(2 * .pi * f * t) * exp(-t / 0.018) * (a ? 0.9 : 0.6))
        case .wood:
            let f = a ? 1250.0 : 900.0
            let x = sin(2 * .pi * f * t) * 0.7 + sin(2 * .pi * f * 2.76 * t) * 0.3
            return Float(x * exp(-t / 0.012) * (a ? 1.0 : 0.7))
        case .stick:
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let r = Double(Int32(bitPattern: noise)) / Double(Int32.max)
            let f = a ? 2600.0 : 2100.0
            return Float((r * 0.6 + sin(2 * .pi * f * t) * 0.5) * exp(-t / 0.006) * (a ? 1.0 : 0.7))
        }
    }

    // MARK: Finding the beat

    private static let rate = 11_025.0        // analysis sample rate
    private static let fftSize = 512
    private static let hop = 128              // ≈ 11.6 ms per frame
    static var fps: Double { rate / Double(hop) }

    /// One steady tempo and starting point for the whole recording: onsets (spectral flux, with the low end — kick —
    /// counting double) → tempo near the chart's (or from autocorrelation) → the tempo and phase whose grid lands on
    /// the most hits from the music's start to its end (to a hundredth of a BPM) → beat 1 (the bar position where
    /// the low end hits hardest).
    nonisolated static func findGrid(in url: URL, bpmHint: Double?, beatsPerBar: Int) throws -> BeatGrid {
        let samples = try monoSamples(url)
        let (onset, low) = onsets(samples)
        guard onset.count > Int(fps * 8) else { throw ClickProblem.noBeat }
        // Hit strength per frame, held for a frame either side so a grid point a frame off still counts.
        let n = onset.count
        var hit = [Float](repeating: 0, count: n)
        for i in 0..<n { hit[i] = onset[i] + 2 * low[i] }
        var held = hit
        for i in 1..<(n - 1) { held[i] = max(hit[i - 1], hit[i], hit[i + 1]) }
        guard let start = hit.firstIndex(where: { $0 > 1.5 }), let end = hit.lastIndex(where: { $0 > 1.5 }),
              Double(end - start) > fps * 8 else { throw ClickProblem.noBeat }

        var centre = bpmHint ?? 60 * fps / tempoPeriod(onset, hint: nil)
        /// The average hit strength on a grid of `bpm` starting at frame `phase`, over the music.
        func score(_ bpm: Double, _ phase: Double) -> Double {
            let p = 60 * fps / bpm
            var t = phase, s: Float = 0, count = 0
            while t < Double(end) {
                let f = Int(t.rounded())
                if f >= start, f < n { s += held[f]; count += 1 }
                t += p
            }
            return count > 0 ? Double(s) / Double(count) : 0
        }
        /// The best phase for a tempo (frames from the music's start), searched in quarter frames.
        func bestPhase(_ bpm: Double) -> (Double, Double) {
            let p = 60 * fps / bpm
            var best = (Double(start), -1.0)
            var ph = Double(start) - p / 2
            while ph < Double(start) + p / 2 {
                let sc = score(bpm, ph)
                if sc > best.1 { best = (ph, sc) }
                ph += 0.25
            }
            return best
        }
        // No tempo on the chart: the strongest repeat can be a bar, a beat and a half or an eighth note rather than the
        // beat. Of those relatives, take the one whose typical click lands on the strongest hit (a grid that's half on
        // the beat and half on hi-hats scores low), leaning gently towards 110 BPM (so not half or double time).
        if bpmHint == nil {
            let guess = centre
            var bestContrast = -Double.infinity
            /// The typical (median) hit on a grid: every click has to land on something, not just half of them.
            func typical(_ bpm: Double, _ phase: Double) -> Double {
                let p = 60 * fps / bpm
                var v: [Float] = [], t = phase
                while t < Double(end) { let f = Int(t.rounded()); if f >= start, f < n { v.append(held[f]) }; t += p }
                v.sort()
                return v.isEmpty ? 0 : Double(v[v.count / 2])
            }
            for r in [1.0, 2, 0.5, 1.5, 2.0 / 3, 4.0 / 3, 0.75] {
                let c = guess * r
                guard c >= 60, c <= 180 else { continue }
                let (ph, _) = bestPhase(c)
                let contrast = typical(c, ph) * exp(-0.5 * pow(log2(c / 110), 2))
                if contrast > bestContrast { bestContrast = contrast; centre = c }
            }
        }
        // Coarse: within 4% of the chart's tempo in 0.05 BPM steps; then 0.005 BPM steps around the best.
        var best = (bpm: centre, phase: Double(start), score: -1.0)
        var b = centre * 0.96
        while b <= centre * 1.04 {
            let (ph, sc) = bestPhase(b)
            if sc > best.score { best = (b, ph, sc) }
            b += 0.05
        }
        let coarse = best.bpm
        b = coarse - 0.06
        while b <= coarse + 0.06 {
            let (ph, sc) = bestPhase(b)
            if sc > best.score { best = (b, ph, sc) }
            b += 0.005
        }
        let p = 60 * fps / best.bpm
        // Beat 1: the position in the bar with the most low end.
        var down = 0, downScore = -Float.infinity
        for k in 0..<max(1, beatsPerBar) {
            var s: Float = 0, t = best.phase + Double(k) * p
            while t < Double(end) { let f = Int(t.rounded()); if f >= 0, f < n { s += low[f] * 2 + onset[f] }; t += p * Double(beatsPerBar) }
            if s > downScore { downScore = s; down = k }
        }
        // Up to two bars of click before the first hit (soft intros), never before the recording starts.
        var first = best.phase
        var added = 0
        while added < beatsPerBar * 2, first - p >= 0, first - p >= Double(start) - p * Double(beatsPerBar * 2) {
            first -= p; added += 1
        }
        down = ((down + added) % beatsPerBar + beatsPerBar) % beatsPerBar
        return BeatGrid(bpm: (best.bpm * 100).rounded() / 100, foundBPM: (best.bpm * 100).rounded() / 100,
                        first: max(0, frameTime(Int(first.rounded()))), last: frameTime(end) + 0.05,
                        downbeat: down, beatsPerBar: beatsPerBar, fromDrums: false)
    }

    /// When a frame's onset happened: frames are analysed over a window, and a hit shows most in its middle.
    static func frameTime(_ f: Int) -> Double { (Double(f * hop) + Double(fftSize) / 2) / rate }

    /// The file as mono samples at the analysis rate.
    static func monoSamples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else { return [] }
        var out: [Float] = []
        out.reserveCapacity(Int(file.duration * rate) + 1024)
        let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: 32_768)!
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 32_768)!
        var done = false
        while true {
            outBuf.frameLength = 0
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, status in
                if done { status.pointee = .endOfStream; return nil }
                do {
                    try file.read(into: inBuf)
                } catch { done = true; status.pointee = .endOfStream; return nil }
                if inBuf.frameLength == 0 { done = true; status.pointee = .endOfStream; return nil }
                status.pointee = .haveData
                return inBuf
            }
            if let err { throw err }
            out.append(contentsOf: UnsafeBufferPointer(start: outBuf.floatChannelData![0], count: Int(outBuf.frameLength)))
            if status == .endOfStream || status == .error || outBuf.frameLength == 0 { break }
        }
        return out
    }

    /// Spectral flux per frame (normalised), and the same for the low end only (below about 150 Hz).
    static func onsets(_ x: [Float]) -> ([Float], [Float]) {
        let n = fftSize, half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        guard x.count > n, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return ([], []) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        let lowBins = max(2, Int(150 / (rate / Double(n))))
        let count = (x.count - n) / hop
        var flux = [Float](repeating: 0, count: count), lowFlux = [Float](repeating: 0, count: count)
        var prev = [Float](repeating: 0, count: half), mag = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: n)
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        x.withUnsafeBufferPointer { xp in
            for f in 0..<count {
                vDSP_vmul(xp.baseAddress! + f * hop, 1, window, 1, &frame, 1, vDSP_Length(n))
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        frame.withUnsafeBufferPointer { fp in
                            fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvabs(&split, 1, &mag, 1, vDSP_Length(half))
                    }
                }
                var s: Float = 0, sl: Float = 0
                for b in 1..<half {
                    let v = log1pf(mag[b] * 10)
                    let d = v - prev[b]
                    if d > 0 { s += d; if b < lowBins { sl += d } }
                    prev[b] = v
                }
                flux[f] = s; lowFlux[f] = sl
            }
        }
        return (normalise(flux), normalise(lowFlux))
    }

    /// Minus a running average (about half a second), no negatives, divided by the spread.
    private static func normalise(_ v: [Float]) -> [Float] {
        let w = Int(fps * 0.5)
        var out = [Float](repeating: 0, count: v.count)
        var sum: Float = 0
        for i in 0..<v.count {
            sum += v[i]
            if i >= w { sum -= v[i - w] }
            out[i] = max(0, v[i] - sum / Float(min(i + 1, w)))
        }
        var mean: Float = 0, sd: Float = 0
        vDSP_normalize(out, 1, nil, 1, &mean, &sd, vDSP_Length(out.count))
        guard sd > 0 else { return out }
        return out.map { $0 / sd }
    }

    /// Frames per beat: the strongest repeat between 50 and 200 BPM, leaning towards the song's BPM (or 110).
    private static func tempoPeriod(_ o: [Float], hint: Double?) -> Double {
        let minLag = Int(fps * 60 / 200), maxLag = Int(fps * 60 / 50)
        let centre = hint ?? 110, spread = hint == nil ? 1.0 : 0.4       // in octaves
        var best = Double(minLag), bestScore = -Double.infinity
        // Autocorrelation up to four periods out, so a beat's multiples (bars, half bars) back it up.
        let longest = min(o.count - 1, maxLag * 4 + 2)
        var ac = [Double](repeating: 0, count: longest + 1)
        o.withUnsafeBufferPointer { p in
            for lag in minLag...longest where lag < o.count {
                var r: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &r, vDSP_Length(o.count - lag))
                ac[lag] = Double(r) / Double(o.count - lag)
            }
        }
        var scores = [Double](repeating: 0, count: maxLag + 2)
        for lag in minLag...maxLag {
            var s = 0.0
            for k in 1...4 where k * lag <= longest {          // the best of each multiple's neighbourhood
                let c = k * lag
                s += (max(ac[c], c > 0 ? ac[c - 1] : 0, c < longest ? ac[c + 1] : 0)) / Double(k)
            }
            let bpm = 60 * fps / Double(lag)
            scores[lag] = s * exp(-0.5 * pow(log2(bpm / centre) / spread, 2))
        }
        for lag in minLag...maxLag where scores[lag] > bestScore { bestScore = scores[lag]; best = Double(lag) }
        let l = Int(best)                                                    // a little more precise in between frames
        if l > minLag, l < maxLag {
            let a = scores[l - 1], b = scores[l], c = scores[l + 1], d = a - 2 * b + c
            if d < 0 { best += 0.5 * (a - c) / d }
        }
        return best
    }
}

private extension AVAudioFile {
    var duration: Double { Double(length) / fileFormat.sampleRate }
}
