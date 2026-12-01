import Foundation
import AVFoundation

/// The pad's sound.
enum PadPatch: String, CaseIterable, Identifiable {
    case warm, bright, shimmer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .warm: return "Warm"
        case .bright: return "Bright"
        case .shimmer: return "Shimmer"
        }
    }
}

/// Which notes the pad holds.
enum PadChord: String, CaseIterable, Identifiable {
    case open, triad
    var id: String { rawValue }
    var title: String { self == .open ? "Root and fifth (fits any chord)" : "Major or minor, from the key" }
}

/// The pad's sound: a built-in synth sound or a pad pack the player loaded.
enum PadSound: Hashable, Identifiable {
    case synth(PadPatch), pack(String)
    init(raw: String) {
        if raw.hasPrefix("pack:") { self = .pack(String(raw.dropFirst(5))) } else { self = .synth(PadPatch(rawValue: raw) ?? .warm) }
    }
    var raw: String {
        switch self {
        case .synth(let p): return p.rawValue
        case .pack(let n): return "pack:" + n
        }
    }
    var id: String { raw }
    var title: String {
        switch self {
        case .synth(let p): return p.title
        case .pack(let n): return n
        }
    }
}

/// A pad recording decoded into memory and made to loop smoothly: the end is crossfaded into the start.
final class PadLoop: @unchecked Sendable {
    let left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    let frames: Int
    let rate: Double

    private init(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int, rate: Double) {
        self.left = left; self.right = right; self.frames = frames; self.rate = rate
    }
    deinit { left.deallocate(); right.deallocate() }

    struct LoadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Decodes up to `maxSeconds` (plus the crossfade) and levels it so every pack plays at about the same volume.
    static func load(_ url: URL, maxSeconds: Double = 90) throws -> PadLoop {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let rate = format.sampleRate
        let wanted = min(Int(file.length), Int(rate * (maxSeconds + 3)))
        guard wanted >= Int(rate * 2) else { throw LoadError(message: "\(url.lastPathComponent) is shorter than 2 seconds.") }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(wanted)) else {
            throw LoadError(message: "Couldn't read \(url.lastPathComponent).")
        }
        try file.read(into: buffer, frameCount: AVAudioFrameCount(wanted))
        guard let data = buffer.floatChannelData else { throw LoadError(message: "Couldn't read \(url.lastPathComponent).") }
        let n = Int(buffer.frameLength)
        let inL = data[0], inR = format.channelCount > 1 ? data[1] : data[0]
        let fade = min(Int(rate * 3), n / 4)
        let count = n - fade
        let l = UnsafeMutablePointer<Float>.allocate(capacity: count), r = UnsafeMutablePointer<Float>.allocate(capacity: count)
        l.initialize(from: inL, count: count); r.initialize(from: inR, count: count)
        // Equal-power crossfade: the loop's last sample runs straight on into what followed it in the file.
        for i in 0..<fade {
            let t = Float(i) / Float(fade), a = t.squareRoot(), b = (1 - t).squareRoot()
            l[i] = inL[i] * a + inL[count + i] * b
            r[i] = inR[i] * a + inR[count + i] * b
        }
        var sum: Double = 0, peak: Float = 0
        for i in 0..<count {
            sum += Double(l[i] * l[i] + r[i] * r[i]); peak = max(peak, abs(l[i]), abs(r[i]))
        }
        let rms = Float((sum / Double(count * 2)).squareRoot())
        if rms > 1e-5 {
            let g = min(0.2 / rms, 0.95 / max(peak, 1e-5))
            for i in 0..<count { l[i] *= g; r[i] *= g }
        }
        return PadLoop(left: l, right: r, frames: count, rate: rate)
    }
}

