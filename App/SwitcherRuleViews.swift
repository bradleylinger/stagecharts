import SwiftUI
import SwitcherKit
import StageMIDI

/// Picks a switcher and what to do on it, for a song or section rule or a footswitch. Shows the switcher's own
/// input and macro names while it's connected (it connects while this is on screen).
@available(iOS 17, macOS 14, *)
struct SwitcherActionFields: View {
    @Binding var switcher: String
    @Binding var action: SwitcherAction
    @ObservedObject private var store = SwitcherStore.shared

    enum Kind: String, CaseIterable, Identifiable {
        case macro, preview, program, cut, auto, fadeToBlack, key, dsk
        var id: String { rawValue }
        var title: String {
            switch self {
            case .macro: return "Run a macro"
            case .preview: return "Put an input on preview"
            case .program: return "Put an input on program"
            case .cut: return "Cut"
            case .auto: return "Auto transition"
            case .fadeToBlack: return "Fade to black / back"
            case .key: return "Upstream key on / off"
            case .dsk: return "Downstream key on / off"
            }
        }
    }

    private var state: ATEMState? {
        store.switcher(named: switcher).flatMap { s in store.isConnected(s.id) ? store.state(s.id) : nil }
    }

    // Parts of the action.
    private var me: Int {
        switch action {
        case .preview(let m, _), .program(let m, _), .cut(let m), .auto(let m), .fadeToBlack(let m), .upstreamKey(let m, _, _): return m
        default: return 1
        }
    }
    private var input: Int {
        switch action { case .preview(_, let i), .program(_, let i): return i; default: return 1 }
    }
    private var number: Int {
        switch action {
        case .runMacro(let n): return n
        case .upstreamKey(_, let k, _), .downstreamKey(let k, _): return k
        default: return 1
        }
    }
    private var on: Bool? {
        switch action { case .upstreamKey(_, _, let o), .downstreamKey(_, let o): return o; default: return nil }
    }

    private func make(_ k: Kind, me: Int, input: Int, number: Int, on: Bool?) -> SwitcherAction {
        switch k {
        case .macro: return .runMacro(number)
        case .preview: return .preview(me: me, input: input)
        case .program: return .program(me: me, input: input)
        case .cut: return .cut(me: me)
        case .auto: return .auto(me: me)
        case .fadeToBlack: return .fadeToBlack(me: me)
        case .key: return .upstreamKey(me: me, key: number, on: on)
        case .dsk: return .downstreamKey(key: number, on: on)
        }
    }

    private var kind: Kind {
        switch action {
        case .runMacro: return .macro
        case .preview: return .preview
        case .program: return .program
        case .cut: return .cut
        case .auto: return .auto
        case .fadeToBlack: return .fadeToBlack
        case .upstreamKey: return .key
        case .downstreamKey: return .dsk
        }
    }

