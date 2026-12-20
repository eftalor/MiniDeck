import AppKit
import CryptoKit
import ImageIO
import MiniDeckCore

/// Small on-disk caches in ~/Library/Caches/local.minideck, so things already seen show up
/// instantly and don't have to be asked of Music (or the internet) again.
/// Everything here is safe to delete; it's rebuilt as needed.
enum Cache {
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.minideck", isDirectory: true)
    /// Disk writes and cleanup run here, off the main thread.
    static let io = DispatchQueue(label: "minideck.cache", qos: .utility)

    /// The folders, created once per launch (on first use; `static let` is thread-safe).
    static let artDir = make("art")
    static let tracksDir = make("tracks")
    static let rootDir = make(".")

    private static func make(_ name: String) -> URL {
        let d = name == "." ? root : root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A file name for any key (playlist IDs and album names can contain anything).
    static func fileName(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Album art, by artist and album: songs from the same album share one picture.
enum ArtCache {
    /// NSCache is thread-safe; it's used from main and from `Cache.io`.
    nonisolated(unsafe) private static let memory: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>(); c.countLimit = 60; return c
    }()
    private static let maxDiskBytes = 50 * 1024 * 1024
    private static let maxPixels: CGFloat = 600

    /// "" when there's nothing to key on.
    static func key(artist: String, album: String, name: String) -> String {
        let a = artist.lowercased().trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return "" }
        let al = album.lowercased().trimmingCharacters(in: .whitespaces)
        return al.isEmpty ? "\(a)||\(name.lowercased())" : "\(a)|\(al)"
    }

    private static func file(_ key: String) -> URL {
        Cache.artDir.appendingPathComponent(Cache.fileName(key) + ".jpg")
    }

    /// From memory, else from disk (a small JPEG, quick to read). Nil if never seen.
    static func image(for key: String) -> NSImage? {
        guard !key.isEmpty else { return nil }
        if let img = memory.object(forKey: key as NSString) { return img }
        let url = file(key)
        guard let img = NSImage(contentsOf: url) else { return nil }
        memory.setObject(img, forKey: key as NSString)
        // Touch it, so cleanup removes the least recently used pictures first.
        Cache.io.async { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
        return img
    }

    /// Keep a picture: `image` in memory now, and `data` (the image file it came from) on disk as
    /// a JPEG of at most 600 px (Music's own art can be several MB).
    @MainActor static func store(_ data: Data, image: NSImage, for key: String) {
        guard !key.isEmpty else { return }
        memory.setObject(image, forKey: key as NSString)
        let url = file(key)
        Cache.io.async {
            guard let jpg = jpeg(data) else { return }
            try? jpg.write(to: url, options: .atomic)
            // Keep the small version in memory too, not Music's full-size original.
            if let small = NSImage(data: jpg) { memory.setObject(small, forKey: key as NSString) }
            pruneIfNeeded()
        }
    }

    private static func jpeg(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let scale = min(1, maxPixels / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// Only used on `Cache.io`.
    nonisolated(unsafe) private static var writesSincePrune = 0
    /// Every 20 new pictures, drop the least recently used ones beyond 50 MB.
    private static func pruneIfNeeded() {
        writesSincePrune += 1
        guard writesSincePrune >= 20 else { return }
        writesSincePrune = 0
        prune()
    }

    /// Once per launch: the count above starts from 0 each time, so someone who adds fewer than
    /// 20 pictures per launch would otherwise never get the cache trimmed.
    static func pruneSoon() {
        Cache.io.async { prune() }
    }

    /// Only on `Cache.io`.
    private static func prune() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? fm.contentsOfDirectory(at: Cache.artDir, includingPropertiesForKeys: keys)
        else { return }
        // Read each file's date and size once (not inside the sort's comparisons).
        let entries = files.map { u -> (url: URL, date: Date, size: Int) in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return (u, v?.contentModificationDate ?? .distantPast, v?.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxDiskBytes else { return }
        for e in entries.sorted(by: { $0.date < $1.date }) where total > maxDiskBytes {   // oldest first
            total -= e.size
            try? fm.removeItem(at: e.url)
        }
        Log.write("art cache trimmed to \(total / 1024) KB")
    }
}

/// Each playlist's song list, so switching playlists (or starting up) shows it at once.
@MainActor enum TrackCache {
    struct Entry: Codable { let saved: Date; let tracks: [QueueTrack] }
    private static var memory: [String: Entry] = [:]

    private static func file(_ playlistID: String) -> URL {
        Cache.tracksDir.appendingPathComponent(Cache.fileName(playlistID) + ".json")
    }

    static func load(_ playlistID: String) -> Entry? {
        guard !playlistID.isEmpty else { return nil }
        if let e = memory[playlistID] { return e }
        guard let data = try? Data(contentsOf: file(playlistID)),
              let e = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        memory[playlistID] = e
        return e
    }

    static func save(_ playlistID: String, _ tracks: [QueueTrack]) {
        guard !playlistID.isEmpty else { return }
        let e = Entry(saved: Date(), tracks: tracks)
        memory[playlistID] = e
        let url = file(playlistID)
        Cache.io.async {
            if let data = try? JSONEncoder().encode(e) { try? data.write(to: url, options: .atomic) }
        }
    }
}

/// The list of playlists, so the picker works right away at startup.
enum PlaylistCache {
    private static var url: URL { Cache.root.appendingPathComponent("playlists.json") }

    static func load() -> [Playlist] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Playlist].self, from: data) else { return [] }
        return list
    }

    static func save(_ list: [Playlist]) {
        _ = Cache.rootDir
        Cache.io.async {
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) }
        }
    }
}
