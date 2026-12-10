import Foundation
import Compression

/// Reads ZIP archives: stored and deflated entries, ZIP64 sizes and offsets. Enough for the backups and documents
/// other apps write (an OnSong .backup, a .docx, a .pages preview). iOS has no unzip of its own.
public struct ZipArchive {
    public struct Entry: Hashable {
        public let path: String
        public let size: UInt64
        let compressedSize: UInt64
        let method: UInt16
        let flags: UInt16
        let localHeaderOffset: UInt64
        public var isDirectory: Bool { path.hasSuffix("/") }
    }

    public enum ZipError: LocalizedError {
        case notZip, encrypted(String), unsupportedMethod(String, UInt16), corrupt(String), unsafePath(String), tooLarge(String)
        public var errorDescription: String? {
            switch self {
            case .notZip: return "It isn't a zip archive."
            case .encrypted(let p): return "“\(p)” is password-protected."
            case .unsupportedMethod(let p, let m): return "“\(p)” is compressed in a way StageCharts can't read (method \(m))."
            case .corrupt(let why): return "The archive is damaged (\(why))."
            case .unsafePath(let p): return "The archive has a file outside its own folder (“\(p)”)."
            case .tooLarge(let p): return "“\(p)” is too large to unpack."
            }
        }
    }

    /// Anything bigger is refused rather than unpacked into memory (a damaged or hostile size field).
    public static let maxEntrySize: UInt64 = 1 << 31

    private let data: Data
    public let entries: [Entry]

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        self.entries = try Self.centralDirectory(data)
    }

    public func entry(_ path: String) -> Entry? { entries.first { $0.path == path } }

    /// An entry's contents.
    public func contents(of e: Entry) throws -> Data {
        guard e.flags & 1 == 0 else { throw ZipError.encrypted(e.path) }
        guard e.size <= Self.maxEntrySize, e.compressedSize <= Self.maxEntrySize else { throw ZipError.tooLarge(e.path) }
        let local = Int(e.localHeaderOffset)
        guard local >= 0, local + 30 <= data.count, data.u32(local) == 0x04034b50 else { throw ZipError.corrupt("local header of \(e.path)") }
        let start = local + 30 + Int(data.u16(local + 26)) + Int(data.u16(local + 28))
        let end = start + Int(e.compressedSize)
        guard start <= end, end <= data.count else { throw ZipError.corrupt("data of \(e.path)") }
        let raw = data.subdata(in: data.startIndex + start ..< data.startIndex + end)
        switch e.method {
        case 0:
            return raw
        case 8:
            return try Self.inflate(raw, size: Int(e.size), path: e.path)
        default:
            throw ZipError.unsupportedMethod(e.path, e.method)
        }
    }

    /// Unpacks every file (or those `include` accepts) under `folder`, keeping their paths. Refuses any entry that
    /// would land outside `folder` ("../", an absolute path). Skips macOS's "__MACOSX" resource forks.
    public func extract(to folder: URL, include: (Entry) -> Bool = { _ in true }) throws {
        let fm = FileManager.default
        let root = folder.standardizedFileURL
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for e in entries where !e.isDirectory && include(e) {
            if e.path.hasPrefix("__MACOSX/") || e.path.contains("/__MACOSX/") { continue }
            let dest = try Self.safeDestination(e.path, in: root)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents(of: e).write(to: dest, options: .atomic)
        }
    }

    static func safeDestination(_ path: String, in root: URL) throws -> URL {
        let parts = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true)
        guard !path.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0 == ".." }) else { throw ZipError.unsafePath(path) }
        let dest = parts.reduce(root) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
        guard dest.path.hasPrefix(root.path + "/") else { throw ZipError.unsafePath(path) }
        return dest
    }

    // MARK: Reading

    private static func centralDirectory(_ data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw ZipError.notZip }
        // End of central directory: in the last 64 KB (it can be followed by a comment).
        var eocd = -1
        let lowest = max(0, data.count - 22 - 65_535)
        var i = data.count - 22
        while i >= lowest {
            if data.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }
        var count = UInt64(data.u16(eocd + 10))
        var cdSize = UInt64(data.u32(eocd + 12))
        var cdOffset = UInt64(data.u32(eocd + 16))
        // ZIP64: the real numbers are in the ZIP64 end record, found through its locator just before.
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF, eocd >= 20, data.u32(eocd - 20) == 0x07064b50 {
            let rec = Int(data.u64(eocd - 20 + 8))
            guard rec >= 0, rec + 56 <= data.count, data.u32(rec) == 0x06064b50 else { throw ZipError.corrupt("ZIP64 end record") }
            count = data.u64(rec + 32)
            cdSize = data.u64(rec + 40)
            cdOffset = data.u64(rec + 48)
        }
        guard cdOffset + cdSize <= UInt64(data.count) else { throw ZipError.corrupt("central directory out of range") }

        var entries: [Entry] = []
        var p = Int(cdOffset)
        for _ in 0..<count {
            guard p + 46 <= data.count, data.u32(p) == 0x02014b50 else { throw ZipError.corrupt("central directory entry") }
            let flags = data.u16(p + 8)
            let method = data.u16(p + 10)
            var compressed = UInt64(data.u32(p + 20))
            var size = UInt64(data.u32(p + 24))
            let nameLen = Int(data.u16(p + 28)), extraLen = Int(data.u16(p + 30)), commentLen = Int(data.u16(p + 32))
            var offset = UInt64(data.u32(p + 42))
            guard p + 46 + nameLen + extraLen + commentLen <= data.count else { throw ZipError.corrupt("entry name") }
            let nameData = data.subdata(in: data.startIndex + p + 46 ..< data.startIndex + p + 46 + nameLen)
            // Bit 11: UTF-8 names. Older tools write the DOS code page; Latin-1 is close enough for file names.
            let name = String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            // ZIP64 extra field: the 64-bit values, in order, for each 32-bit field that's maxed out.
            var e = p + 46 + nameLen
            let extraEnd = e + extraLen
            while e + 4 <= extraEnd {
                let id = data.u16(e), len = Int(data.u16(e + 2))
                if id == 0x0001 {
                    var q = e + 4
                    if size == 0xFFFF_FFFF, q + 8 <= e + 4 + len { size = data.u64(q); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= e + 4 + len { compressed = data.u64(q); q += 8 }
                    if offset == 0xFFFF_FFFF, q + 8 <= e + 4 + len { offset = data.u64(q) }
                }
                e += 4 + len
            }
            entries.append(Entry(path: name, size: size, compressedSize: compressed, method: method, flags: flags,
                                 localHeaderOffset: offset))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    /// Raw DEFLATE (what zip stores; Apple's ZLIB algorithm is raw DEFLATE without the zlib header).
    private static func inflate(_ raw: Data, size: Int, path: String) throws -> Data {
        guard size > 0 else { return Data() }
        guard !raw.isEmpty else { throw ZipError.corrupt("no data for \(path)") }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipError.corrupt("couldn't inflate \(path)") }
        return out
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt16.self)) }
    }
    func u32(_ at: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
    }
    func u64(_ at: Int) -> UInt64 {
        withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
    }
}
