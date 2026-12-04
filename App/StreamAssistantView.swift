import SwiftUI
import MixerKit

/// The livestream assistant: on/pause, how hard it works, and what each USB channel is.
@available(iOS 17, macOS 14, *)
struct StreamAssistantView: View {
    @ObservedObject private var assistant = StreamAssistant.shared
    @ObservedObject private var store = MixerStore.shared
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @State private var devices: [AssistantAudio.Device] = []
    #endif

    var body: some View {
        NavigationStack {
            Form {
                controlSection
                if assistant.running { channelSection }
                settingsSection
                setupSection
            }
            .formStyle(.grouped)
            .navigationTitle("Livestream assistant")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        .onAppear { devices = AssistantAudio.inputDevices() }
        #endif
    }

    // MARK: On / pause

    private var controlSection: some View {
        Section {
            LabeledContent("Mixing", value: store.active?.name ?? "No console chosen")
            #if os(macOS)
            Picker("Listening to", selection: $assistant.deviceName) {
                Text("System input").tag(String?.none)
                ForEach(devices) { d in Text("\(d.name) (\(d.channels) ch)").tag(Optional(d.name)) }
            }
            .disabled(assistant.running)
            #endif
            if assistant.running {
                LabeledContent("Listening to", value: "\(assistant.sourceName), \(assistant.channelCount) channels")
                Toggle("Moving faders", isOn: Binding(get: { !assistant.paused }, set: { assistant.paused = !$0; if $0 { assistant.problem = nil } }))
                HStack {
                    Button("Put faders back", systemImage: "arrow.uturn.backward") { assistant.restoreFaders() }
                    Spacer()
                    Button("Stop", role: .destructive) { assistant.stop() }
                }
            } else {
                Button {
                    assistant.start()
                } label: {
                    Label("Start", systemImage: "wand.and.stars")
                }
                .disabled(store.active == nil)
            }
            if let p = assistant.problem { Text(p).font(.callout).foregroundStyle(.orange) }
        } footer: {
            Text("Moves only channel faders on this console, slowly and within the range below. It never changes mutes or preamp gains, and leaves a fader alone for \(Int(assistant.settings.holdAfterTouch)) seconds after anyone moves it. While it runs, this device doesn't play click or pads.")
        }
    }

    // MARK: Channels

    private var channelSection: some View {
        Section {
            ForEach(1...max(1, assistant.channelCount), id: \.self) { i in row(i) }
        } header: {
            Text("Channels")
        } footer: {
            Text("Roles were guessed from the channel names; correct any that are wrong. “Leave alone” for click, talkback and anything the stream shouldn't follow.")
        }
    }

    private func row(_ i: Int) -> some View {
        let l = assistant.live[i] ?? .init()
        let strip = assistant.strip(i)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.name(strip)).font(.body.weight(.medium)).lineLimit(1)
                Text("USB \(i) → \(strip.label)").font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 130, alignment: .leading)
            LevelBar(lufs: l.momentary, playing: l.playing).frame(height: 8)
            Text(status(l)).font(.caption.monospacedDigit()).foregroundStyle(l.heldFor > 0 ? .orange : .secondary)
                .frame(width: 92, alignment: .trailing)
            Picker("Role", selection: Binding(
                get: { assistant.role(i) },
                set: { r in var c = assistant.channels[i] ?? AssistantChannel(role: r, channel: i); c.role = r; assistant.channels[i] = c })) {
                ForEach(AutoMixRole.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func status(_ l: StreamAssistant.Live) -> String {
        if l.heldFor > 0 { return "yours · \(l.heldFor)s" }
        guard let f = l.fader else { return "—" }
        let moved = abs(l.moved) < 0.05 ? "" : String(format: " (%+.1f)", l.moved)
        return MixerScale.dbText(Float(f)) + moved
    }

    // MARK: Settings

    private var settingsSection: some View {
        Section("How it mixes") {
            slider("Stream level", $assistant.settings.target, -30...(-12), step: 1, unit: "LUFS")
            slider("Lead vocal above the band", $assistant.settings.leadLift, 0...10, step: 0.5, unit: "dB")
            slider("Music under speaking", $assistant.settings.bedDepth, 4...24, step: 1, unit: "dB")
            slider("Most it moves a fader", $assistant.settings.range, 1...12, step: 0.5, unit: "dB")
            slider("Speed", $assistant.settings.speed, 0.25...3, step: 0.25, unit: "dB/s")
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: step < 1 ? "%.1f %@" : "%.0f %@", value.wrappedValue, unit)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    // MARK: Setup help

    private var setupSection: some View {
        Section("Connecting the console") {
            Text("""
            1. Connect the console's USB port (its X-USB or X-LIVE card) to this \(deviceWord) with a USB-C cable.
            2. On the console: Routing → Card Output. Set outputs 1–32 to the channel inputs (Local In, or AES50 A if this console is fed from a stage box), so each USB channel carries one input before its fader.
            3. Set the faders where you'd like the mix to start, then tap Start. The assistant works from there.
            """)
            .font(.callout)
        }
    }

    private var deviceWord: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }
}

/// A channel's loudness (-60…0 LUFS), green while it counts as playing.
@available(iOS 17, macOS 14, *)
private struct LevelBar: View {
    var lufs: Double
    var playing: Bool
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule().fill(playing ? Color.green : Color.secondary)
                    .frame(width: g.size.width * max(0, min(1, (lufs + 60) / 60)))
            }
        }
    }
}
