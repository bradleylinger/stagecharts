import SwiftUI
import UniformTypeIdentifiers
import StageMIDI

// MARK: - Model

/// A device in this rig made from any profile: one the player built, or a `.stagedevice` file someone shared.
/// The profile is stored inside the rig, so the device works on every Mac and iPad that shares the library.
struct CustomDevice: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var channel: Int
    var settings: [String: Int] = [:]
    /// The MIDI output it's on (a destination's name); nil = the network session and the "StageCharts" output.
    var output: String? = nil
    var profile: DeviceProfile
    /// Check this device: input id → it worked.
    var checks: [String: Bool]? = nil

    /// How rules name it.
    var key: String { CustomDevice.prefix + id.uuidString }
    static let prefix = "custom:"
    static func id(from key: String?) -> UUID? {
        guard let key, key.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(key.dropFirst(prefix.count)))
    }

    var icon: String {
        switch profile.kind {
        case .guitarProcessor: return "guitars"
        case .controller: return "rectangle.grid.2x2"
        case .backingTracks: return "play.square.stack"
        case .daw: return "slider.vertical.3"
        case .lights: return "lightbulb"
        case .stageCharts, .other: return "pianokeys"
        }
    }

    /// The rules this device can send when a song opens, one per plain-MIDI input.
    var offeredRules: [SongRule] {
        let values = profile.settingValues(settings)
        return profile.inputs.compactMap { input in
            let number = input.number?.value(n: 1, settings: values)
            let fixed = input.value?.fixed ?? input.value?.range?.last ?? 127
            let songKey = input.songValue.map { SongValueKey.key(role: profile.kind.rawValue, value: $0) }
            let action: SongRule.Action
            switch input.message {
            case .cc:
                guard let number else { return nil }
                if input.songValue == "position" { action = .controlChangePerSong(first: number, value: fixed) }
                else if let songKey { action = .controlChange(number: number, value: .songValue(songKey)) }
                else { action = .controlChange(number: number, value: .fixed(fixed)) }
            case .programChange:
                if input.songValue == "position" { action = .programChange(.position(offset: 0)) }
                else if let songKey { action = .programChange(.songValue(songKey)) }
                else { action = .programChange(.fixed(1)) }
            default:
                return nil
            }
            return SongRule(name: "\(name): \(input.title)", device: key, action: action, channel: channel, output: output)
        }
    }

    /// Names of its parts for naming controls: "Pedalboard Switch 1"…
    var partNames: [String] {
        profile.outputs.flatMap { port in (1...max(1, port.count)).map { "\(name) \(port.name($0))" } }
    }
}

extension RigStore {
    func customDevice(_ key: String?) -> CustomDevice? {
        guard let id = CustomDevice.id(from: key) else { return nil }
        return profile.customDevices.first { $0.id == id }
    }

    func addCustom(_ p: DeviceProfile) -> CustomDevice {
        var name = p.name, n = 2
        while profile.customDevices.contains(where: { $0.name == name }) { name = "\(p.name) \(n)"; n += 1 }
        let d = CustomDevice(name: name, channel: p.defaultChannel ?? 1, profile: p)
        profile.customDevices.append(d)
        return d
    }

    /// Removes the device and its rules.
    func removeCustom(_ id: UUID) {
        var p = profile
        p.customDevices.removeAll { $0.id == id }
        p.rules.removeAll { CustomDevice.id(from: $0.device) == id }
        profile = p
    }

    /// Changes a device and keeps its rules' channel and output in step.
    func updateCustom(_ d: CustomDevice) {
        var p = profile
        guard let i = p.customDevices.firstIndex(where: { $0.id == d.id }) else { return }
        p.customDevices[i] = d
        for j in p.rules.indices where p.rules[j].device == d.key {
            p.rules[j].channel = d.channel
            p.rules[j].output = d.output
        }
        profile = p
    }
}

