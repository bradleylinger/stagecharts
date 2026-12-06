import Foundation

// Room level for the house mix: an A-weighted sound level meter (like a handheld SPL meter set to A, Slow-ish)
// and a limiter that pulls the console's main fader down when the room gets louder than a set limit.

extension Biquad {
    /// IEC 61672 A-weighting as three biquads (two high-pass pairs and a low-pass pair), via the bilinear
    /// transform, normalised to 0 dB at 1 kHz. Within 0.1 dB up to 4 kHz; a little low above 8 kHz.
    static func aWeighting(sampleRate fs: Double) -> [Biquad] {
        let f1 = 20.598997, f2 = 107.65265, f3 = 737.86223, f4 = 12194.217
        let w1 = 2 * .pi * f1, w2 = 2 * .pi * f2, w3 = 2 * .pi * f3, w4 = 2 * .pi * f4
        let k = 2 * fs
        /// H(s) = (b0 s² + b1 s + b2) / (a0 s² + a1 s + a2) → digital biquad.
        func bilinear(_ b: (Double, Double, Double), _ a: (Double, Double, Double)) -> Biquad {
            let k2 = k * k
            let B0 = b.0 * k2 + b.1 * k + b.2, B1 = 2 * (b.2 - b.0 * k2), B2 = b.0 * k2 - b.1 * k + b.2
            let A0 = a.0 * k2 + a.1 * k + a.2, A1 = 2 * (a.2 - a.0 * k2), A2 = a.0 * k2 - a.1 * k + a.2
            return Biquad(b0: B0 / A0, b1: B1 / A0, b2: B2 / A0, a1: A1 / A0, a2: A2 / A0)
        }
        var sections = [
            bilinear((1, 0, 0), (1, 2 * w1, w1 * w1)),             // s² / (s + w1)²
            bilinear((1, 0, 0), (1, w2 + w3, w2 * w3)),            // s² / ((s + w2)(s + w3))
            bilinear((0, 0, 1), (1, 2 * w4, w4 * w4)),             // 1 / (s + w4)²
        ]
        let g = magnitude(sections, at: 1000, sampleRate: fs)
        if g > 0 { sections[0].b0 /= g; sections[0].b1 /= g; sections[0].b2 /= g }
        return sections
    }

    /// Gain of a chain of biquads at `f` Hz (linear).
    static func magnitude(_ chain: [Biquad], at f: Double, sampleRate fs: Double) -> Double {
        let w = 2 * .pi * f / fs
        var g = 1.0
        for q in chain {
            // H(e^jw) = (b0 + b1 e^-jw + b2 e^-2jw) / (1 + a1 e^-jw + a2 e^-2jw)
            let nr = q.b0 + q.b1 * cos(w) + q.b2 * cos(2 * w), ni = -(q.b1 * sin(w) + q.b2 * sin(2 * w))
            let dr = 1 + q.a1 * cos(w) + q.a2 * cos(2 * w), di = -(q.a1 * sin(w) + q.a2 * sin(2 * w))
            g *= sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
        }
        return g
    }
}

/// A-weighted level of a room microphone in dBFS. Add the microphone's calibration (dB SPL at 0 dBFS) for dBA.
public struct RoomLevelMeter: Sendable {
    /// Last second (roughly a meter's "Slow" reading).
    public private(set) var fast: Double = -120
    /// Average over the last `window` seconds (what the limiter works from).
    public private(set) var average: Double = -120

    private var filters: [Biquad]
    private let blockSize: Int
    private let windowBlocks: Int
    private var blockSum = 0.0, blockCount = 0
    private var blocks: [Double] = []

    public init(sampleRate: Double, window: Double = 3) {
        filters = Biquad.aWeighting(sampleRate: sampleRate)
        blockSize = max(1, Int(sampleRate / 10))
        windowBlocks = max(10, Int(window * 10))
    }

    @discardableResult
    public mutating func process(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        var finished = false
        for s in samples {
            var y = Double(s)
            for i in filters.indices { y = filters[i].run(y) }
            blockSum += y * y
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
        if blocks.count > windowBlocks { blocks.removeFirst(blocks.count - windowBlocks) }
        fast = Self.db(blocks.suffix(10))
        average = Self.db(blocks[...])
        blockSum = 0; blockCount = 0
    }

    /// dBFS of a mean square, where a full-scale sine reads 0 (the usual SPL-meter convention, +3 dB over RMS).
    static func db<C: Collection>(_ ms: C) -> Double where C.Element == Double {
        guard !ms.isEmpty else { return -120 }
        let mean = ms.reduce(0, +) / Double(ms.count)
        return mean > 1e-14 ? 10 * log10(mean * 2) : -120
    }
}

public struct RoomLimitSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// Keep the room under this (dBA, averaged over a few seconds).
    public var limit: Double = 92
    /// Furthest the main fader is pulled down from where you set it (dB).
    public var maxCut: Double = 6
    /// Pull-down speed while too loud, and the slower speed back up (dB per second).
    public var downSpeed: Double = 0.5
    public var upSpeed: Double = 0.2
    /// Only head back up once the room has been this far under the limit (dB) for `recoverAfter` seconds.
    public var margin: Double = 3
    public var recoverAfter: Double = 8
    public init() {}
}

/// Moves one fader (the main) down when the room is over the limit and back toward where you set it when it's
/// comfortably under. It never raises the fader above your setting.
public struct RoomLimiter: Sendable {
    public var settings: RoomLimitSettings
    private var underFor: Double = 0

    public init(settings: RoomLimitSettings) { self.settings = settings }

    public enum State: Equatable, Sendable { case under, limiting, recovering, atMostCut }

    /// One step: `level` is the room now (dBA, averaged), `fader` and `home` the main fader now and where you set it
    /// (dB). Returns the new fader level when it should move, and what it's doing.
    public mutating func step(level: Double, fader: Double, home: Double, dt: Double) -> (move: Double?, state: State) {
        let s = settings
        let floor = home - s.maxCut
        if level > s.limit {
            underFor = 0
            guard fader > floor + 0.001 else { return (nil, .atMostCut) }
            return (Self.round(max(floor, fader - s.downSpeed * dt)), .limiting)
        }
        if level < s.limit - s.margin { underFor += dt } else { underFor = 0 }
        guard fader < home - 0.001 else { return (nil, .under) }
        guard underFor >= s.recoverAfter else { return (nil, .recovering) }
        // Up only as far as keeps the room under the limit, judging by how much quieter it is now.
        let room = s.limit - s.margin - level
        let next = min(home, fader + s.upSpeed * dt, fader + max(0, room))
        return next > fader + 0.01 ? (Self.round(next), .recovering) : (nil, .recovering)
    }

    static func round(_ db: Double) -> Double { (db * 100).rounded() / 100 }
}
