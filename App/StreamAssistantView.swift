import SwiftUI
import MixerKit

/// The mix assistant (livestream or house): on/pause, how hard it works, what each USB channel is, and the room limit.
@available(iOS 17, macOS 14, *)
struct StreamAssistantView: View {
    @ObservedObject private var assistant = StreamAssistant.shared
    @ObservedObject private var store = MixerStore.shared
    @ObservedObject private var names = MixerStore.shared.names
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @State private var devices: [AssistantAudio.Device] = []
    #endif
    @State private var meterReading = ""
    @State private var stressTest = ProcessInfo.processInfo.arguments.contains("-stressTest")   // testing
    /// False in the Production workspace (it isn't a sheet there).
    var showsDone = true

    var body: some View {
        Group {
            // In Production the workspace supplies the navigation bar (it keeps the iPad tab bar off the content).
            if showsDone { NavigationStack { form } } else { form }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        .onAppear { devices = AssistantAudio.inputDevices() }
        #endif
    }

    private var form: some View {
        Form {
            controlSection
            roomSection
            if assistant.running && assistant.balancing { channelSection }
            if assistant.balance { settingsSection }
            setupSection
            Section {
                Button("Stress test the assistant…", systemImage: "waveform.path.ecg") { stressTest = true }
            } footer: {
                Text("A 32-channel test service with scripted problems (singers too loud or too quiet, a quiet reader, a bumped mic…), run against a simulated console with these settings, and scored. It can also export the 32 channels to play into the console.")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $stressTest) {
            #if os(iOS)
            if #available(iOS 18, *) { AssistantStressTestView().presentationSizing(.page) } else { AssistantStressTestView() }
            #else
            AssistantStressTestView()
            #endif
        }
        .navigationTitle("Mix assistant")
        .toolbar { if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
    }

    // MARK: On / pause

    private var controlSection: some View {
        Section {
            LabeledContent("Mixing", value: store.active?.name ?? "No console chosen")
            Toggle("Balance channels", isOn: $assistant.balance)
                .disabled(assistant.running || assistant.micExcludesBalance)
            if assistant.micExcludesBalance {
                Text("Off while the room limit uses this \(deviceWord)'s microphone: it can't listen to the console's USB at the same time. Use a room mic on the console to do both.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #if os(macOS)
            if assistant.balance {
                Picker("Listening to", selection: $assistant.deviceName) {
                    Text("System input").tag(String?.none)
                    ForEach(devices) { d in Text("\(d.name) (\(d.channels) ch)").tag(Optional(d.name)) }
                }
                .disabled(assistant.running)
            }
            #endif
            if assistant.running && assistant.balancing {
                LabeledContent("Listening to", value: "\(assistant.sourceName), \(assistant.channelCount) channels")
            }
            if assistant.running {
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
            Text("Balancing moves channel faders on this console, slowly and within the range below. The room limit moves only the main fader. It never changes mutes or preamp gains, and leaves a fader alone for \(Int(assistant.settings.holdAfterTouch)) seconds after anyone moves it. While it runs, this device doesn't play click or pads.")
        }
    }

    // MARK: Room level (house)

    private var roomSection: some View {
        Section {
            Toggle("Keep the room under a limit", isOn: $assistant.room.enabled)
                .disabled(assistant.running)
            if assistant.room.enabled {
                slider("Limit", $assistant.room.limit, 80...105, step: 1, unit: "dBA")
                slider("Most it turns the main down", $assistant.room.maxCut, 1...15, step: 0.5, unit: "dB")
                Picker("Room level from", selection: $assistant.roomSource) {
                    Text("This \(deviceWord)'s microphone").tag(StreamAssistant.RoomSource.deviceMic)
                    Text("A room mic on the console").tag(StreamAssistant.RoomSource.consoleChannel)
                }
                .disabled(assistant.running)
                if assistant.roomSource == .consoleChannel {
                    Stepper("USB channel \(assistant.roomChannel)", value: $assistant.roomChannel, in: 1...64)
                        .disabled(assistant.running)
                }
                #if os(macOS)
                if assistant.roomSource == .deviceMic {
                    Picker("Microphone", selection: $assistant.roomMicName) {
                        Text("System input").tag(String?.none)
                        ForEach(devices) { d in Text(d.name).tag(Optional(d.name)) }
                    }
                    .disabled(assistant.running)
                }
                #endif
                AssistantRoomReading { r in roomStatus(r) }
                calibrateRow
            }
        } header: {
            Text("Room level (house)")
        } footer: {
            if assistant.room.enabled {
                Text("When the room averages over the limit for a few seconds, the main fader comes down, half a dB a second, up to the most you allow. When it's been \(Int(assistant.room.margin)) dB under for a while, it goes back up slowly, never above where you set it. Put the microphone at the mix position, away from people talking nearby.")
            } else {
                Text("For the house console: listens to the room and pulls the main fader down when it gets louder than you want.")
            }
        }
    }

    private func roomStatus(_ r: StreamAssistant.RoomLive) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.0f dBA", r.average)).font(.title2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(r.average > assistant.room.limit ? Color.red : Color.primary)
                Text(String(format: "now %.0f", r.fast)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if !assistant.isCalibrated { Text("Not calibrated").font(.caption).foregroundStyle(.orange) }
            }
            // The bar's right sixth is over the limit.
            LevelBar(lufs: (r.average - assistant.room.limit) - 10, playing: r.average <= assistant.room.limit)
                .frame(height: 8)
            Text(roomText(r)).font(.caption).foregroundStyle(r.heldFor > 0 ? Color.orange : Color.secondary)
        }
        .padding(.vertical, 2)
    }

    private func roomText(_ r: StreamAssistant.RoomLive) -> String {
        if let n = r.note { return n }
        if r.heldFor > 0 { return "You moved the main fader: left alone for \(r.heldFor)s." }
        let cut = r.cut < 0.05 ? "Main where you set it." : String(format: "Main %.1f dB below where you set it.", r.cut)
        switch r.state {
        case .under: return "Under the limit. " + cut
        case .limiting: return "Over the limit: bringing the main down. " + cut
        case .atMostCut: return "Over the limit, and the main is down as far as you allow. " + cut
        case .recovering: return "Under the limit: the main goes back up once it stays quieter. " + cut
        }
    }

    private var calibrateRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("My sound level meter reads")
                TextField("dBA", text: $meterReading)
                    .frame(width: 60)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                Text("dBA")
                Spacer()
                Button("Calibrate") {
                    if let v = Double(meterReading.replacingOccurrences(of: ",", with: ".")) { assistant.calibrate(reading: v); meterReading = "" }
                }
                .disabled(!assistant.running || Double(meterReading.replacingOccurrences(of: ",", with: ".")) == nil)
            }
            Text("Microphones in phones, iPads and Macs aren't calibrated. While the assistant runs, hold a sound level meter (set to A, Slow) next to the microphone, play something steady, and type what it reads. Do it once for each microphone.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Channels

    private var channelSection: some View {
        Section {
            ForEach(1...max(1, assistant.channelCount), id: \.self) { i in row(i) }
        } header: {
            Text("Channels")
        } footer: {
            if let lead = assistant.songLead {
                Text("This song is led by \(store.name(assistant.strip(lead))) (from the set): mixed as the lead vocal, with the usual lead as a background vocal.")
                    .foregroundStyle(.purple)
            }
            Text("When someone talks into a vocal mic (between songs, announcements, a communion talk), it's heard on this device and mixed as speaking, with the music under it, until they sing again.")
            Text("Roles were guessed from the channel names (unnamed channels mix as instruments); correct any that are wrong. “Leave alone” for click, talkback and anything the stream shouldn't follow. The bar turns green when a channel counts as playing; otherwise the row says why.")
        }
    }

    private func row(_ i: Int) -> some View {
        let strip = assistant.strip(i)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.name(strip)).font(.body.weight(.medium)).lineLimit(1)
                let special = assistant.momentSpeakers.contains(i) ? "Speaking (this moment)" : assistant.talking.contains(i) ? "Talking (mixed as speaking)"
                    : assistant.songLead == i ? "Leads this song" : nil
                Text(special ?? "USB \(i) → \(strip.label)")
                    .font(.caption).foregroundStyle(special != nil ? .purple : .secondary)
            }
            .frame(width: 130, alignment: .leading)
            ChannelReadout(channel: i)
            Picker("Role", selection: Binding(
                get: { assistant.role(i) },
                set: { r in var c = assistant.channels[i] ?? AssistantChannel(role: r, channel: i); c.role = r; assistant.channels[i] = c })) {
                ForEach(AutoMixRole.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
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

/// A channel's level bar and what the assistant is doing with it, redrawn with every reading (on its own, so the row's
/// Role menu isn't).
@available(iOS 17, macOS 14, *)
private struct ChannelReadout: View {
    let channel: Int
    @ObservedObject private var readouts = StreamAssistant.shared.readouts

    var body: some View {
        let l = readouts.live[channel] ?? .init()
        LevelBar(lufs: l.momentary, playing: l.playing).frame(height: 8)
        Text(status(l)).font(.caption.monospacedDigit()).foregroundStyle(l.heldFor > 0 ? .orange : .secondary)
            .frame(width: 92, alignment: .trailing)
    }

    private func status(_ l: StreamAssistant.Live) -> String {
        if l.heldFor > 0 { return "yours · \(l.heldFor)s" }
        if let r = l.reason { return r }
        guard let f = l.fader else { return "—" }
        let moved = abs(l.moved) < 0.05 ? "" : String(format: " (%+.1f)", l.moved)
        return MixerScale.dbText(Float(f)) + moved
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

/// Shows something from the room reading, redrawn with it (and nothing while there's no reading).
struct AssistantRoomReading<Content: View>: View {
    @ObservedObject private var readouts = StreamAssistant.shared.readouts
    @ViewBuilder var content: (StreamAssistant.RoomLive) -> Content
    var body: some View {
        if let r = readouts.room { content(r) }
    }
}
