import SwiftUI
import SwitcherKit
import StageMIDI

/// Picks a switcher and what to do on it, for a song or section rule or a footswitch. Shows the switcher's own
/// input and macro names while it's connected (it connects while this is on screen).
@available(iOS 17, macOS 14, *)
struct SwitcherActionFields: View {
    @Binding var switcher: String
    @Binding var action: SwitcherAction
    /// A footswitch's "on while the switch is on" (nil: a rule, which has no switch).
    var follow: Binding<Bool?>? = nil
    /// Hides the switcher picker (the footswitch editor has its own).
    var showsSwitcher = true
    @ObservedObject private var store = SwitcherStore.shared

    enum Kind: String, CaseIterable, Identifiable {
        case macro, preview, program, cut, auto, fadeToBlack, key, dsk, dskCut, transitionStyle, aux
        case streaming, recording, stopMacro, continueMacro, tBar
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
            case .dsk: return "Downstream key on / off (mix)"
            case .dskCut: return "Downstream key on / off (cut)"
            case .transitionStyle: return "Set the transition style"
            case .aux: return "Put an input on an aux output"
            case .streaming: return "Start / stop streaming"
            case .recording: return "Start / stop recording"
            case .stopMacro: return "Stop the running macro"
            case .continueMacro: return "Continue a paused macro"
            case .tBar: return "T-bar (expression pedal)"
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
        switch action { case .preview(_, let i), .program(_, let i), .aux(_, let i): return i; default: return 1 }
    }
    private var number: Int {
        switch action {
        case .runMacro(let n): return n
        case .upstreamKey(_, let k, _), .downstreamKey(let k, _), .downstreamKeyCut(let k, _): return k
        case .aux(let o, _): return o
        case .transitionStyle(_, let st): return st
        default: return 1
        }
    }
    private var on: Bool? {
        switch action {
        case .upstreamKey(_, _, let o), .downstreamKey(_, let o), .downstreamKeyCut(_, let o), .streaming(let o), .recording(let o): return o
        default: return nil
        }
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
        case .dskCut: return .downstreamKeyCut(key: number, on: on)
        case .transitionStyle: return .transitionStyle(me: me, style: min(4, max(0, number)))
        case .aux: return .aux(output: max(1, number), input: input)
        case .streaming: return .streaming(on: on)
        case .recording: return .recording(on: on)
        case .stopMacro: return .stopMacro
        case .continueMacro: return .continueMacro
        case .tBar: return .tBar(me: me)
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
        case .downstreamKeyCut: return .dskCut
        case .transitionStyle: return .transitionStyle
        case .aux: return .aux
        case .streaming: return .streaming
        case .recording: return .recording
        case .stopMacro: return .stopMacro
        case .continueMacro: return .continueMacro
        case .tBar: return .tBar
        }
    }

    /// The T-bar needs a pedal, so only footswitches offer it.
    private var kinds: [Kind] { Kind.allCases.filter { $0 != .tBar || follow != nil } }

    /// On / off / toggle, and for a footswitch, following the switch.
    private enum Turn: Hashable { case on, off, toggle, follow }

    private func binding<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> SwitcherAction) -> Binding<T> {
        Binding(get: get, set: { action = set($0) })
    }

    var body: some View {
        if showsSwitcher {
            Picker("Switcher", selection: $switcher) {
                ForEach(store.switchers) { Text($0.name).tag($0.name) }
                if store.switcher(named: switcher) == nil {
                    Text(switcher.isEmpty ? "Choose…" : "\(switcher) (not set up on this device)").tag(switcher)
                }
            }
        }
        Picker("Do", selection: binding({ kind }, { make($0, me: me, input: input, number: $0 == .transitionStyle ? 0 : number, on: on) })) {
            ForEach(kinds) { Text($0.title).tag($0) }
        }
        let k = kind
        if [.preview, .program, .cut, .auto, .fadeToBlack, .key, .tBar, .transitionStyle].contains(k), (state?.mixEffects ?? 1) > 1 || me > 1 {
            Picker("M/E", selection: binding({ me }, { make(k, me: $0, input: input, number: number, on: on) })) {
                ForEach(1...max(me, state?.mixEffects ?? 4), id: \.self) { Text("M/E \($0)").tag($0) }
            }
        }
        if k == .aux {
            Stepper("Aux output \(number)", value: binding({ number }, { make(k, me: me, input: input, number: $0, on: on) }), in: 1...24)
        }
        if k == .preview || k == .program || k == .aux { inputPicker(k) }
        if k == .macro { macroPicker }
        if k == .transitionStyle {
            Picker("Style", selection: binding({ number }, { make(k, me: me, input: input, number: $0, on: on) })) {
                ForEach(SwitcherAction.styleNames.indices, id: \.self) { Text(SwitcherAction.styleNames[$0]).tag($0) }
            }
        }
        if k == .key || k == .dsk || k == .dskCut {
            let count = (k == .key ? state?.keyers[me - 1] : state?.downstreamKeyers).flatMap { $0 > 0 ? $0 : nil } ?? 4
            Picker(k == .key ? "Key" : "DSK", selection: binding({ number }, { make(k, me: me, input: input, number: $0, on: on) })) {
                ForEach(1...max(count, number), id: \.self) { Text("\(k == .key ? "Key" : "DSK") \($0)").tag($0) }
            }
        }
        if [.key, .dsk, .dskCut, .streaming, .recording].contains(k) {
            let starts = k == .streaming || k == .recording
            Picker("Turn", selection: Binding<Turn>(
                get: { follow?.wrappedValue == true ? .follow : on.map { $0 ? .on : .off } ?? .toggle },
                set: { t in
                    follow?.wrappedValue = t == .follow ? true : nil
                    action = make(k, me: me, input: input, number: number, on: t == .on ? true : t == .off ? false : nil)
                })) {
                Text(starts ? "Start" : "On").tag(Turn.on)
                Text(starts ? "Stop" : "Off").tag(Turn.off)
                Text(starts ? "Start / stop (toggle)" : "On / off (toggle)").tag(Turn.toggle)
                if follow != nil { Text(starts ? "While the switch is on" : "On while the switch is on").tag(Turn.follow) }
            }
        }
        if k == .tBar {
            Text("Heel to toe runs a transition; the next sweep back runs another, like the switcher's own T-bar. Learn it by rocking the pedal.")
                .font(.caption).foregroundStyle(.secondary)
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

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
