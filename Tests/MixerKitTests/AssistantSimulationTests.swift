import XCTest
@testable import MixerKit

/// The stress test's simulated console, fed with noise at scripted levels through the real loudness meter.
final class AssistantSimulationTests: XCTestCase {
    struct Source { var level: (Double) -> Double? }    // dBFS of the noise at time t (nil = silence)

    func run(_ channels: [AssistantSimulation.Channel], _ sources: [Int: Source], events: [AssistantSimulation.Event],
             seconds: Double, room: RoomLimitSettings = RoomLimitSettings(), roomLevel: ((Double) -> Double)? = nil)
    -> AssistantSimulation {
        let rate = 8000.0, block = 800
        var sim = AssistantSimulation(settings: AutoMixSettings(), room: room, channels: channels, events: events)
        var meters = Dictionary(uniqueKeysWithValues: channels.map { ($0.number, LoudnessMeter(sampleRate: rate)) })
        var seed: UInt32 = 1
        var buf = [Float](repeating: 0, count: block)
        var t = 0.0
        while t < seconds {
            var levels: [Int: AssistantSimulation.Level] = [:]
            for c in channels {
                let db = sources[c.number]?.level(t)
                for k in 0..<block {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let n = Float(Int32(bitPattern: seed)) / Float(Int32.max)
                    let hiss = n * 0.0003                                    // -70 dBFS-ish
                    let a = db.map { Float(pow(10, $0 / 20) * 1.7) } ?? 0     // noise at about `db` LUFS
                    buf[k] = hiss + n * a
                }
                meters[c.number]!.process(buf)
                let m = meters[c.number]!
                levels[c.number] = .init(momentary: m.momentary, shortTerm: m.steady, noiseFloor: m.noiseFloor)
            }
            t += 0.1
            sim.step(dt: 0.1, levels: levels, roomLevel: roomLevel?(t))
        }
        return sim
    }

    func testStressEvents() {
        let channels: [AssistantSimulation.Channel] = [
            .init(number: 1, name: "Lead", role: .leadVocal), .init(number: 2, name: "Alto", role: .vocal),
            .init(number: 3, name: "Guitar", role: .instrument), .init(number: 4, name: "Keys", role: .instrument),
            .init(number: 5, name: "Pastor", role: .speech), .init(number: 6, name: "Spare mic", role: .vocal),
        ]
        let sources: [Int: Source] = [
            1: Source { t in (50...50.4).contains(t) ? -13 : -28 },                // a hit at 50 s
            2: Source { t in (30..<70).contains(t) ? -26 : (75..<118).contains(t) ? -28 : -34 },   // closer to the mic when leading                // 8 dB louder for 40 s
            3: Source { t in -32 + 6 * min(1, max(0, (t - 20) / 80)) },          // creeps up 6 dB from 20 to 100 s
            4: Source { _ in -34 },
            5: Source { t in t >= 120 ? -26 : nil },                             // speaks over the band from 120 s
            6: Source { _ in -58 },                                              // hears only the band (bleed), about 30 dB down
        ]
        let events: [AssistantSimulation.Event] = [
            .init(id: "alto", kind: .level, title: "Alto louder", channels: [2], start: 30, end: 70, amount: 8),
            .init(id: "creep", kind: .creep, title: "Guitar creeps up", channels: [3], start: 20, end: 100, amount: 6),
            .init(id: "hit", kind: .transient, title: "Drum hit on the lead mic", channels: [1], start: 50, end: 50.4),
            .init(id: "touch", kind: .manualTouch, title: "Someone moves Keys", channels: [4], start: 60, end: 60, amount: -4),
            .init(id: "spare", kind: .openMic, title: "Spare mic (band bleed only)", channels: [6], start: 0, end: 160),
            .init(id: "leader", kind: .leadSinger, title: "Alto leads from 75 s", channels: [2], start: 75, end: 118),
            .init(id: "speech", kind: .speechOverMusic, title: "Pastor over the band", channels: [5], start: 120, end: 160),
        ]
        let sim = run(channels, sources, events: events, seconds: 160)
        let results = sim.score(events)
        for r in results { print(r.passed ? "PASS" : "FAIL", r.title, "—", r.expected, "→", r.actual) }
        for id in ["alto", "creep", "hit", "touch", "spare", "leader", "speech", "range", "speed"] {
            XCTAssertTrue(results.first { $0.id == id }?.passed ?? false, id)
        }
    }

    func testRoomLimit() {
        var room = RoomLimitSettings(); room.enabled = true; room.limit = 92; room.maxCut = 6
        let channels: [AssistantSimulation.Channel] = [.init(number: 1, name: "Band", role: .instrument)]
        let events: [AssistantSimulation.Event] = [
            .init(id: "room", kind: .roomLoud, title: "Band gets loud", channels: [], start: 20, end: 60, amount: 6),
        ]
        let sim = run(channels, [1: Source { _ in -20 }], events: events, seconds: 120, room: room,
                      roomLevel: { t in (20..<60).contains(t) ? 96 : 88 })
        let r = sim.score(events).first { $0.id == "room" }!
        print(r.passed ? "PASS" : "FAIL", r.title, "—", r.expected, "→", r.actual)
        XCTAssertTrue(r.passed)
    }
}
