import SwiftUI
import ChordProKit

/// Autoscroll: the chart on screen glides from where it is to the bottom so that the whole chart would take the
/// song's length. It's for one song: it stops at the bottom, when another song opens, or when it's stopped, and it
/// never starts again by itself. Moving the chart by hand or a page turn while it scrolls carries on from there.
@MainActor
final class AutoScroller: ObservableObject {
    static let shared = AutoScroller()

    @Published private(set) var songID: String?
    @Published private(set) var running = false
    /// Seconds from the top of the chart to the bottom.
    @Published private(set) var seconds: Double = 210
    /// Scrolling begins at this time (a wait before it starts).
    @Published private(set) var startsAt = Date.distantPast
    /// Started by the backing track (stops with it).
    private(set) var withTrack = false

    nonisolated static let waitKey = "autoscrollWait"
    nonisolated static let onOpenKey = "autoscrollOnOpen"
    /// Seconds to wait before scrolling starts (Settings → Pedals & scrolling).
    nonisolated static var wait: Double { UserDefaults.standard.object(forKey: waitKey) as? Double ?? 0 }
    /// Start scrolling as soon as a song opens.
    nonisolated static var startsOnOpen: Bool { UserDefaults.standard.bool(forKey: onOpenKey) }
    static let defaultSeconds = 210.0

    func isRunning(_ id: String) -> Bool { running && songID == id }

    func start(songID: String, seconds: Double, wait: Double = AutoScroller.wait, withTrack: Bool = false) {
        self.songID = songID
        self.seconds = max(10, seconds)
        self.startsAt = Date().addingTimeInterval(max(0, wait))
        self.withTrack = withTrack
        running = true
    }

    func stop() {
        running = false
        withTrack = false
    }

    func toggle(songID: String, seconds: Double) {
        if isRunning(songID) { stop() } else { start(songID: songID, seconds: seconds) }
    }

    /// Faster (factor < 1) or slower; returns the new length.
    @discardableResult
    func adjust(_ factor: Double) -> Double {
        seconds = min(1800, max(10, seconds * factor))
        return seconds
    }

    /// A song opened: scrolling for another song stops.
    func songOpened(_ id: String) { if songID != id { stop(); songID = id } }

    func trackStopped(songID id: String) { if withTrack && songID == id { stop() } }

    /// How long a song's chart takes to scroll: the song's own setting, else its {duration}, else its backing
    /// track's length, else 3½ minutes.
    static func seconds(settings: SongSettings, song: ChordProSong, trackSeconds: Double?) -> Double {
        if let s = settings.scrollSeconds, s > 0 { return Double(s) }
        if let d = song.meta["duration"].flatMap(parseDuration) { return d }
        if let t = trackSeconds, t > 0 { return t }
        return defaultSeconds
    }

    /// "3:45" or "225" → seconds.
    static func parseDuration(_ s: String) -> Double? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let v = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return v > 0 ? v : nil
    }
}

/// The chart toolbar's autoscroll button: tap to start or stop; its menu makes it faster or slower (saved with the
/// song, so it's right next time).
struct AutoscrollButton: View {
    @ObservedObject var scroller = AutoScroller.shared
    @EnvironmentObject var library: SongLibrary
    let songID: String
    /// The song's scroll length now (used when starting).
    let seconds: Double

    private var running: Bool { scroller.isRunning(songID) }

    var body: some View {
        Menu {
            Button(running ? "Stop scrolling" : "Start scrolling", systemImage: running ? "pause.fill" : "play.fill") {
                scroller.toggle(songID: songID, seconds: seconds)
            }
            Button("Faster", systemImage: "hare") { change(0.9) }
            Button("Slower", systemImage: "tortoise") { change(1.1) }
            Text("Whole chart in \(BackingTrack.time(running ? scroller.seconds : seconds))")
        } label: {
            Label(running ? "Scrolling" : "Scroll", systemImage: running ? "pause.circle.fill" : "arrow.down.circle")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(running ? Color.green : Color.primary)
        } primaryAction: {
            scroller.toggle(songID: songID, seconds: seconds)
        }
        .help(running ? "Stop autoscroll" : "Scroll the chart by itself (its menu: faster, slower)")
        // iPadOS 26 toolbars keep a menu button's old label: a new identity when it starts or stops redraws it
        // (the pause icon stayed after scrolling stopped).
        .id(running)
    }

    private func change(_ factor: Double) {
        let base = running ? scroller.seconds : seconds
        let new = min(1800, max(10, base * factor))
        if running { scroller.adjust(factor) }
        library.update(songID) { $0.scrollSeconds = Int(new.rounded()) }
    }
}
