import SwiftUI
import UniformTypeIdentifiers

/// The chart toolbar's click button: starts and stops the click.
/// Stopped: the metronome. Running: a stop button that flashes on each beat (red on the first beat of the bar);
/// on the Mac it also shows the beats of the bar. It's always a Label with a title and icon, so it still shows
/// (as "Stop click") when an iPhone or iPad moves it into the toolbar's overflow menu.
struct ClickToolbarButton: View {
    @ObservedObject var audio: StageAudio

    var body: some View {
        ClickBeatButton(audio: audio, beat: audio.beat, running: audio.running, beatsPerBar: audio.beatsPerBar)
    }
}

/// The click button itself, redrawn on every beat (on its own).
private struct ClickBeatButton: View {
    let audio: StageAudio
    @ObservedObject var beat: ClickBeat
    /// Passed in (not read from `audio`) so a change redraws this.
    let running: Bool
    let beatsPerBar: Int

    var body: some View {
        Button { audio.toggle() } label: {
            if running {
                #if os(macOS)
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill").foregroundStyle(beatColor)
                    beatDots
                }
                .accessibilityLabel("Stop click, beat \(beat.inBar)")
                #else
                Label("Stop click", systemImage: "stop.circle.fill")
                    .foregroundStyle(beatColor)
                    .accessibilityLabel("Stop click, beat \(beat.inBar)")
                #endif
            } else {
                Label("Click", systemImage: "metronome")
            }
        }
        .help(running ? "Stop the click" : "Start the click at the song's tempo")
    }

    private var beatColor: Color { beat.inBar == 1 ? .red : .accentColor }

    private var beatDots: some View {
        HStack(spacing: 3) {
            ForEach(1...min(beatsPerBar, 8), id: \.self) { b in
                Circle()
                    .fill(b == beat.inBar ? (b == 1 ? Color.red : Color.accentColor) : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
            }
        }
        .padding(.horizontal, 2)
    }
}

/// Settings → Click & pad.
@available(iOS 16, macOS 14, *)
struct ClickSettingsSections: View {
    @ObservedObject var audio: StageAudio
    @ObservedObject var link: LinkSession
    #if os(macOS)
    @State private var devices: [AudioDevices.Device] = []
    #endif
    @State private var importingPack = false
    @State private var packMessage: String?

