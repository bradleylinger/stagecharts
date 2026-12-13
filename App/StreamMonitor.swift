import SwiftUI
import Combine
import Charts
import SwitcherKit
#if os(iOS)
import AudioToolbox
#else
import AppKit
#endif

// Production → Stream: is the stream healthy? For each ATEM that streams by itself (Mini Pro and newer):
// live or not, time on air, bitrate with its last ten minutes, how full the upload buffer is, and alerts when
// the stream ends unexpectedly, the switcher stops answering, the bitrate drops well under its usual or the
// buffer fills. Everything here only reads from the switcher.

@MainActor
final class StreamMonitor: ObservableObject {
    static let shared = StreamMonitor()

    @Published private(set) var health: [UUID: StreamHealth] = [:]
    @Published var soundForAlerts = UserDefaults.standard.bool(forKey: "stream.alertSound") {
        didSet { UserDefaults.standard.set(soundForAlerts, forKey: "stream.alertSound") }
    }

    private var watching = 0
    private var ticker: Task<Void, Never>?
    private var changes: AnyCancellable?

    private init() {
        let store = SwitcherStore.shared
        changes = store.$states.combineLatest(store.$statuses)
            .receive(on: RunLoop.main)
            .sink { [weak self] states, statuses in self?.evaluate(states, statuses) }
    }

    /// The Stream page is showing: keep the switchers connected and ask for the time on air every second.
    func watch() {
        watching += 1
        guard watching == 1 else { return }
        SwitcherStore.shared.panelOpened()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func unwatch() {
        watching = max(0, watching - 1)
        guard watching == 0 else { return }
        ticker?.cancel(); ticker = nil
        SwitcherStore.shared.panelClosed()
    }

    /// This device is ending the stream (a button, rule or footswitch): no "the stream ended" alert.
    func endingOnPurpose(_ id: UUID) { health[id]?.endingOnPurpose = true }

    func dismiss(_ alert: StreamHealth.Alert, on id: UUID) { health[id]?.dismiss(alert) }

    private func tick() {
        let store = SwitcherStore.shared
        for s in store.switchers where store.states[s.id]?.streaming == .streaming { store.requestStreamDuration(s.id) }
        evaluate(store.states, store.statuses)
    }

    private func evaluate(_ states: [UUID: ATEMState], _ statuses: [UUID: ATEMClient.Status]) {
        var newAlert = false
        for s in SwitcherStore.shared.switchers {
            // Not connected on purpose (nothing needs it): forget it rather than call it lost.
            guard let status = statuses[s.id] else {
                if health[s.id] != nil { health[s.id] = nil }
                continue
            }
            var h = health[s.id] ?? StreamHealth()
            let before = h.alerts.count
            h.update(states[s.id], connected: status == .connected, now: Date())
            if h.alerts.count > before { newAlert = true }
            if h != health[s.id] { health[s.id] = h }
        }
        if newAlert && soundForAlerts { Self.playAlert() }
    }

    private static func playAlert() {
        #if os(iOS)
        AudioServicesPlayAlertSound(SystemSoundID(1005))
        #else
        (NSSound(named: "Sosumi") ?? NSSound(named: "Funk"))?.play()
        #endif
    }
}

extension StreamHealth.Alert {
    var title: String {
        switch self {
        case .ended: return "The stream ended"
        case .lostSwitcher: return "Lost contact with the switcher"
        case .switcherProblem: return "The switcher reports a streaming problem"
        case .lowBitrate: return "The stream's quality dropped"
        case .bufferFilling: return "The upload is falling behind"
        }
    }

    var detail: String {
        switch self {
        case .ended:
            return "The switcher isn't streaming any more and nobody ended it here. If that wasn't planned, check its internet connection, then go live again."
        case .lostSwitcher:
            return "Cues can't reach the switcher, so it can't tell whether the stream is still live. Check the switcher's network cable and power."
        case .switcherProblem:
            return "Check the streaming service and key in ATEM Software Control, and the switcher's internet connection."
        case .lowBitrate(let now, let usual):
            return "Sending \(StreamFormat.mbps(now)), under half its usual \(StreamFormat.mbps(usual)). The internet connection may be struggling: other heavy uploads on the network can cause this."
        case .bufferFilling(let percent):
            return "The switcher's upload buffer is \(percent)% full: the internet can't keep up, so viewers may see buffering. Lowering the stream quality in ATEM Software Control helps."
        }
    }
}

enum StreamFormat {
    static func mbps(_ bitsPerSecond: Int) -> String {
        String(format: "%.1f Mbps", Double(bitsPerSecond) / 1_000_000)
    }