/// A `.stagedevice` file: one device profile, as JSON.
struct DeviceProfileDocument: FileDocument {
    static let type = UTType(filenameExtension: ProfileStore.fileExtension, conformingTo: .json) ?? .json
    static var readableContentTypes: [UTType] { [type, .json] }
    var profile: DeviceProfile
    init(profile: DeviceProfile) { self.profile = profile }
    init(configuration: ReadConfiguration) throws {
        guard let d = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        profile = try DeviceProfile.decode(d)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try enc.encode(profile))
    }
}

extension DeviceProfile {
    /// A new, empty profile the player fills in.
    static func blank() -> DeviceProfile {
        let json = #"{ "id": "user.\#(UUID().uuidString.lowercased())", "name": "New device", "kind": "other", "defaultChannel": 1 }"#
        return try! DeviceProfile.decode(Data(json.utf8))
    }
}

extension DeviceProfile.Kind {
    var title: String {
        switch self {
        case .guitarProcessor: return "Guitar processor"
        case .controller: return "MIDI controller"
        case .backingTracks: return "Backing tracks"
        case .daw: return "DAW or plug-in host"
        case .lights: return "Lights"
        case .stageCharts: return "StageCharts"
        case .other: return "Other"
        }
    }
}

// MARK: - Device page

/// Settings → a device made from a profile.
@available(iOS 18, macOS 14, *)
struct CustomDeviceView: View {
    let id: UUID
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    var onRemove: () -> Void
    @State private var editingProfile = false
    @State private var exporting = false
    @State private var checking = false

    private var device: CustomDevice? { rig.profile.customDevices.first { $0.id == id } }