/// The pad: generated (detuned additive oscillators on the key's root, fifth and octaves, plus the third when
/// asked, a gentle low-pass and a small reverb) or a loaded recording. A key or sound change starts a new layer
/// that fades in while the old one fades out. Settings come from the main thread as plain values; layers live
/// only on the audio thread.
final class PadSynth: @unchecked Sendable {
    // MARK: Set from the main thread
    var on = false
    var volume: Float = 0.6
    var chord: PadChord = .open
    var fadeSeconds: Double = 4
    /// What to move to: set these, then bump `requestSerial`. `requestLoop` is an unretained `PadLoop` (nil = synth
    /// `requestPatch`); the main thread keeps it alive while `isUsing` says so. `requestPitch` shifts a recording.
    var requestRoot = 0
    var requestMinor = false
    var requestPatch: PadPatch = .warm
    var requestLoop: UnsafeMutableRawPointer?
    var requestPitch: Double = 1
    var requestSerial = 0
    /// True while anything is still sounding (so the engine isn't stopped mid-fade).
    private(set) var audible = false

    // MARK: Audio thread
    private struct Layer {
        var root = 0, minor = false
        var patch: PadPatch = .warm
        var loop: UnsafeMutableRawPointer?
        var pitch: Double = 1, position: Double = 0
        var gain: Float = 0, target: Float = 0
        var active = false
        var lpL: Float = 0, lpR: Float = 0
    }
    private static let maxLayers = 3, oscPerLayer = 16, tableSize = 4096
    private var layers = [Layer](repeating: Layer(), count: maxLayers)
    private let phases = UnsafeMutablePointer<Double>.allocate(capacity: maxLayers * oscPerLayer)
    /// The recording each layer plays (read by the main thread before it frees one).
    private let loopsInUse = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxLayers)
    private var seenSerial = 0
    private var master: Float = 0                    // fades the whole pad in and out with `on`
    private let tables: [PadPatch: UnsafeMutablePointer<Float>]
    private let reverb = Reverb()
    let scratchL = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    let scratchR = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private let layerL = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private let layerR = UnsafeMutablePointer<Float>.allocate(capacity: 8192)

    init() {
        phases.initialize(repeating: 0, count: Self.maxLayers * Self.oscPerLayer)
        loopsInUse.initialize(repeating: nil, count: Self.maxLayers)
        func table(_ harmonics: [Float]) -> UnsafeMutablePointer<Float> {
            let t = UnsafeMutablePointer<Float>.allocate(capacity: Self.tableSize + 1)
            let norm = harmonics.reduce(0, +)
            for i in 0...Self.tableSize {
                let x = Double(i) / Double(Self.tableSize) * 2 * .pi
                t[i] = harmonics.enumerated().reduce(Float(0)) { $0 + $1.element * Float(sin(x * Double($1.offset + 1))) } / norm
            }
            return t
        }
        tables = [.warm: table([1, 0.3, 0.08]),
                  .bright: table([1, 0.5, 0.33, 0.25, 0.2, 0.16, 0.12, 0.1]),
                  .shimmer: table([1, 0.4, 0.15, 0.08])]
    }

    /// Main thread: whether a recording may still be played (requested, or in a layer), so it mustn't be freed yet.
    func isUsing(_ loop: UnsafeMutableRawPointer) -> Bool {
        if requestLoop == loop || seenSerial != requestSerial { return true }
        return (0..<Self.maxLayers).contains { loopsInUse[$0] == loop }
    }

    /// (semitones above the key's root in the pad's middle octave, level) for the notes held.
    private func tones(minor: Bool, patch: PadPatch) -> [(Double, Float)] {
        var t: [(Double, Float)] = [(-12, 0.55), (0, 0.6), (7, 0.42), (12, 0.38)]
        if chord == .triad { t.append((minor ? 15 : 16, 0.28)) }
        if patch == .shimmer { t += [(24, 0.16), (31, 0.1)] }
        return t
    }

    private static func ramp(_ v: inout Float, to target: Float, step: Float) {
        v += v < target ? min(step, target - v) : -min(step, v - target)
    }

    /// Renders `frames` of pad (stereo) into `scratchL` / `scratchR`.
    func render(frames: Int, rate: Double) {
        memset(scratchL, 0, frames * 4); memset(scratchR, 0, frames * 4)
        defer { for i in 0..<Self.maxLayers { loopsInUse[i] = layers[i].active ? layers[i].loop : nil } }
        // A new key or sound: the quietest layer becomes the new one; every other layer fades out.
        if requestSerial != seenSerial {
            let root = requestRoot, minor = requestMinor, patch = requestPatch, loop = requestLoop, pitch = requestPitch
            seenSerial = requestSerial
            let same = { (l: Layer) in l.active && l.target > 0 && l.root == root && l.minor == minor && l.loop == loop
                && (loop != nil || l.patch == patch) }
            if !layers.contains(where: same) {
                for i in layers.indices { layers[i].target = 0 }
                let slot = layers.indices.min { (layers[$0].active ? layers[$0].gain : -1) < (layers[$1].active ? layers[$1].gain : -1) }!
                layers[slot] = Layer(root: root, minor: minor, patch: patch, loop: loop, pitch: pitch, gain: 0, target: 1, active: true)
                for k in 0..<Self.oscPerLayer { phases[slot * Self.oscPerLayer + k] = Double(k) * 0.137 }
            }
        }
        let fadeStep = Float(1 / max(0.05, fadeSeconds) / rate)
        let masterStep = Float(1 / 1.5 / rate)               // on/off: 1.5 s
        let masterTarget: Float = on ? 1 : 0
        if !on && master <= 0 {
            for i in layers.indices { layers[i].active = false; layers[i].gain = 0 }
            audible = reverb.tail > 0
            if audible { reverb.process(scratchL, scratchR, frames: frames, rate: rate) }
            return
        }
        audible = true
        let level = volume * volume
        // Synth layers go through the reverb; recordings already have their own space.
        for li in layers.indices where layers[li].active && layers[li].loop == nil {
            renderSynth(&layers[li], slot: li, frames: frames, rate: rate, fadeStep: fadeStep, masterStep: masterStep,
                        masterTarget: masterTarget, gain: 0.38 * level)
        }
        reverb.process(scratchL, scratchR, frames: frames, rate: rate)
        for li in layers.indices where layers[li].active && layers[li].loop != nil {
            renderLoop(&layers[li], frames: frames, rate: rate, fadeStep: fadeStep, masterStep: masterStep,
                       masterTarget: masterTarget, gain: 1.4 * level)
        }
        for li in layers.indices where layers[li].active && layers[li].gain <= 0 && layers[li].target == 0 {
            layers[li].active = false
        }
        // Master ramp for this buffer (each layer above ran it from the same start).
        for _ in 0..<frames { Self.ramp(&master, to: masterTarget, step: masterStep) }
    }

    private func renderSynth(_ layer: inout Layer, slot: Int, frames: Int, rate: Double, fadeStep: Float,
                             masterStep: Float, masterTarget: Float, gain: Float) {
        guard let table = tables[layer.patch] else { return }
        memset(layerL, 0, frames * 4); memset(layerR, 0, frames * 4)
        let size = Double(Self.tableSize)
        // The root sits between A2 and G#3 so every key's pad is in the same register.
        let midi = 45 + ((layer.root - 9 + 12) % 12)
        for (n, (semi, level)) in tones(minor: layer.minor, patch: layer.patch).enumerated() where n * 2 + 1 < Self.oscPerLayer {
            let f = 440 * pow(2, (Double(midi) + semi - 69) / 12)
            for d in 0..<2 {
                let inc = f * pow(2, (d == 0 ? -4.0 : 4.0) / 1200) / rate * size
                let pi = slot * Self.oscPerLayer + n * 2 + d
                var ph = phases[pi]
                let panL: Float = (d == 0 ? 0.8 : 0.45) * level, panR: Float = (d == 0 ? 0.45 : 0.8) * level
                for i in 0..<frames {
                    let idx = Int(ph)
                    let s = table[idx] + (table[idx + 1] - table[idx]) * Float(ph - Double(idx))
                    layerL[i] += s * panL
                    layerR[i] += s * panR
                    ph += inc
                    if ph >= size { ph -= size }
                }
                phases[pi] = ph
            }
        }
        // Low-pass (softer for Warm), then the layer's fade and the master fade.
        let cutoff: Double = layer.patch == .warm ? 1600 : layer.patch == .bright ? 4500 : 6000
        let a = Float(1 - exp(-2 * .pi * cutoff / rate))
        var g = layer.gain, m = master, lpL = layer.lpL, lpR = layer.lpR
        for i in 0..<frames {
            lpL += a * (layerL[i] - lpL); lpR += a * (layerR[i] - lpR)
            let v = g * m * gain
            scratchL[i] += lpL * v; scratchR[i] += lpR * v
            Self.ramp(&g, to: layer.target, step: fadeStep)
            Self.ramp(&m, to: masterTarget, step: masterStep)
        }
        layer.gain = g; layer.lpL = lpL; layer.lpR = lpR
    }

    private func renderLoop(_ layer: inout Layer, frames: Int, rate: Double, fadeStep: Float,
                            masterStep: Float, masterTarget: Float, gain: Float) {
        guard let raw = layer.loop else { return }
        let loop = Unmanaged<PadLoop>.fromOpaque(raw).takeUnretainedValue()
        let n = loop.frames
        let step = loop.rate / rate * layer.pitch
        var pos = layer.position, g = layer.gain, m = master
        for i in 0..<frames {
            let idx = Int(pos), next = idx + 1 < n ? idx + 1 : 0
            let frac = Float(pos - Double(idx))
            let l = loop.left[idx] + (loop.left[next] - loop.left[idx]) * frac
            let r = loop.right[idx] + (loop.right[next] - loop.right[idx]) * frac
            let v = g * m * gain
            scratchL[i] += l * v; scratchR[i] += r * v
            pos += step
            if pos >= Double(n) { pos -= Double(n) }
            Self.ramp(&g, to: layer.target, step: fadeStep)
            Self.ramp(&m, to: masterTarget, step: masterStep)
        }
        layer.position = pos; layer.gain = g
    }
}