    static func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

/// Production → Stream.
struct StreamMonitorView: View {
    @ObservedObject private var store = SwitcherStore.shared
    @ObservedObject private var monitor = StreamMonitor.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if store.switchers.isEmpty {
                    ContentUnavailableView {
                        Label("No video switcher", systemImage: "dot.radiowaves.left.and.right")
                    } description: {
                        Text("Add your ATEM switcher in Setup to watch the stream's health here.")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
                } else {
                    ForEach(store.switchers) { s in StreamCard(switcher: s) }
                }
                StreamVideoSection()
                StreamNDISection()
                StreamViewerSection()
                if !store.switchers.isEmpty {
                    Toggle("Play a sound for alerts", isOn: $monitor.soundForAlerts)
                        .padding(.horizontal, 4)
                    Text("Cues only watches here: it never starts or stops the stream on this page. Start and end it from Switchers.")
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .onAppear { monitor.watch() }
        .onDisappear { monitor.unwatch() }
    }
}

private struct StreamCard: View {
    let switcher: SavedSwitcher
    @ObservedObject private var store = SwitcherStore.shared
    @ObservedObject private var monitor = StreamMonitor.shared

    private var state: ATEMState? { store.states[switcher.id] }
    private var health: StreamHealth? { monitor.health[switcher.id] }
    private var connected: Bool { store.isConnected(switcher.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(switcher.name).font(.title3.weight(.semibold))
                Spacer()
                statusPill
            }
            if let health, !health.alerts.isEmpty {
                ForEach(health.alerts, id: \.self) { alert in alertRow(alert) }
            }
            if !connected {
                Text(store.statusText(switcher.id)).foregroundStyle(.secondary)
            } else if state?.streaming == nil {
                Text("This switcher doesn't stream by itself, so there's nothing to watch here.").foregroundStyle(.secondary)
            } else {
                readouts
                if let samples = health?.samples, samples.count > 1 { chart(samples) }
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var statusPill: some View {
        let (text, color): (String, Color) = {
            guard connected, let st = state?.streaming else { return (connected ? "No streaming" : "Not connected", .gray) }
            switch st {
            case .streaming: return ("LIVE", .red)
            case .connecting: return ("Connecting", .orange)
            case .stopping: return ("Ending", .orange)
            case .idle: return ("Not streaming", .gray)
            }
        }()
        Text(text)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(color == .gray ? 0.2 : 1), in: Capsule())
            .foregroundStyle(color == .gray ? Color.secondary : Color.white)
    }

    private var readouts: some View {
        let live = state?.streaming == .streaming
        return HStack(alignment: .top, spacing: 12) {
            readout("On air", live ? (state?.streamDuration.map(StreamFormat.duration) ?? "–") : "–")
            readout("Bitrate", live ? (state?.streamBitrate.map(StreamFormat.mbps) ?? "–") : "–",
                    note: live ? health?.usualBitrate(now: Date()).map { "usually \(StreamFormat.mbps($0))" } : nil)
            readout("Upload buffer", live ? (state?.streamCacheUsed.map { "\($0)%" } ?? "–") : "–",
                    note: live ? ((state?.streamCacheUsed ?? 0) > 0 ? "catching up" : "keeping up") : nil,
                    warn: (state?.streamCacheUsed ?? 0) >= StreamHealth.bufferAlertAt)
        }
    }

    private func readout(_ title: String, _ value: String, note: String? = nil, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(warn ? Color.orange : Color.primary)
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chart(_ samples: [StreamHealth.Sample]) -> some View {
        Chart(samples, id: \.at) { s in
            LineMark(x: .value("Time", s.at), y: .value("Mbps", Double(s.bitrate) / 1_000_000))
                .interpolationMethod(.monotone)
        }
        .chartYAxisLabel("Mbps")
        .chartYScale(domain: .automatic(includesZero: true))
        .frame(height: 140)
        .accessibilityLabel("Bitrate over the last ten minutes")
    }

    private func alertRow(_ alert: StreamHealth.Alert) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 3) {
                Text(alert.title).font(.headline).foregroundStyle(.white)
                Text(alert.detail).font(.callout).foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Dismiss") { monitor.dismiss(alert, on: switcher.id) }
                .buttonStyle(.bordered).tint(.white)
        }
        .padding(12)
        .background(alert == .ended || alert == .lostSwitcher ? Color.red : Color.orange, in: RoundedRectangle(cornerRadius: 10))
    }
}
