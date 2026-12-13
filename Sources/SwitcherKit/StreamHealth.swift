import Foundation

/// Watches one switcher's built-in stream and decides what the stream desk should be told: the stream ended,
/// contact with the switcher was lost, the switcher reports a problem, the bitrate fell well under its usual,
/// or the upload buffer is filling (the internet can't keep up). Feed it every state change and a tick about
/// once a second; it only reads.
public struct StreamHealth: Equatable, Sendable {
    public enum Alert: Hashable, Sendable {
        /// Was live and now isn't, and nobody on this device ended it.
        case ended
        /// Was live and the switcher stopped answering.
        case lostSwitcher
        /// The switcher's own streaming error flag.
        case switcherProblem
        /// Bits per second now, and the usual.
        case lowBitrate(now: Int, usual: Int)
        /// Percent of the upload buffer in use.
        case bufferFilling(Int)

        var kind: Int {
            switch self {
            case .ended: return 0
            case .lostSwitcher: return 1
            case .switcherProblem: return 2
            case .lowBitrate: return 3
            case .bufferFilling: return 4
            }
        }
    }

    public struct Sample: Equatable, Sendable {
        public var at: Date
        public var bitrate: Int
    }

    /// The bitrate over the last ten minutes on air, about one sample a second (for a graph).
    public private(set) var samples: [Sample] = []
    public private(set) var alerts: [Alert] = []
    /// Live the last time the switcher was heard from.
    public private(set) var wasLive = false
    /// Set when this device ends the stream on purpose, so that isn't an alert.
    public var endingOnPurpose = false

    private var lowSince: Date?

    /// How long a low bitrate has to last before it's an alert.
    public static let lowFor: TimeInterval = 5
    /// Under this share of the usual bitrate counts as low.
    public static let lowShare = 0.5
    /// Seconds of history needed before "usual" means anything.
    public static let settleSamples = 30
    public static let bufferAlertAt = 30, bufferClearAt = 10

    public init() {}

    /// The median bitrate over the two minutes before now, or before a drop began, so a long drop doesn't
    /// become the new usual (nil until there's enough history).
    public func usualBitrate(now: Date) -> Int? {
        let end = lowSince ?? now
        let recent = samples.filter { $0.at < end || lowSince == nil }.filter { end.timeIntervalSince($0.at) <= 120 }
            .map(\.bitrate).sorted()
        guard recent.count >= Self.settleSamples else { return nil }
        return recent[recent.count / 2]
    }

    public mutating func update(_ state: ATEMState?, connected: Bool, now: Date = Date()) {
        guard connected, let state, state.initComplete else {
            if wasLive { raise(.lostSwitcher) }
            return
        }
        clear(.lostSwitcher)
        if state.streamingError { raise(.switcherProblem) } else { clear(.switcherProblem) }

        switch state.streaming {
        case .streaming?:
            if !wasLive { samples = []; lowSince = nil }
            wasLive = true
            endingOnPurpose = false
            clear(.ended)
            if let bitrate = state.streamBitrate, bitrate > 0 {
                if let last = samples.last, now.timeIntervalSince(last.at) < 0.9 {
                    samples[samples.count - 1].bitrate = bitrate
                } else {
                    samples.append(Sample(at: now, bitrate: bitrate))
                }
                samples.removeAll { now.timeIntervalSince($0.at) > 600 }
                checkBitrate(bitrate, now: now)
            }
            if let cache = state.streamCacheUsed {
                if cache >= Self.bufferAlertAt { raise(.bufferFilling(cache)) }
                else if cache <= Self.bufferClearAt { clear(.bufferFilling(0)) }
            }
        case .stopping?, .connecting?:
            break
        case .idle?, nil:
            if wasLive && !endingOnPurpose { raise(.ended) }
            wasLive = false
            endingOnPurpose = false
            lowSince = nil
            clear(.lowBitrate(now: 0, usual: 0))
            clear(.bufferFilling(0))
        }
    }

    public mutating func dismiss(_ alert: Alert) { clear(alert) }

    private mutating func checkBitrate(_ bitrate: Int, now: Date) {
        guard let usual = usualBitrate(now: now), usual > 0 else { return }
        if Double(bitrate) < Double(usual) * Self.lowShare {
            if lowSince == nil { lowSince = now }
            if let since = lowSince, now.timeIntervalSince(since) >= Self.lowFor { raise(.lowBitrate(now: bitrate, usual: usual)) }
        } else {
            lowSince = nil
            clear(.lowBitrate(now: 0, usual: 0))
        }
    }

    /// Adds an alert, or updates the one of the same kind.
    private mutating func raise(_ alert: Alert) {
        if let i = alerts.firstIndex(where: { $0.kind == alert.kind }) { alerts[i] = alert } else { alerts.append(alert) }
    }

    private mutating func clear(_ alert: Alert) { alerts.removeAll { $0.kind == alert.kind } }
}
