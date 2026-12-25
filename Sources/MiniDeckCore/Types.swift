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
    /// A playlist was chosen while loading.
    public mutating func want() { wantsPlayback = true }
    /// The song couldn't be loaded: don't play whatever Music has instead.
    public mutating func cancel() { wantsPlayback = false }
    /// Loading ended. True when it's time to play; the intent is used up.
    public mutating func finish() -> Bool {
        defer { wantsPlayback = false }
        return wantsPlayback
    }
}

/// One status question to Music at a time.
public struct PollGate: Sendable {
    private var busy = false
    private var outdated = false
    public init() {}
    /// True when Music may be asked now. `changed`: Music just announced a change, so an answer still
    /// on its way may be from before it.
    public mutating func begin(changed: Bool) -> Bool {
        guard !busy else { outdated = outdated || changed; return false }
        busy = true
        return true
    }
    /// The answer came. True when it may be from before a change: drop it and ask again.
    public mutating func finish() -> Bool {
        defer { busy = false; outdated = false }
        return outdated
    }
}

/// For a moment after a play or pause press, the pressed state is shown even if Music says otherwise: its
/// answer may be from before the press, and it often announces "paused" just before it plays.
public struct StateHold: Sendable {
    private var pressed = PlayerState.paused
    private var until = Date.distantPast
    private var disputed = false   // Music's last report said otherwise
    private var positionUntil = Date.distantPast
    public init() {}
    public mutating func begin(_ state: PlayerState, at now: Date) {
        pressed = state
        until = now.addingTimeInterval(1.5)
        disputed = false
    }
    /// A song was just loaded at the position on screen. Music says 0 for up to ~2 s, so that one is kept.
    public mutating func loaded(at now: Date) { positionUntil = now.addingTimeInterval(2.5) }
    /// What to show when Music reports `new` while `shown` is on screen.
    public mutating func applied(to new: TrackInfo, over shown: TrackInfo, at now: Date) -> TrackInfo {
        let same = new.trackID == shown.trackID   // or no song on either side
        var t = new
        if same, now < max(until, positionUntil) { t.position = shown.position }
        guard now < until, same || new.state != .stopped else { return t }
        // Also for another song: a chosen playlist or Next changes it. Without one, nothing changes yet.
        t.state = new.name.isEmpty ? shown.state : pressed
        disputed = new.state != t.state
        return t
    }
    /// When to ask Music again: after `interval`, or as soon as the hold ends if Music said otherwise.
    public func nextPoll(in interval: TimeInterval, at now: Date) -> Date {
        let routine = now.addingTimeInterval(interval)
        return disputed && now < until ? min(routine, until) : routine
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

/// Adds up scroll steps of less than 1%: Music's volume is a whole number, so alone they'd round away.
public struct VolumeSteps: Sendable {
    private var rest = 0.0
    public init() {}
    /// The whole percents to change the volume by now; the fraction is kept for the next step.
    public mutating func add(_ d: Double) -> Double {
        rest += d
        let whole = rest.rounded(.towardZero)
        rest -= whole
        return whole
    }
}

public enum SongClock {
    /// Seconds into the song at `now`, for a position read at `stamp`. `running`: Music is playing it.
    public static func position(_ position: Double, since stamp: Date, duration: Double,
                                running: Bool, at now: Date) -> Double {
        let p = running ? position + now.timeIntervalSince(stamp) : position
        return duration > 0 ? min(p, duration) : p
    }
}

/// The picker's highlighted playlist, by ID: a row number would point at another playlist once the
/// list changes. `ids` are the rows in order.
public enum PickerSelection {
    /// After the list was refreshed. If the selected playlist is gone nothing is selected, so Return
    /// can't play another one instead.
    public static func refreshed(_ id: String?, in ids: [String]) -> String? {
        guard let id else { return ids.first }
        return ids.contains(id) ? id : nil
    }
    public static func moved(_ id: String?, by d: Int, in ids: [String]) -> String? {
        guard let i = ids.firstIndex(where: { $0 == id }) else { return ids.first }
        return ids[max(0, min(ids.count - 1, i + d))]
    }
}

public enum LogFile {
    /// Append to a file, creating it if needed. I/O errors are dropped: a full disk must not end the app
    /// (`seekToEndOfFile` and `write` throw NSExceptions).
    public static func append(_ data: Data, to url: URL) {
        guard let h = try? FileHandle(forWritingTo: url) else { try? data.write(to: url); return }
        defer { try? h.close() }
        do {
            try h.seekToEnd()
            try h.write(contentsOf: data)
        } catch {}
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
    /// separated by U+001D and the songs within a part by U+001E. nil if the shape is wrong or the
    /// three lists don't line up; no songs only for an empty playlist.
    public static func tracks(_ s: String) -> (playlistID: String, tracks: [QueueTrack])? {
        let parts = s.components(separatedBy: "\u{1D}")
        guard parts.count == 4 else { return nil }
        if parts[1...].allSatisfy(\.isEmpty) { return (parts[0], []) }
        let ids = parts[1].components(separatedBy: "\u{1E}")
        let names = parts[2].components(separatedBy: "\u{1E}")
        let artists = parts[3].components(separatedBy: "\u{1E}")
        guard !parts[1].isEmpty, ids.count == names.count, ids.count == artists.count else { return nil }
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

    /// Top edge for a window whose height changes to `height`. It stays where it is, unless growing
    /// would push the bottom off the screen: then the window moves up, as far as the screen allows.
    public static func resizedTop(_ old: NSRect, to height: CGFloat, in vf: NSRect) -> CGFloat {
        guard height > old.height else { return old.maxY }
        return max(old.maxY, min(vf.minY + height, vf.maxY))
    }
}