    var body: some View {
        Section {
            HStack {
                Button(audio.running ? "Stop" : "Start", systemImage: audio.running ? "stop.fill" : "play.fill") { audio.toggle() }
                    .buttonStyle(.borderedProminent)
                Button("Tap") { audio.tap() }.buttonStyle(.bordered)
                Text(String(format: "%.0f BPM · %d beats", audio.bpm, audio.beatsPerBar)).font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                if audio.running { ClickToolbarButton(audio: audio).buttonStyle(.plain) }
            }
            Picker("Sound", selection: $audio.sound) {
                ForEach(ClickSound.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Volume") {
                Slider(value: $audio.volume, in: 0...1)
            }
            Toggle("Accent the first beat of the bar", isOn: $audio.accent)
            Picker("Plays", selection: $audio.length) {
                ForEach(ClickLength.allCases) { Text($0.title).tag($0) }
            }
            if audio.length == .countIn {
                Stepper(value: $audio.countInBars, in: 1...4) {
                    LabeledContent("Count-in", value: audio.countInBars == 1 ? "1 bar" : "\(audio.countInBars) bars")
                }
            }
            Toggle("Start when a song opens", isOn: $audio.startOnSong)
            if link.enabled {
                Toggle("Lock to Ableton Link's beat", isOn: $audio.followLink)
            }
            if let p = audio.problem { Text(p).foregroundStyle(.red) }
        } header: {
            Text("Click")
        } footer: {
            Text("Plays at the song's tempo and time signature (6/8 clicks in two). Start and stop it from the metronome button on a chart, or give it a pedal in Rig → MIDI mapping (Click start / stop, Tap tempo). Tap tempo changes the click until the next song; it doesn't change the song."
                 + (link.enabled ? " With Link on, the click follows Link's tempo and bars, so it lines up with Ableton and other Link apps." : ""))
        }

        Section {
            HStack {
                Button(audio.padOn ? "Stop" : "Start", systemImage: audio.padOn ? "stop.fill" : "play.fill") { audio.togglePad() }
                    .buttonStyle(.borderedProminent)
                Text(padStatus).foregroundStyle(.secondary)
                Spacer()
                if audio.pendingKey != nil { Button("Change key") { audio.engagePad() }.buttonStyle(.bordered) }
            }
            Picker("Sound", selection: $audio.padSound) {
                ForEach(audio.soundChoices) { Text($0.title).tag($0) }
            }
            if case .synth = audio.padSound {
                Picker("Notes", selection: $audio.padChord) {
                    ForEach(PadChord.allCases) { Text($0.title).tag($0) }
                }
            }
            LabeledContent("Volume") {
                Slider(value: $audio.padVolume, in: 0...1)
            }
            Stepper(value: $audio.padFade, in: 1...12, step: 1) {
                LabeledContent("Crossfade to a new key", value: "\(Int(audio.padFade)) s")
            }
            Toggle("Wait for a switch before changing key", isOn: $audio.padWaits)
        } header: {
            Text("Pad")
        } footer: {
            Text("A soft pad in the key the band hears (after transpose; a capo doesn't change it). When the next song opens it crossfades to that song's key"
                 + (audio.padWaits ? " when you press the pad button or a switch mapped to “Pad: change to the new key” in MIDI mapping." : ".")
                 + " Songs without a key keep the pad where it is. Root and fifth suits any song; Major or minor adds the third. A song can have its own click, pad and sound: open its tempo (the BPM button on a chart).")
        }

        Section {
            ForEach(audio.packs) { pack in
                HStack {
                    VStack(alignment: .leading) {
                        Text(pack.name)
                        Text(pack.files.count == 12 ? "All 12 keys" : "Keys: \(pack.keyNames) (others shifted from the nearest)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { audio.deletePack(pack.name) } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove this pad pack from this device")
                }
            }
            Button("Add a pad pack…", systemImage: "plus") { addPack() }
            if let m = packMessage { Text(m).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Pad packs")
        } footer: {
            Text("Use your own pad recordings: choose a folder with one file per key, named with the key (“Pad - C.m4a”, “Pad - C#.m4a”… wav, aif, m4a, mp3 or flac). Keys the pack doesn't have are shifted from the nearest one, so even one file works. Up to 90 seconds of each file is used, looped smoothly. Packs stay on this device; add them on each device that plays the pad.")
        }
        #if os(iOS)
        .fileImporter(isPresented: $importingPack, allowedContentTypes: [.folder, .audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importPack(urls) }
        }
        #endif

        Section {
            LabeledContent("Volume") {
                Slider(value: $audio.trackVolume, in: 0...1)
            }
            if audio.trackPlaying {
                Button("Stop the backing track", systemImage: "stop.fill") { audio.stopTrack() }
            }
        } header: {
            Text("Backing tracks")
        } footer: {
            Text("A song's backing track is added in its tempo settings (the BPM button on a chart) and played from the track button or a pedal. It goes to the same side or outputs as the pad (below), plays alongside other apps (break music from Spotify keeps going), and works with AirPods and other Bluetooth headphones. Opening another song fades it out.")
        }

        Section {
            #if os(macOS)
            Picker("Output", selection: $audio.deviceUID) {
                Text("Mac's default output").tag("")
                ForEach(devices) { d in Text("\(d.name) (\(d.channels) outputs)").tag(d.uid) }
            }
            .onAppear { devices = AudioDevices.outputs() }
            #else
            if !audio.outputName.isEmpty { LabeledContent("Output", value: audio.outputName) }
            #endif
            Picker("Routing", selection: $audio.routing) {
                ForEach(AudioRouting.allCases) { Text($0.title).tag($0) }
            }
            if audio.routing == .outputs {
                Picker("Click on outputs", selection: $audio.clickOutput) {
                    ForEach(pairs, id: \.self) { Text("\($0)–\($0 + 1)").tag($0) }
                }
                Picker("Pad on outputs", selection: $audio.padOutput) {
                    ForEach(pairs, id: \.self) { Text("\($0)–\($0 + 1)").tag($0) }
                }
                Picker("Backing tracks on outputs", selection: $audio.trackOutput) {
                    ForEach(pairs, id: \.self) { Text("\($0)–\($0 + 1)").tag($0) }
                }
            }
        } header: {
            Text("Output")
        } footer: {
            Text(routingNote)
        }
    }

    private func addPack() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.folder, .audio]
        panel.message = "Choose a folder of pad recordings (one per key), or the files themselves"
        guard panel.runModal() == .OK else { return }
        importPack(panel.urls)
        #else
        importingPack = true
        #endif
    }

    private func importPack(_ urls: [URL]) {
        do {
            let name = try audio.importPack(from: urls)
            audio.padSound = .pack(name)
            packMessage = "Added “\(name)” and chose it as the pad sound."
        } catch {
            packMessage = error.localizedDescription
        }
    }

    /// Output pairs offered: 1–2, 3–4… up to what the interface has (at least up to 7–8, for setting up before plugging in).
    private var pairs: [Int] { Array(stride(from: 1, through: max(7, audio.outputChannels - 1), by: 2)) }

    private var padStatus: String {
        guard audio.padOn else { return audio.songKey.map { "Song key \($0.description)" } ?? "This song has no key" }
        let now = audio.padKey.map { "Playing in \($0.description)" } ?? "Waiting for a song with a key"
        return audio.pendingKey.map { now + " · next: \($0.description)" } ?? now
    }

    private var routingNote: String {
        var s = "Left/right splits the click from the pad and backing tracks so the click can go to in-ear monitors only (e.g. left to your in-ear mix, right to front of house: the pad and track are mixed to mono on their side). With an audio interface that has more than two outputs, Separate outputs puts each on its own pair."
        if audio.routing == .outputs && audio.outputChannels <= 2 {
            s += " This output has only 2 channels: the click plays on 1–2 until an interface with more outputs is connected."
        }
        #if os(iOS)
        s += " While the click, pad or a track plays, Cues keeps running (and receiving MIDI) with the screen locked or another app in front. It plays alongside other apps' audio rather than stopping it."
        #endif
        return s
    }
}

/// The chart toolbar's pad button: tap to start or stop the pad; shows its key, and the key waiting for Engage.
struct PadToolbarButton: View {
    @ObservedObject var audio: StageAudio

