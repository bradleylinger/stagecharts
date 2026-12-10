import Foundation

/// Loudness of one audio channel as broadcasters measure it (ITU-R BS.1770 K-weighting, LUFS): momentary
/// (last 400 ms) and short-term (last 3 s), updated every 100 ms block, plus the peak and a slow noise floor.
public struct LoudnessMeter: Sendable {
    public private(set) var momentary: Double = -120
    public private(set) var shortTerm: Double = -120
    /// Short-term loudness that a short loud hit (a drum fill, a bumped mic) barely moves: each 100 ms block counts
    /// as at most 6 dB over the typical block of the last 3 s. What the mix assistant rides faders from.
    public private(set) var steady: Double = -120
    /// Peak sample level of the last block, dBFS.
    public private(set) var peak: Double = -120
    /// The quietest the channel gets (drops at once, creeps up 3 dB a minute): what it sounds like with nobody
    /// playing, e.g. a vocal mic hearing the band. Starts low, so a pad held from the start still counts as playing.
    public private(set) var noiseFloor: Double = -70

    private var f1: Biquad, f2: Biquad
    private let blockSize: Int
    private var blockSum = 0.0, blockCount = 0, blockPeak: Float = 0
    private var blocks: [Double] = []        // mean square per 100 ms block, newest last (up to 30)

    public init(sampleRate: Double) {
        (f1, f2) = Biquad.kWeighting(sampleRate: sampleRate)
        blockSize = max(1, Int(sampleRate / 10))
    }

    /// Feeds samples; returns true when a 100 ms block finished (values updated).
    @discardableResult
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        var finished = false
        for s in samples {
            let y = f2.run(f1.run(Double(s)))
            blockSum += y * y
            blockPeak = max(blockPeak, abs(s))
            blockCount += 1
            if blockCount == blockSize { endBlock(); finished = true }
        }
        return finished
    }

    public mutating func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { _ = process($0) }
    }

    private mutating func endBlock() {
        blocks.append(blockSum / Double(blockCount))
        if blocks.count > 30 { blocks.removeFirst(blocks.count - 30) }
        momentary = Self.lufs(blocks.suffix(4))
        shortTerm = Self.lufs(blocks[...])
        let typical = blocks.sorted()[blocks.count / 2]
        let cap = typical * 3.981                        // +6 dB
        steady = Self.lufs(blocks.map { min($0, cap) })
        peak = blockPeak > 0 ? 20 * log10(Double(blockPeak)) : -120
        if momentary < noiseFloor { noiseFloor = max(momentary, -120) } else { noiseFloor += 0.005 }   // 0.05 dB/s
        blockSum = 0; blockCount = 0; blockPeak = 0
    }

    static func lufs<C: Collection>(_ ms: C) -> Double where C.Element == Double {
        guard !ms.isEmpty else { return -120 }
        let mean = ms.reduce(0, +) / Double(ms.count)
        return mean > 1e-12 ? -0.691 + 10 * log10(mean) : -120
    }
}

struct Biquad: Sendable {
    var b0, b1, b2, a1, a2: Double
    var z1 = 0.0, z2 = 0.0

    mutating func run(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    /// The two BS.1770 filters (head shelf, then RLB high-pass) for any sample rate.
    static func kWeighting(sampleRate fs: Double) -> (Biquad, Biquad) {
        var f0 = 1681.974450955533, q = 0.7071752369554196
        let g = 3.999843853973347
        var k = tan(Double.pi * f0 / fs)
        let vh = pow(10, g / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                           a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        f0 = 38.13547087602444; q = 0.5003270373238773
        k = tan(Double.pi * f0 / fs)
        a0 = 1 + k / q + k * k
        let hp = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        return (shelf, hp)
    }
}
