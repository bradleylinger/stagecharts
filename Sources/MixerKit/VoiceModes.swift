import Foundation

/// Whether someone is talking or singing into each vocal mic, from a sound classifier's readings (how sure it is
/// that a stretch of the mic's sound is speech, and that it's singing). A mic counts as talking after a few seconds of
/// clear speech, and goes back to singing once singing is heard again or the talking has stopped for a while, so a
/// spoken line in a song or a pause between sentences doesn't flip it.
public struct VoiceModes: Sendable {
    public struct Reading: Sendable, Equatable {
        public var time: Double         // when the stretch ended (seconds)
        public var speech: Double       // 0…1
        public var singing: Double      // 0…1 (singing or choir)
        public init(time: Double, speech: Double, singing: Double) {
            self.time = time; self.speech = speech; self.singing = singing
        }
    }

    /// Readings in a row of clear speech before a mic counts as talking (about 3 s with 1.5 s readings every 0.75 s).
    public static let toTalk = 3
    public static let speech = 0.5
    /// Back to singing: this many readings in a row of singing, or of no speech at all.
    public static let toSing = 3
    public static let sung = 0.3
    public static let toStop = 8                    // about 6 s without talking
    public static let noSpeech = 0.15

    public private(set) var talking: Set<Int> = []
    private var speechRun: [Int: Int] = [:]
    private var singRun: [Int: Int] = [:]
    private var quietRun: [Int: Int] = [:]

    public init() {}

    /// A new reading for a mic.
    public mutating func add(_ r: Reading, for channel: Int) {
        speechRun[channel] = r.speech >= Self.speech ? (speechRun[channel] ?? 0) + 1 : 0
        singRun[channel] = r.singing >= Self.sung && r.speech < Self.speech ? (singRun[channel] ?? 0) + 1 : 0
        quietRun[channel] = r.speech < Self.noSpeech ? (quietRun[channel] ?? 0) + 1 : 0
        if talking.contains(channel) {
            if (singRun[channel] ?? 0) >= Self.toSing || (quietRun[channel] ?? 0) >= Self.toStop { talking.remove(channel) }
        } else if (speechRun[channel] ?? 0) >= Self.toTalk {
            talking.insert(channel)
        }
    }

    /// The role a channel mixes as now: a vocal or lead vocal mic someone's talking into mixes as speech.
    public func role(_ role: AutoMixRole?, channel: Int) -> AutoMixRole? {
        guard let role, role == .vocal || role == .leadVocal, talking.contains(channel) else { return role }
        return .speech
    }
}
