import SwiftUI
@preconcurrency import AVFoundation

// Production → Stream: the program picture from a USB video source on this Mac or iPad. An ATEM Mini's USB-C
// port shows up as a camera (its program output), and so does a USB capture card fed from the switcher's
// HDMI out. Near-zero delay, no extra software. Off until someone picks a source, so nobody is asked for camera
// access just for opening the page.

@MainActor
final class StreamVideo: ObservableObject {
    static let shared = StreamVideo()

    struct Source: Identifiable, Hashable { let id: String; let name: String }

    @Published private(set) var sources: [Source] = []
    @Published var selectedID: String? = UserDefaults.standard.string(forKey: "stream.videoSource") {
        didSet {
            UserDefaults.standard.set(selectedID, forKey: "stream.videoSource")
            if showing { restart() }
        }
    }
    @Published private(set) var problem: String?
    /// The selected source isn't plugged in right now.
    @Published private(set) var missing = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "stream.video")
    private var showing = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh(); if self?.showing == true { self?.restart() } }
            })
        }
        refresh()
    }

    /// Video sources plugged into this device: USB first; on a Mac, its other cameras after them.
    func refresh() {
        #if os(macOS)
        let types: [AVCaptureDevice.DeviceType] = [.external, .builtInWideAngleCamera, .continuityCamera]
        #else
        let types: [AVCaptureDevice.DeviceType] = [.external]
        #endif
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        sources = devices.sorted { ($0.deviceType == .external ? 0 : 1) < ($1.deviceType == .external ? 0 : 1) }
            .map { Source(id: $0.uniqueID, name: $0.localizedName) }
        missing = selectedID != nil && !sources.contains { $0.id == selectedID }
    }

    func show() {
        showing = true
        restart()
    }

    func hide() {
        showing = false
        let session = session
        queue.async { session.stopRunning() }
    }

    private func restart() {
        problem = nil
        refresh()
        guard let id = selectedID, let device = AVCaptureDevice(uniqueID: id) else {
            let session = session
            queue.async { session.stopRunning() }
            return
        }
        Task {
            guard await Self.allowed() else {
                problem = "Cues doesn't have access to video sources. Allow it in Settings → Privacy & Security → Camera."
                return
            }
            let session = session
            queue.async {
                session.beginConfiguration()
                for input in session.inputs { session.removeInput(input) }
                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    if session.canAddInput(input) { session.addInput(input) }
                    session.commitConfiguration()
                    if !session.isRunning { session.startRunning() }
                } catch {
                    session.commitConfiguration()
                    let message = error.localizedDescription
                    Task { @MainActor in self.problem = "Couldn't open \(device.localizedName): \(message)" }
                }
            }
        }
    }

    private static func allowed() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// The program picture and the source menu.
struct StreamVideoSection: View {
    @ObservedObject private var video = StreamVideo.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Program video").font(.title3.weight(.semibold))
                Spacer()
                Picker("Source", selection: $video.selectedID) {
                    Text("Off").tag(String?.none)
                    ForEach(video.sources) { s in Text(s.name).tag(Optional(s.id)) }
                    if video.missing, let id = video.selectedID { Text("Not connected").tag(Optional(id)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if video.selectedID == nil {
                Text(video.sources.isEmpty
                     ? "Connect the switcher's USB-C port, or a USB capture card fed from its HDMI out, to this \(Self.deviceWord) to see the program here."
                     : "Choose the switcher's USB video to see the program here.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let problem = video.problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            } else if video.missing {
                Text("The video source isn't connected. Plug it back in, or choose another.").font(.callout).foregroundStyle(.secondary)
            } else {
                VideoPreview(session: video.session)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { video.show() }
        .onDisappear { video.hide() }
    }

    private static var deviceWord: String {
        #if os(macOS)
        "Mac"
        #else
        "iPad"
        #endif
    }
}

#if os(macOS)
private struct VideoPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#else
private struct VideoPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> UIView {
        let view = PreviewView()
        let layer = view.layer as! AVCaptureVideoPreviewLayer
        layer.session = session
        layer.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