/// A small Freeverb-style reverb (4 combs + 2 all-passes per side), mixed in at a fixed amount.
private final class Reverb {
    private static let combs = [1116, 1188, 1277, 1356], allpasses = [556, 441], spread = 23
    private var lines: [UnsafeMutablePointer<Float>] = []
    private var lengths: [Int] = []
    private var pos: [Int] = []
    private var filt: [Float] = []
    private var rate: Double = 0
    /// Samples of tail still ringing after the input went quiet.
    private(set) var tail = 0

    private func setUp(_ r: Double) {
        lines.forEach { $0.deallocate() }
        rate = r
        let scale = r / 44100
        lengths = []
        for side in 0..<2 {
            for c in Self.combs + Self.allpasses { lengths.append(max(1, Int(Double(c + side * Self.spread) * scale))) }
        }
        lines = lengths.map { n in let p = UnsafeMutablePointer<Float>.allocate(capacity: n); p.initialize(repeating: 0, count: n); return p }
        pos = [Int](repeating: 0, count: lengths.count)
        filt = [Float](repeating: 0, count: lengths.count)
    }

    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int, rate r0: Double) {
        if r0 != rate { setUp(r0) }
        let feedback: Float = 0.86, damp: Float = 0.25, wet: Float = 0.35
        let per = Self.combs.count + Self.allpasses.count
        var loud = false
        for i in 0..<frames {
            for side in 0..<2 {
                let x = (side == 0 ? l[i] : r[i]) * 0.3
                if abs(x) > 1e-5 { loud = true }
                var out: Float = 0
                for c in 0..<Self.combs.count {
                    let k = side * per + c
                    let y = lines[k][pos[k]]
                    filt[k] = y * (1 - damp) + filt[k] * damp
                    lines[k][pos[k]] = x + filt[k] * feedback
                    pos[k] += 1; if pos[k] >= lengths[k] { pos[k] = 0 }
                    out += y
                }
                for a in 0..<Self.allpasses.count {
                    let k = side * per + Self.combs.count + a
                    let b = lines[k][pos[k]]
                    lines[k][pos[k]] = out + b * 0.5
                    out = b - out
                    pos[k] += 1; if pos[k] >= lengths[k] { pos[k] = 0 }
                }
                if side == 0 { l[i] += out * wet } else { r[i] += out * wet }
            }
        }
        tail = loud ? Int(rate * 3) : max(0, tail - frames)
    }
}
