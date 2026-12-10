import SwiftUI
import StageMIDI

/// "from → to" with an optional note under it.
@available(iOS 18, macOS 14, *)
struct ConnectionRow: View {
    let from: String
    let to: String
    var note: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(from)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Text(to)
            }
            if !note.isEmpty { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// A controller → StageCharts connection being learned or renamed.
struct ControlEdit: Identifiable {
    let id = UUID()
    var action: StageAction
    var trigger: MIDITrigger?           // nil = new: learn one
}

/// Learn a button or pedal for a StageCharts action, and name it after the controller part.
@available(iOS 18, macOS 14, *)
struct ControlConnectionEditor: View {
    @ObservedObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var action: StageAction
    @State private var trigger: MIDITrigger?
    @State private var name = ""
    private let isNew: Bool
    /// The mapping before anything was learned here, for Cancel.
    @State private var before: MIDIMapping?

    init(midi: MIDIController, edit: ControlEdit) {
        self.midi = midi
        _action = State(initialValue: edit.action)
        _trigger = State(initialValue: edit.trigger)
        isNew = edit.trigger == nil
    }

    /// "Morningstar MC8 Switch A"… for each controller in the rig.
    private var partNames: [(device: String, names: [String])] {
        rig.kinds.compactMap { k -> (String, [String])? in
            guard let p = rig.profile.deviceProfile(k), p.kind == .controller else { return nil }
            let names = p.outputs.flatMap { port in (1...port.count).map { "\(p.name) \(port.name($0))" } }
            return (p.name, names)
        } + rig.profile.customDevices.filter { !$0.profile.outputs.isEmpty }.map { ($0.name, $0.partNames) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        Picker("StageCharts action", selection: $action) {
                            ForEach(StageAction.allCases) { Text($0.title).tag($0) }
                        }
                        HStack {
                            Text(trigger.map { "Message: \($0)" } ?? "Press Learn, then the button or pedal")
                                .foregroundStyle(trigger == nil ? .secondary : .primary)
                            Spacer()
                            Button(midi.learning == .addAction(action) ? "Listening…" : "Learn") {
                                undoEarlier()
                                midi.lastLearned = nil
                                midi.startLearning(.addAction(action))
                            }
                        }
                        if let n = midi.learnNotice, trigger != nil { Text(n).font(.caption).foregroundStyle(.secondary) }
                        MIDIEntryFields(initial: trigger, ccOnly: action.isContinuous, showsChannel: midi.mapping.listenChannel == 0,
                                        defaultChannel: max(1, midi.mapping.listenChannel)) { m in
                            undoEarlier()
                            midi.enter(m, for: .addAction(action))
                        }
                    } else {
                        LabeledContent("StageCharts action", value: action.title)
                        LabeledContent("Message", value: trigger.map { "\($0)" } ?? "")
                    }
                } footer: {
                    if isNew { Text("Scroll position and Go to section need a knob or pedal (a CC); the others take any button. Controller not here? Type in what it sends instead.") }
                }
                if trigger != nil {
                    Section {
                        TextField("Name", text: $name, prompt: Text("e.g. MC8 Switch A"))
                        ForEach(partNames, id: \.device) { d in
                            Picker("\(d.device) part", selection: Binding(get: { d.names.contains(name) ? name : "" },
                                                                          set: { if !$0.isEmpty { name = $0 } })) {
                                Text("Choose…").tag("")
                                ForEach(d.names, id: \.self) { Text($0).tag($0) }
                            }
                        }
                    } header: {
                        Text("What is it?")
                    } footer: {
                        Text("Shown in MIDI mapping in place of the bare message. Names are saved with your rig, so every device sharing the library sees them.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isNew ? "Learn a control" : "Control")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }.disabled(trigger == nil)
                }
            }
            .onAppear {
                before = midi.mapping
                if let t = trigger { name = rig.profile.controlNames[t.nameKey] ?? "" }
            }
            .onChange(of: midi.lastLearned) { _, t in
                guard let t, isNew else { return }
                trigger = t
                name = rig.profile.controlNames[t.nameKey] ?? name
            }
            .onChange(of: action) { _, _ in if midi.learning != nil { midi.learning = nil } }
            .learnConflictAlert(midi) { if case .addAction = $0.target { return true }; return false }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 360)
        #endif
    }

    /// Learning or typing again here replaces what this editor set, rather than adding a second control.
    private func undoEarlier() {
        guard isNew, trigger != nil, let before else { return }
        midi.mapping = before
        trigger = nil
        midi.lastLearned = nil
    }

    /// A control learned here is already live: Cancel takes it back out.
    private func cancel() {
        midi.learning = nil
        if isNew, trigger != nil, let before { midi.mapping = before }
    }

    private func save() {
        midi.learning = nil
        guard let t = trigger else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        rig.profile.controlNames[t.nameKey] = n.isEmpty ? nil : n
    }
}