    private func binding<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> SwitcherAction) -> Binding<T> {
        Binding(get: get, set: { action = set($0) })
    }

    var body: some View {
        Picker("Switcher", selection: $switcher) {
            ForEach(store.switchers) { Text($0.name).tag($0.name) }
            if store.switcher(named: switcher) == nil {
                Text(switcher.isEmpty ? "Choose…" : "\(switcher) (not set up on this device)").tag(switcher)
            }
        }
        Picker("Do", selection: binding({ kind }, { make($0, me: me, input: input, number: number, on: on) })) {
            ForEach(Kind.allCases) { Text($0.title).tag($0) }
        }
        let k = kind
        if [.preview, .program, .cut, .auto, .fadeToBlack, .key].contains(k), (state?.mixEffects ?? 1) > 1 || me > 1 {
            Picker("M/E", selection: binding({ me }, { make(k, me: $0, input: input, number: number, on: on) })) {
                ForEach(1...max(me, state?.mixEffects ?? 4), id: \.self) { Text("M/E \($0)").tag($0) }
            }
        }
        if k == .preview || k == .program { inputPicker(k) }
        if k == .macro { macroPicker }
        if k == .key || k == .dsk {
            let count = (k == .key ? state?.keyers[me - 1] : state?.downstreamKeyers).flatMap { $0 > 0 ? $0 : nil } ?? 4
            Picker(k == .key ? "Key" : "DSK", selection: binding({ number }, { make(k, me: me, input: input, number: $0, on: on) })) {
                ForEach(1...max(count, number), id: \.self) { Text("\(k == .key ? "Key" : "DSK") \($0)").tag($0) }
            }
            Picker("Turn", selection: binding({ on }, { make(k, me: me, input: input, number: number, on: $0) })) {
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
                Text("On / off (toggle)").tag(Bool?.none)
            }
        }
        if let s = store.switcher(named: switcher), state == nil {
            Text("\(s.name): \(store.statusText(s.id)) Names show once it's connected; until then, use numbers.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func inputPicker(_ k: Kind) -> some View {
        let set = binding({ input }, { make(k, me: me, input: $0, number: number, on: on) })
        if let st = state {
            Picker("Input", selection: set) {
                ForEach(st.switchableInputs(me: me - 1)) { Text($0.name).tag($0.id) }
                if st.inputs[input] == nil { Text("Input \(input)").tag(input) }
            }
        } else {
            Stepper("Input: \(input)", value: set, in: 0...9999)
        }
    }

    @ViewBuilder private var macroPicker: some View {
        let set = binding({ number }, { make(.macro, me: me, input: input, number: $0, on: on) })
        if let st = state, !st.usedMacros.isEmpty {
            Picker("Macro", selection: set) {
                ForEach(st.usedMacros, id: \.index) { m in Text("\(m.index + 1). \(m.macro.name)").tag(m.index + 1) }
                if st.macros[number - 1]?.used != true { Text("Macro \(number) (empty)").tag(number) }
            }
        } else {
            Stepper("Macro: \(number)", value: set, in: 1...100)
        }
    }
}

/// Settings → Video switchers → Footswitches: MIDI messages that work a switcher (an MC8 switch running a macro).
@available(iOS 17, macOS 14, *)
struct SwitcherButtonsSection: View {
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var rig = RigStore.shared
    @ObservedObject private var store = SwitcherStore.shared
    @State private var editing: SwitcherButton?

    var body: some View {
        Section {
            ForEach(rig.profile.switcherButtons) { b in
                Button { editing = b } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.name.isEmpty ? b.action.summary.capitalizedFirst : b.name).foregroundStyle(.primary)
                            Text("\(b.switcher): \(b.action.summary)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(b.trigger?.description ?? "No MIDI yet").font(.caption)
                            .foregroundStyle(b.trigger == nil ? Color.orange : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { rig.profile.switcherButtons.remove(atOffsets: $0) }
            Button {
                let b = SwitcherButton(switcher: store.selected?.name ?? store.switchers.first?.name ?? "", action: .runMacro(1))
                rig.profile.switcherButtons.append(b)
                editing = b
            } label: { Label("Add a footswitch…", systemImage: "plus.circle") }
        } header: {
            Text("Footswitches")
        } footer: {
            Text("A MIDI message (e.g. an MC8 switch) that runs a macro, changes a camera or switches a key. Lock on the switcher panel blocks these too. Saved with the rig, so every device sharing the library has them.")
        }
        .sheet(item: $editing) { b in
            if let i = rig.profile.switcherButtons.firstIndex(where: { $0.id == b.id }) {
                SwitcherButtonEditor(button: $rig.profile.switcherButtons[i]) {
                    rig.profile.switcherButtons.removeAll { $0.id == b.id }
                }
            }
        }
        if !store.recent.isEmpty {
            Section("Recently sent by rules and footswitches") {
                ForEach(store.recent, id: \.self) { Text($0).font(.caption.monospaced()) }
            }
        }
    }
}

@available(iOS 17, macOS 14, *)
struct SwitcherButtonEditor: View {
    @Binding var button: SwitcherButton
    var onDelete: () -> Void
    @EnvironmentObject var midi: MIDIController
    @ObservedObject private var store = SwitcherStore.shared
    @Environment(\.dismiss) private var dismiss

    private var isLearning: Bool { midi.learning == .switcherButton(button.id) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. Wide shot)", text: $button.name)
                    HStack {
                        Text("MIDI")
                        Spacer()
                        Text(isLearning ? "Press the switch…" : button.trigger?.description ?? "None")
                            .foregroundStyle(isLearning ? Color.accentColor : .secondary)
                        Button(isLearning ? "Cancel" : "Learn") { midi.startLearning(.switcherButton(button.id)) }
                    }
                    if let n = midi.learnNotice, !isLearning, button.trigger != nil { Text(n).font(.caption).foregroundStyle(.secondary) }
                } footer: {
                    Text("Learn, then press the switch: a CC, note or Program Change on any channel. A CC's release (value 0) is ignored.")
                }
                Section("Switcher") {
                    SwitcherActionFields(switcher: $button.switcher, action: $button.action)
                }
                Section {
                    Button("Do it now", systemImage: "play") {
                        store.perform(button.action, on: button.switcher, manual: true, label: button.name.isEmpty ? "Footswitch" : button.name)
                    }
                    Button("Delete this footswitch", systemImage: "trash", role: .destructive) { dismiss(); onDelete() }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Footswitch")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { store.panelOpened() }
        .onDisappear {
            store.panelClosed()
            if isLearning { midi.learning = nil }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