    var body: some View {
        Menu {
            Button(audio.padOn ? "Stop the pad" : "Start the pad", systemImage: audio.padOn ? "stop.fill" : "play.fill") { audio.togglePad() }
            if let k = audio.pendingKey {
                Button("Change to \(k.description)", systemImage: "arrow.right.circle") { audio.engagePad() }
            }
            Picker("Sound", selection: $audio.padSound) {
                ForEach(audio.soundChoices) { Text($0.title).tag($0) }
            }
        } label: {
            Label(title, systemImage: audio.padOn ? "waveform.circle.fill" : "waveform.circle")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(audio.pendingKey != nil ? Color.orange : audio.padOn ? Color.accentColor : Color.primary)
        } primaryAction: {
            if audio.pendingKey != nil { audio.engagePad() } else { audio.togglePad() }
        }
        .help(audio.pendingKey != nil ? "Tap to move the pad to the new key" : audio.padOn ? "Stop the pad" : "Start a pad in the song's key")
        // Toolbar menus aren't rebuilt when only their contents change: without this the Sound checkmark
        // stayed on the old choice (the new sound was playing and saved), and the icon on starting or stopping.
        .id("\(audio.padSound.raw)|\(audio.padOn)|\(audio.pendingKey?.description ?? "")")
    }

    private var title: String {
        guard audio.padOn else { return "Pad" }
        let now = audio.padKey?.description ?? "–"
        return audio.pendingKey.map { "\(now) → \($0.description)" } ?? now
    }
}
