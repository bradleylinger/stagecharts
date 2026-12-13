import Foundation
import CoreMedia
import CoreVideo

// NDI® video in, for Production → Stream. NDI® is a registered trademark of Vizrt NDI AB (https://ndi.video).
//
// On a Mac, Cues uses the NDI runtime installed on that Mac (the free "NDI Tools" or the NDI runtime from
// https://ndi.link/NDIRedistV6Apple); it isn't bundled with Cues. On iPhone and iPad the NDI library is built in
// (NDI_IOS builds only). This file only finds sources and receives their video; it never sends.

enum NDI {
    /// The library's function table: nil when the runtime isn't installed (Mac) or isn't built in.
    nonisolated(unsafe) static let api: UnsafePointer<NDIlib_v6>? = load()
    static var available: Bool { api != nil }
    /// Where Mac users get the runtime (the SDK's NDILIB_REDIST_URL).
    static let runtimeURL = URL(string: "https://ndi.link/NDIRedistV6Apple")!
    static let homeURL = URL(string: "https://ndi.video/")!

    private static func load() -> UnsafePointer<NDIlib_v6>? {
        #if os(macOS)
        var folders: [String] = []
        if let d = ProcessInfo.processInfo.environment["NDI_RUNTIME_DIR_V6"] { folders.append(d) }
        folders += ["/usr/local/lib", "/Library/NDI SDK for Apple/lib/macOS"]
        typealias Load = @convention(c) () -> UnsafePointer<NDIlib_v6>?
        for folder in folders {
            guard let handle = dlopen(folder + "/libndi.dylib", RTLD_LOCAL | RTLD_LAZY),
                  let symbol = dlsym(handle, "NDIlib_v6_load") else { continue }
            if let api = unsafeBitCast(symbol, to: Load.self)(), api.pointee.initialize?() == true { return api }
        }
        return nil
        #elseif NDI_IOS
        guard let api = NDIlib_v6_load(), api.pointee.initialize?() == true else { return nil }
        return api
        #else
        return nil
        #endif
    }
}

/// Lists the NDI sources on the network (and on this device).
final class NDIFinder: @unchecked Sendable {
    private let api: UnsafePointer<NDIlib_v6>
    private let instance: NDIlib_find_instance_t

    init?() {
        guard let api = NDI.api, let create = api.pointee.find_create_v2 else { return nil }
        var settings = NDIlib_find_create_t()
        settings.show_local_sources = true
        guard let instance = create(&settings) else { return nil }
        self.api = api
        self.instance = instance
    }

    deinit { api.pointee.find_destroy?(instance) }

    /// Source names as NDI shows them: "MACHINE (Source name)".
    func sources() -> [String] {
        var count: UInt32 = 0
        guard let list = api.pointee.find_get_current_sources?(instance, &count) else { return [] }
        return (0..<Int(count)).compactMap { i in list[i].p_ndi_name.map { String(cString: $0) } }
    }
}

/// Receives one source's video on a thread of its own and hands over each frame as a BGRA pixel buffer.
final class NDIReceiver: @unchecked Sendable {
    let source: String
    /// The low-bandwidth preview stream (a fraction of the network use; plenty for a monitor) or full quality.
    let preview: Bool
    var onFrame: ((CVPixelBuffer) -> Void)?
    /// True while frames keep arriving; false after a couple of seconds without one.
    var onReceiving: ((Bool) -> Void)?

    private let api: UnsafePointer<NDIlib_v6>
    private let lock = NSLock()
    private var running = false
    private var thread: Thread?
    private var pool: CVPixelBufferPool?
    private var poolSize = (0, 0)

    init?(source: String, preview: Bool = true) {
        guard let api = NDI.api else { return nil }
        self.api = api
        self.source = source
        self.preview = preview
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        running = true
        let t = Thread { [weak self] in self?.run() }
        t.name = "NDI receive"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    func stop() {
        lock.lock(); running = false; lock.unlock()
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func run() {
        let name = strdup(source), me = strdup("Cues")
        defer { free(name); free(me) }
        var settings = NDIlib_recv_create_v3_t()
        settings.source_to_connect_to.p_ndi_name = UnsafePointer(name)
        settings.color_format = NDIlib_recv_color_format_BGRX_BGRA
        settings.bandwidth = preview ? NDIlib_recv_bandwidth_lowest : NDIlib_recv_bandwidth_highest
        settings.allow_video_fields = false
        settings.p_ndi_recv_name = UnsafePointer(me)
        guard let recv = api.pointee.recv_create_v3?(&settings) else { onReceiving?(false); return }
        defer { api.pointee.recv_destroy?(recv) }

        var lastFrame = Date.distantPast
        var receiving = false
        while isRunning {
            var video = NDIlib_video_frame_v2_t()
            let type = api.pointee.recv_capture_v3?(recv, &video, nil, nil, 500) ?? NDIlib_frame_type_none
            if type == NDIlib_frame_type_video {
                if let buffer = pixelBuffer(video) { onFrame?(buffer) }
                api.pointee.recv_free_video_v2?(recv, &video)
                lastFrame = Date()
                if !receiving { receiving = true; onReceiving?(true) }
            } else if receiving && Date().timeIntervalSince(lastFrame) > 2 {
                receiving = false
                onReceiving?(false)
            }
        }
    }

    /// Copies an NDI frame (BGRA or BGRX) into a pixel buffer the display layer can use.
    private func pixelBuffer(_ v: NDIlib_video_frame_v2_t) -> CVPixelBuffer? {
        let w = Int(v.xres), h = Int(v.yres)
        guard w > 0, h > 0, let src = v.p_data,
              v.FourCC == NDIlib_FourCC_video_type_BGRA || v.FourCC == NDIlib_FourCC_video_type_BGRX else { return nil }
        if pool == nil || poolSize != (w, h) {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
            poolSize = (w, h)
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        guard let dst = CVPixelBufferGetBaseAddress(out) else { return nil }
        let dstStride = CVPixelBufferGetBytesPerRow(out)
        let srcStride = Int(v.line_stride_in_bytes) > 0 ? Int(v.line_stride_in_bytes) : w * 4
        let row = min(w * 4, srcStride, dstStride)
        for y in 0..<h { memcpy(dst + y * dstStride, src + y * srcStride, row) }
        if v.FourCC == NDIlib_FourCC_video_type_BGRX {      // no alpha: make it opaque
            for y in 0..<h {
                let p = (dst + y * dstStride).assumingMemoryBound(to: UInt8.self)
                for x in 0..<w { p[x * 4 + 3] = 255 }
            }
        }
        return out
    }
}

extension CVPixelBuffer {
    /// A sample buffer to show right away on an AVSampleBufferDisplayLayer.
    func displaySampleBuffer() -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: self, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: self, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
