import CoreGraphics
import Foundation

// Plain values and pure logic, kept apart from the app so `swift run core-checks` can test them
// (XCTest and Swift Testing aren't available with only the Command Line Tools).

/// Music's player state. Music also reports "fast forwarding" and "rewinding"; those count as paused.
public enum PlayerState: String, Sendable {
    case playing, paused, stopped
    public init(music s: String) { self = PlayerState(rawValue: s.lowercased()) ?? .paused }
}

public struct TrackInfo: Equatable, Sendable {
    public var state = PlayerState.stopped
    public var name = ""
    public var artist = ""
    public var album = ""
    public var duration: Double = 0
    public var position: Double = 0
    public var trackID = ""
    public var playlist = ""
    public var playlistID = ""
    public var shuffle = false
    /// Music's own volume, 0...100 (-1 when unknown).
    public var volume = -1
    public var isPlaying: Bool { state == .playing }
    public init() {}
}

/// Whether to play once loading ends (starting Music, resuming, or a song from the list).
public struct PlayIntent: Sendable {
    public private(set) var wantsPlayback = false
    public init() {}
    /// A loading step starts. A step that continues a loading keeps what was pressed meanwhile.
    public mutating func begin(thenPlay: Bool, alreadyLoading: Bool) {
        if !alreadyLoading { wantsPlayback = thenPlay }
    }
    /// Play/Pause was pressed while loading.
    public mutating func toggle() { wantsPlayback.toggle() }
    /// The song couldn't be loaded: don't play whatever Music has instead.
    public mutating func cancel() { wantsPlayback = false }
    /// Loading ended. True when it's time to play; the intent is used up.
    public mutating func finish() -> Bool {
        defer { wantsPlayback = false }
        return wantsPlayback
    }
}

/// What to do about Music's volume before a play: at 0, Music may stop and show a warning.
public enum VolumeBeforePlay: Sendable {
    case fine, raise
    /// Not read from Music yet, so `level` is only a default: Music itself has to check.
    case unknown
    public init(level: Double, known: Bool) {
        self = level < 1 ? .raise : known ? .fine : .unknown
    }
}

/// A song in the current playlist's list.
public struct QueueTrack: Identifiable, Codable, Equatable, Sendable {
    public let id: Int          // position in the playlist (0-based); unique even if a song repeats
    public let trackID: String  // Music persistent ID
    public let name: String
    public let artist: String
    public init(id: Int, trackID: String, name: String, artist: String) {
        self.id = id; self.trackID = trackID; self.name = name; self.artist = artist
    }
}

/// Turns the text MusicBridge's scripts return into values.
public enum MusicParse {
    /// The status script's 11 fields, separated by U+001F: state, shuffle, name, artist, album,
    /// duration (ms), position (ms), track ID, playlist name, playlist ID, volume.
    /// Missing fields count as empty. nil for an empty answer (Music not running).
    public static func status(_ s: String) -> TrackInfo? {
        guard !s.isEmpty else { return nil }
        var info = TrackInfo()
        let f = s.components(separatedBy: "\u{1F}")
        func num(_ i: Int) -> Double { i < f.count ? Double(f[i].replacingOccurrences(of: ",", with: ".")) ?? 0 : 0 }
        func str(_ i: Int) -> String { i < f.count ? f[i] : "" }
        info.state = PlayerState(music: str(0))
        info.shuffle = str(1) == "true"
        info.name = str(2); info.artist = str(3); info.album = str(4)
        info.duration = num(5) / 1000; info.position = num(6) / 1000
        info.trackID = str(7); info.playlist = str(8); info.playlistID = str(9)
        info.volume = Int(str(10)) ?? -1
        return info
    }

    /// The song-list script's answer: playlist ID, then IDs, names and artists, the four parts
    /// separated by U+001D and the songs within a part by U+001E. nil if the shape is wrong;
    /// no songs if the three lists don't line up.
    public static func tracks(_ s: String) -> (playlistID: String, tracks: [QueueTrack])? {
        let parts = s.components(separatedBy: "\u{1D}")
        guard parts.count == 4 else { return nil }
        let ids = parts[1].components(separatedBy: "\u{1E}")
        let names = parts[2].components(separatedBy: "\u{1E}")
        let artists = parts[3].components(separatedBy: "\u{1E}")
        guard !parts[1].isEmpty, ids.count == names.count, ids.count == artists.count else {
            return (parts[0], [])
        }
        return (parts[0], ids.indices.map {
            QueueTrack(id: $0, trackID: ids[$0], name: names[$0], artist: artists[$0])
        })
    }
}

/// Window placement math (screen coordinates: y grows upward).
public enum Placement {
    /// Top-left for a window of `size` that keeps `old`'s corner nearest the screen edges.
    public static func anchored(_ old: NSRect, _ size: NSSize, in vf: NSRect) -> NSPoint {
        let left = old.minX - vf.minX <= vf.maxX - old.maxX
        let top = vf.maxY - old.maxY <= old.minY - vf.minY
        var x = left ? old.minX : old.maxX - size.width
        var y = top ? old.maxY : old.minY + size.height
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY + size.height), vf.maxY)
        return NSPoint(x: x, y: y)
    }
}