    var body: some View {
        if let d = device {
            let binding = Binding(get: { device ?? d }, set: { rig.updateCustom($0) })
            Section {
                TextField("Name", text: binding.name)
                Stepper("Channel: \(d.channel)", value: binding.channel, in: 1...16)
                Picker("MIDI output", selection: binding.output) {
                    Text("Network session + StageCharts output").tag(String?.none)
                    ForEach(midi.outputs) { o in Text(o.name).tag(String?.some(o.name)) }
                    if let o = d.output, !midi.outputs.contains(where: { $0.name == o }) {
                        Text("\(o) (not connected)").tag(String?.some(o))
                    }
                }
            } header: {
                Text(d.profile.name + (d.profile.maker.map { " · \($0)" } ?? ""))
            } footer: {
                Text("\(d.profile.kind.title). Made from a profile: what it understands and sends is listed below."
                     + (d.profile.verified.map { " Source: \($0.source)." } ?? "")
                     + (d.profile.verified?.checkedOn.map { " Checked \($0)." } ?? ""))
            }
            if d.profile.needsCheck {
                Section {
                    Label("AI-made, not checked yet", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Button("Check this device…") { checking = true }
                } footer: {
                    Text("Claude drafted this from the manual or the web. Send each message once and confirm it works before relying on it on stage.")
                }
            }
            if !d.profile.settings.isEmpty {
                Section("Numbers") {
                    ForEach(d.profile.settings) { s in
                        let v = d.settings[s.key] ?? s.default
                        Stepper("\(s.title): \(v)", value: Binding(get: { v }, set: { n in
                            var c = device ?? d; c.settings[s.key] = n; rig.updateCustom(c)
                        }), in: s.lo...s.hi)
                    }
                }
            }
            if !d.profile.inputs.isEmpty {
                Section {
                    ForEach(d.profile.inputs) { input in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(input.title)
                                Text(describe(input, d)).font(.caption).foregroundStyle(.secondary)
                                if let s = input.source { Text(s).font(.caption2).foregroundStyle(.tertiary) }
                            }
                            Spacer()
                            if [.cc, .programChange, .note].contains(input.message) {
                                Button("Test") { test(input, d) }.buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("It understands")
                } footer: {
                    Text("Test sends the message once on channel \(d.channel), so you can check the device reacts.")
                }
            }
            if !d.profile.outputs.isEmpty {
                Section {
                    ForEach(d.profile.outputs) { o in
                        LabeledContent(o.title, value: o.count > 1 ? "\(o.name(1)) – \(o.name(o.count))" : "1")
                    }
                } header: {
                    Text("Its controls")
                } footer: {
                    Text("Name a learned control after one of these in Connections → Learn a button or pedal.")
                }
            }
            SongRulesSection(custom: d.id)
            Section {
                Button("Check this device…", systemImage: "checklist") { checking = true }
                Button("Edit what it understands…", systemImage: "slider.horizontal.3") { editingProfile = true }
                Button("Export as a device file…", systemImage: "square.and.arrow.up") { exporting = true }
                Button("Remove \(d.name)", role: .destructive) { rig.removeCustom(id); onRemove() }
            } footer: {
                Text("A device file (.stagedevice) is this profile on its own, to share with another StageCharts user. Removing the device also removes its rules.")
            }
            .sheet(isPresented: $checking) { CheckDeviceView(id: d.id) }
            .sheet(isPresented: $editingProfile) {
                DeviceProfileEditor(profile: d.profile) { p in
                    var c = device ?? d
                    // Changed messages need checking again.
                    if p.inputs != c.profile.inputs { c.checks = nil; c.profile = p; c.profile.verified?.checkedOn = nil }
                    else { c.profile = p }
                    rig.updateCustom(c)
                }
            }
            .fileExporter(isPresented: $exporting, document: DeviceProfileDocument(profile: d.profile),
                          contentType: DeviceProfileDocument.type, defaultFilename: d.profile.name) { _ in }
        }
    }

    private func describe(_ p: DeviceProfile.Port, _ d: CustomDevice) -> String {
        let values = d.profile.settingValues(d.settings)
        let n = p.number?.value(n: 1, settings: values)
        var s: String
        switch p.message {
        case .cc: s = "CC \(n.map(String.init) ?? "?")"
        case .note: s = "Note \(n.map { MIDITrigger.noteName($0) } ?? "?")"
        case .programChange: s = "Program Change"
        default: s = p.message.rawValue
        }
        if p.count > 1, let last = p.number?.value(n: p.count, settings: values), p.message == .cc { s = "CC \(n ?? 0)–\(last)" }
        if let v = p.songValue { s += " · " + (v == "position" ? "one per song in the set" : "the song's \(v)") }
        else if let f = p.value?.fixed { s += " = \(f)" }
        return s
    }

    private func test(_ p: DeviceProfile.Port, _ d: CustomDevice) {
        let value = p.value?.fixed ?? p.value?.range.map { (($0.first ?? 0) + ($0.last ?? 127)) / 2 } ?? 127
        let msgs = d.profile.messages(input: p.id, value: value, channel: d.channel, settings: d.settings)
        midi.send(msgs, output: d.output, label: "\(d.name): test \(p.title)")
    }
}

// MARK: - Profile editor

/// Make or change a device profile: what the device understands (inputs) and the controls it has (outputs).
@available(iOS 18, macOS 14, *)
struct DeviceProfileEditor: View {
    @State var profile: DeviceProfile
    let onSave: (DeviceProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if profile.needsCheck {
                    Section {
                        Label("Drafted by Claude", systemImage: "sparkles")
                        Text(profile.verified?.source ?? "").font(.caption).foregroundStyle(.secondary)
                    } footer: {
                        Text("Each message shows where its number came from. Fix anything that looks wrong, save, then use Check this device on its page before playing with it.")
                    }
                }
                Section {
                    TextField("Name", text: $profile.name, prompt: Text("e.g. Kemper Profiler"))
                    TextField("Maker", text: Binding(get: { profile.maker ?? "" }, set: { profile.maker = $0.isEmpty ? nil : $0 }))
                    Picker("Kind", selection: $profile.kind) {
                        ForEach(DeviceProfile.Kind.allCases.filter { $0 != .stageCharts }, id: \.self) { Text($0.title).tag($0) }
                    }
                    Stepper("Usual channel: \(profile.defaultChannel ?? 1)",
                            value: Binding(get: { profile.defaultChannel ?? 1 }, set: { profile.defaultChannel = $0 }), in: 1...16)
                } footer: {
                    Text("The kind decides which per-song values it shares: a guitar processor's scene and preset stay with the song if you swap processors.")
                }
                Section {
                    ForEach($profile.inputs) { $p in InputRow(port: $p) }
                        .onDelete { profile.inputs.remove(atOffsets: $0) }
                    Button("Add a message it understands", systemImage: "plus") {
                        profile.inputs.append(Self.port(id: "in\(profile.inputs.count + 1)", title: "Message \(profile.inputs.count + 1)", message: .cc, number: 1))
                    }
                } header: {
                    Text("It understands")
                } footer: {
                    Text("From the device's MIDI manual: e.g. scene select = CC 34, preset = Program Change. \"Song's value\" stores a number per song in the set (scene, preset); \"One per song\" sends CC first + position − 1, like a backing-track setlist.")
                }
                Section {
                    ForEach($profile.outputs) { $p in OutputRow(port: $p) }
                        .onDelete { profile.outputs.remove(atOffsets: $0) }
                    Button("Add a control", systemImage: "plus") {
                        profile.outputs.append(Self.port(id: "out\(profile.outputs.count + 1)", title: "Switch", message: .learn, number: nil, repeat: 4))
                    }
                } header: {
                    Text("Its controls (for controllers)")
                } footer: {
                    Text("Switches and pedals it has, e.g. Switch × 8 or Switch with letters ABCDEFGH. What each one sends is learned in Connections.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(profile.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(profile); dismiss() }
                        .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 560)
        #endif
    }

    static func port(id: String, title: String, message: DeviceProfile.Message, number: Int?, repeat: Int? = nil) -> DeviceProfile.Port {
        var json: [String: Any] = ["id": id, "title": title, "message": message.rawValue]
        if let number { json["number"] = number }
        if let `repeat` { json["repeat"] = `repeat` }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(DeviceProfile.Port.self, from: data)
    }
}

/// One input: a title, its message, number and what value it takes.
@available(iOS 18, macOS 14, *)
private struct InputRow: View {
    @Binding var port: DeviceProfile.Port

    enum ValueKind: String, CaseIterable, Identifiable {
        case fixed, songValue, perSong
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fixed: return "Fixed value"
            case .songValue: return "Song's value"
            case .perSong: return "One per song (first + position − 1)"
            }
        }
    }

    private var valueKind: Binding<ValueKind> {
        Binding(get: {
            port.songValue == "position" ? .perSong : port.songValue != nil ? .songValue : .fixed
        }, set: { k in
            switch k {
            case .fixed: port.songValue = nil; port.repeat = nil
            case .songValue: port.songValue = "scene"; port.repeat = nil
            case .perSong:
                port.songValue = "position"; port.repeat = 32
                if let n = port.number?.value(settings: [:]) { port.number = .init(stringLiteral: "\(n) + n - 1") }
            }
            if k != .perSong, let n = port.number?.value(settings: [:]) { port.number = .init(integerLiteral: n) }
        })
    }
    private var number: Binding<Int> {
        Binding(get: { port.number?.value(settings: [:]) ?? 0 }, set: { n in
            port.number = port.songValue == "position" ? .init(stringLiteral: "\(n) + n - 1") : .init(integerLiteral: n)
        })
    }
    private var fixed: Binding<Int> {
        Binding(get: { port.value?.fixed ?? 127 }, set: { v in
            var spec = port.value ?? DeviceProfile.ValueSpec(); spec.fixed = v; port.value = spec
        })
    }

    var body: some View {
        VStack(alignment: .leading) {
            TextField("What it does", text: $port.title, prompt: Text("e.g. Scene select"))
            if let s = port.source { Text("Source: \(s)").font(.caption).foregroundStyle(.secondary) }
            Picker("Message", selection: $port.message) {
                Text("CC").tag(DeviceProfile.Message.cc)
                Text("Program Change").tag(DeviceProfile.Message.programChange)
                Text("Note").tag(DeviceProfile.Message.note)
            }
            if port.message != .programChange {
                Stepper("\(port.message == .note ? "Note" : port.songValue == "position" ? "First CC" : "CC"): \(number.wrappedValue)",
                        value: number, in: 0...127)
            }
            Picker("Value", selection: valueKind) {
                ForEach(ValueKind.allCases) { Text($0.title).tag($0) }
            }
            switch valueKind.wrappedValue {
            case .fixed:
                if port.message != .programChange { Stepper("Value: \(fixed.wrappedValue)", value: fixed, in: 0...127) }
            case .songValue:
                Picker("Which", selection: Binding(get: { port.songValue ?? "scene" }, set: { port.songValue = $0 })) {
                    Text("Scene").tag("scene")
                    Text("Preset").tag("preset")
                }
            case .perSong:
                Stepper("Songs: \(port.repeat ?? 32)", value: Binding(get: { port.repeat ?? 32 }, set: { port.repeat = $0 }), in: 1...128)
            }
        }
        .padding(.vertical, 4)
    }
}

/// One control on a controller: its name and how many there are.
@available(iOS 18, macOS 14, *)
private struct OutputRow: View {
    @Binding var port: DeviceProfile.Port

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Control", text: $port.title, prompt: Text("e.g. Switch, Expression"))
            Stepper("How many: \(port.count)", value: Binding(get: { port.repeat ?? port.count },
                                                              set: { port.repeat = $0; port.labels = nil }), in: 1...32)
            TextField("Named by letters (optional)", text: Binding(get: { port.labels ?? "" },
                                                                    set: { port.labels = $0.isEmpty ? nil : $0.uppercased() }),
                      prompt: Text("e.g. ABCDEFGH"))
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Check this device

/// Sends each message the device understands, one at a time, and asks whether it worked. When every message has
/// worked, the profile is marked checked (an AI-made profile stops showing "unchecked").
@available(iOS 18, macOS 14, *)
struct CheckDeviceView: View {
    let id: UUID
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var results: [String: Bool] = [:]

