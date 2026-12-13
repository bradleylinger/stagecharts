import SwiftUI
import AVFoundation

// Production → Stream: an NDI® source's video (ProPresenter's NDI output, OBS, NDI cameras or converters).
// By default it uses NDI's low-bandwidth preview stream, which is plenty for a monitor and easy on Wi-Fi.
// NDI® is a registered trademark of Vizrt NDI AB.

@MainActor
final class StreamNDI: ObservableObject {
    static let shared = StreamNDI()

    @Published private(set) var sources: [String] = []
    @Published var selected: String? = UserDefaults.standard.string(forKey: "stream.ndiSource") {
        didSet { UserDefaults.standard.set(selected, forKey: "stream.ndiSource"); if showing { connect() } }
    }
    @Published var fullQuality = UserDefaults.standard.bool(forKey: "stream.ndiFull") {
        didSet { UserDefaults.standard.set(fullQuality, forKey: "stream.ndiFull"); if showing { connect() } }
    }
    @Published private(set) var receiving = false

    let layer = AVSampleBufferDisplayLayer()
    private var finder: NDIFinder?
    private var receiver: NDIReceiver?
    private var looking: Task<Void, Never>?
    private var showing = false

    private init() { layer.videoGravity = .resizeAspect }

    func show() {
        guard NDI.available, !showing else { return }
        showing = true
        if finder == nil { finder = NDIFinder() }
        let finder = finder
        looking = Task.detached { [weak self] in
            while !Task.isCancelled {
                let found = finder?.sources() ?? []
                await self?.update(found)
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        connect()
    }

    private func update(_ found: [String]) { if sources != found { sources = found } }

    func hide() {
        showing = false
        looking?.cancel(); looking = nil
        receiver?.stop(); receiver = nil
        receiving = false
    }

    private func connect() {
        receiver?.stop(); receiver = nil
        receiving = false
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true) {}
        guard let name = selected, let r = NDIReceiver(source: name, preview: !fullQuality) else { return }
        let renderer = layer.sampleBufferRenderer
        r.onFrame = { pixels in
            guard let sample = pixels.displaySampleBuffer() else { return }
            if renderer.status == .failed { renderer.flush() }
            renderer.enqueue(sample)
        }
        r.onReceiving = { on in Task { @MainActor [weak self] in self?.receiving = on } }
        receiver = r
        r.start()
    }
}

struct StreamNDISection: View {
    @ObservedObject private var ndi = StreamNDI.shared
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if NDI.available {
            available
        } else {
            #if os(macOS)
            VStack(alignment: .leading, spacing: 8) {
                Text("NDI® video").font(.title3.weight(.semibold))
                Text("To watch NDI sources here, like ProPresenter's NDI output, OBS or NDI cameras, install the free NDI runtime on this Mac, then open this page again.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Link("Get the NDI runtime", destination: NDI.runtimeURL)
                    Text("·").foregroundStyle(.secondary)
                    Link("About NDI", destination: NDI.homeURL)
                }
                .font(.callout)
                trademark
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
            #endif
        }
    }

    private var available: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("NDI® video").font(.title3.weight(.semibold))
                Spacer()
                Picker("Source", selection: $ndi.selected) {
                    Text("Off").tag(String?.none)
                    ForEach(ndi.sources, id: \.self) { s in Text(s).tag(Optional(s)) }
                    if let s = ndi.selected, !ndi.sources.contains(s) { Text("\(s) (not found)").tag(Optional(s)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if ndi.selected == nil {
                Text(ndi.sources.isEmpty
                     ? "Looking for NDI sources on this network… ProPresenter, OBS and NDI cameras show up here when they're sending."
                     : "Choose a source to watch it here.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ZStack {
                    LayerView(layer: ndi.layer)
                    if !ndi.receiving {
                        VStack(spacing: 6) {
                            ProgressView()
                            Text("Waiting for video…").font(.callout)
                        }
                        .foregroundStyle(.white)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Toggle("Full quality (uses much more of the network)", isOn: $ndi.fullQuality)
                    .font(.callout)
            }
            HStack(spacing: 4) {
                trademark
                Link("ndi.video", destination: NDI.homeURL).font(.caption2)
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { ndi.show() }
        .onDisappear { ndi.hide() }
        // iPhone/iPad suspend networking in the background: let go of NDI there and pick it up again on return.
        .onChange(of: phase) { _, now in
            if now == .background { ndi.hide() } else if now == .active { ndi.show() }
        }
    }

    private var trademark: some View {
        Text("NDI® is a registered trademark of Vizrt NDI AB.").font(.caption2).foregroundStyle(.secondary)
    }
}

#if os(macOS)
private struct LayerView: NSViewRepresentable {
    let layer: CALayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#else
private struct LayerView: UIViewRepresentable {
    let layer: CALayer
    final class Host: UIView {
        var hosted: CALayer?
        override func layoutSubviews() { super.layoutSubviews(); hosted?.frame = bounds }
    }
    func makeUIView(context: Context) -> UIView {
        let view = Host()
        view.hosted = layer
        view.layer.addSublayer(layer)
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