    private var device: CustomDevice? { rig.profile.customDevices.first { $0.id == id } }
    private func checkable(_ d: CustomDevice) -> [DeviceProfile.Port] {
        d.profile.inputs.filter { [.cc, .programChange, .note].contains($0.message) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let d = device {
                    Section {
                        Text("Press Send for each message and watch \(d.name). It goes out on channel \(d.channel)\(d.output.map { " to \($0)" } ?? " over the network session and the StageCharts output"). Then say whether it did what it says.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Section {
                        ForEach(checkable(d)) { p in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(p.title).fontWeight(.medium)
                                    Spacer()
                                    if let ok = results[p.id] {
                                        Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                            .foregroundStyle(ok ? .green : .red)
                                    }
                                }
                                if let s = p.source { Text("Source: \(s)").font(.caption).foregroundStyle(.secondary) }
                                HStack {
                                    Button("Send") { send(p, d) }
                                    Spacer()
                                    Button("It worked") { results[p.id] = true }
                                    Button("It didn't") { results[p.id] = false }
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.vertical, 4)
                        }
                    } footer: {
                        Text("A message that didn't work: check the device's MIDI channel and that it receives MIDI, then fix the number in Edit what it understands.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Check this device")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() } }
            }
            .onAppear { results = device?.checks ?? [:] }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 480)
        #endif
    }

    private func send(_ p: DeviceProfile.Port, _ d: CustomDevice) {
        let value = p.value?.fixed ?? p.value?.range?.first ?? 127
        midi.send(d.profile.messages(input: p.id, value: value, channel: d.channel, settings: d.settings),
                  output: d.output, label: "\(d.name): check \(p.title)")
    }

    private func save() {
        guard var d = device else { return }
        d.checks = results
        let all = checkable(d)
        if !all.isEmpty, all.allSatisfy({ results[$0.id] == true }) {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            var v = d.profile.verified ?? .init(source: "Made by the player")
            v.checkedOn = f.string(from: Date())
            d.profile.verified = v
        }
        rig.updateCustom(d)
    }
}
