import AppKit

/// Music's player state. Music also reports "fast forwarding" and "rewinding"; those count as paused.
enum PlayerState: String, Sendable {
    case playing, paused, stopped
    init(music s: String) { self = PlayerState(rawValue: s.lowercased()) ?? .paused }
}

struct TrackInfo: Equatable, Sendable {
    var state = PlayerState.stopped
    var name = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var position: Double = 0
    var trackID = ""
    var playlist = ""
    var playlistID = ""
    var shuffle = false
    /// Music's own volume, 0...100 (-1 when unknown).
    var volume = -1
    var isPlaying: Bool { state == .playing }
}

struct Playlist: Identifiable, Hashable, Codable, Sendable {
    let id: String   // Music.app persistent ID
    let name: String

    /// Is this the playlist Music says is playing? Matched by name when Music gave no ID.
    func isCurrent(id: String, name current: String) -> Bool {
        id.isEmpty ? name == current : self.id == id
    }
}

/// Talks to Music.app through AppleScript. All scripts run on one serial queue
/// (NSAppleScript is not safe to run concurrently).
///
/// `@unchecked Sendable`: `cache` and `unresponsive` are only touched on `queue`, and
/// `onResponsiveChange` is set once at startup and only called on the main thread.
final class MusicBridge: @unchecked Sendable {
    static let bundleID = "com.apple.Music"
    private let queue = DispatchQueue(label: "minideck.applescript")
    private var cache: [String: NSAppleScript] = [:]
    /// Called (on main) with true when Music stops answering in time, false when it answers again.
    /// Music stops answering while it shows a message (for example about its volume being at 0).
    var onResponsiveChange: (@MainActor @Sendable (Bool) -> Void)?
    private var unresponsive = false

    var isMusicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    private func execute(_ source: String) -> NSAppleEventDescriptor? {
        let script: NSAppleScript
        if let s = cache[source] { script = s } else {
            guard let s = NSAppleScript(source: source) else { return nil }
            var err: NSDictionary?
            s.compileAndReturnError(&err)
            cache[source] = s
            script = s
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        let timedOut = (err?[NSAppleScript.errorNumber] as? Int) == -1712
        if timedOut != unresponsive, err == nil || timedOut {
            unresponsive = timedOut
            Log.write(timedOut ? "Music isn't answering (timed out)" : "Music answers again")
            let callback = onResponsiveChange
            DispatchQueue.main.async { callback?(!timedOut) }
        }
        if let err { Log.write("AppleScript error: \(err)"); return nil }
        return result
    }

    /// Runs a script without waiting for its result.
    func run(_ source: String) {
        queue.async { _ = self.execute(source) }
    }

    /// Runs a script, turns its result into plain values on the script queue, and hands
    /// them to `completion` on the main thread.
    private func run<T: Sendable>(_ source: String, parse: @escaping @Sendable (NSAppleEventDescriptor?) -> T,
                                  then completion: @escaping @MainActor @Sendable (T) -> Void) {
        queue.async {
            let value = parse(self.execute(source))
            DispatchQueue.main.async { completion(value) }
        }
    }

    // MARK: - Queries

    private static let statusScript = """
    with timeout of 5 seconds
    tell application "Music"
        set mdSep to character id 31
        set mdState to player state as string
        set mdShuffle to "false"
        try
            set mdShuffle to shuffle enabled as string
        end try
        set mdVol to "-1"
        try
            set mdVol to (sound volume as string)
        end try
        if mdState is "stopped" then return mdState & mdSep & mdShuffle & mdSep & mdSep & mdSep & mdSep & "0" & mdSep & "0" & mdSep & mdSep & mdSep & mdSep & mdVol
        set mdOut to mdState & mdSep & mdShuffle
        try
            set mdTrack to current track
            set mdOut to mdOut & mdSep & (name of mdTrack) & mdSep & (artist of mdTrack) & mdSep & (album of mdTrack) & mdSep & ((round ((duration of mdTrack) * 1000)) as integer as string) & mdSep & ((round ((player position) * 1000)) as integer as string) & mdSep & (persistent ID of mdTrack)
        on error
            set mdOut to mdOut & mdSep & "" & mdSep & "" & mdSep & "" & mdSep & "0" & mdSep & "0" & mdSep & ""
        end try
        try
            set mdOut to mdOut & mdSep & (name of current playlist) & mdSep & (persistent ID of current playlist)
        on error
            set mdOut to mdOut & mdSep & "" & mdSep & ""
        end try
        return mdOut & mdSep & mdVol
    end tell
    end timeout
    """

    /// Only used on `queue` (status results are parsed there).
    nonisolated(unsafe) private static var lastRawLog = Date.distantPast
    static func logRawOccasionally(_ raw: String) {
        guard Date().timeIntervalSince(lastRawLog) > 60 else { return }
        lastRawLog = Date()
        Log.write("status raw: " + raw.replacingOccurrences(of: "\u{1F}", with: " | "))
    }

    /// nil means the script failed (see the log); keep the last known state then.
    func status(_ done: @escaping @MainActor @Sendable (TrackInfo?) -> Void) {
        run(Self.statusScript, parse: { d -> TrackInfo? in
            var info = TrackInfo()
            guard let s = d?.stringValue else { return nil }
            MusicBridge.logRawOccasionally(s)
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
        }, then: done)
    }

    /// The current song's cover as image file data (nil if it has none).
    func artwork(_ done: @escaping @MainActor @Sendable (Data?) -> Void) {
        run("""
        with timeout of 5 seconds
        tell application "Music"
            try
                return raw data of artwork 1 of current track
            end try
            try
                return data of artwork 1 of current track
            end try
        end tell
        end timeout
        """, parse: { d in
            guard let data = d?.data, !data.isEmpty else { return nil }
            return data
        }, then: done)
    }

    func playlists(_ done: @escaping @MainActor @Sendable ([Playlist]) -> Void) {
        run("""
        with timeout of 15 seconds
        tell application "Music"
            set mdOut to ""
            repeat with mdList in (every user playlist whose special kind is none)
                set mdOut to mdOut & (persistent ID of mdList) & (character id 31) & (name of mdList) & (character id 30)
            end repeat
            return mdOut
        end tell
        end timeout
        """, parse: { d in
            let rows = (d?.stringValue ?? "").components(separatedBy: "\u{1E}")
            return rows.compactMap { row -> Playlist? in
                let parts = row.components(separatedBy: "\u{1F}")
                guard parts.count == 2, !parts[0].isEmpty else { return nil }
                return Playlist(id: parts[0], name: parts[1])
            }
        }, then: done)
    }

    /// Every song in the current playlist, in playlist order: one request per field.
    struct TrackList: Sendable { let playlistID: String; let tracks: [QueueTrack] }

    func tracks(_ done: @escaping @MainActor @Sendable (TrackList?) -> Void) {
        run("""
        with timeout of 20 seconds
        tell application "Music"
            set mdPl to current playlist
            set mdPid to persistent ID of mdPl
            set AppleScript's text item delimiters to (character id 30)
            set mdIds to (persistent ID of every track of mdPl) as text
            set mdNames to (name of every track of mdPl) as text
            set mdArtists to (artist of every track of mdPl) as text
            set AppleScript's text item delimiters to ""
            return mdPid & (character id 29) & mdIds & (character id 29) & mdNames & (character id 29) & mdArtists
        end tell
        end timeout
        """, parse: { d -> TrackList? in
            guard let s = d?.stringValue else { return nil }
            let parts = s.components(separatedBy: "\u{1D}")
            guard parts.count == 4 else { return nil }
            let ids = parts[1].components(separatedBy: "\u{1E}")
            let names = parts[2].components(separatedBy: "\u{1E}")
            let artists = parts[3].components(separatedBy: "\u{1E}")
            guard !parts[1].isEmpty, ids.count == names.count, ids.count == artists.count else {
                return TrackList(playlistID: parts[0], tracks: [])
            }
            return TrackList(playlistID: parts[0], tracks: ids.indices.map {
                QueueTrack(id: $0, trackID: ids[$0], name: names[$0], artist: artists[$0])
            })
        }, then: done)
    }

    /// Helper for scripts that wait on Music: the current song's ID, or "" while loading.
    private static let currentIDHandler = """
    on mdCurrentID()
        tell application "Music"
            try
                return persistent ID of current track
            on error
                return ""
            end try
        end tell
    end mdCurrentID
    """

    /// Load a song at `position` (seconds), paused unless `thenPlay`, muted while loading.
    ///
    /// Music only queues the rest of a playlist when the whole playlist is started:
    /// playing one song (even "inside" its playlist) gives a one-song queue, so next
    /// does nothing and playback stops when the song ends. So start the playlist in
    /// order and skip to the song, waiting for each skip to land (~0.35 s a song).
    /// If that takes too long, fall back to the single song.
    /// Result: "queue" (playlist queued), "single" (fallback) or "failed".
    func cue(trackID: String, playlistID: String, position: Double, thenPlay: Bool,
             done: @escaping @MainActor @Sendable (String) -> Void) {
        let t = trackID.filter { $0.isHexDigit }, p = playlistID.filter { $0.isHexDigit }
        let pos = position.isFinite ? max(0, Int(position)) : 0
        let walk = p.isEmpty ? "" : """
            try
                set mdPl to (first playlist whose persistent ID is "\(p)")
                set shuffle enabled to false
                play mdPl
                set mdStart to current date
                set mdLast to ""
                repeat
                    set mdCur to my mdCurrentID()
                    if mdCur is "\(t)" then
                        set mdResult to "queue"
                        exit repeat
                    end if
                    set mdElapsed to (current date) - mdStart
                    if mdElapsed > 25 then exit repeat
                    if mdCur is "" and mdElapsed > 6 then exit repeat
                    if mdCur is "" or mdCur is mdLast then
                        delay 0.05
                    else
                        set mdLast to mdCur
                        next track
                    end if
                end repeat
            end try
            """
        let single = p.isEmpty
            ? "play (first track of library playlist 1 whose persistent ID is \"\(t)\")"
            : """
              try
                  tell (first playlist whose persistent ID is "\(p)") to play (first track whose persistent ID is "\(t)")
              on error
                  play (first track of library playlist 1 whose persistent ID is "\(t)")
              end try
              """
        run(Self.currentIDHandler + """

        with timeout of 90 seconds
        tell application "Music"
            set mdVol to sound volume
            set mdShuffle to shuffle enabled
            set mdResult to "failed"
            try
                -- Nearly silent, but not 0: playing at 0 can make Music stop and show a warning.
                set sound volume to 1
                \(walk)
                if mdResult is not "queue" then
                    \(single)
                    delay 0.6
                    set mdResult to "single"
                end if
                pause
                set player position to \(pos)
            on error
                set mdResult to "failed"
            end try
            try
                set shuffle enabled to mdShuffle
            end try
            set sound volume to mdVol
            if mdResult is not "failed" and \(thenPlay) then play
            return mdResult
        end tell
        end timeout
        """, parse: { $0?.stringValue ?? "failed" }, then: done)
    }

    // MARK: - Commands

    /// Fire-and-forget: don't wait for Music to finish (starting a playlist can
    /// take seconds, and waiting would stall every status update behind it).
    private func command(_ cmd: String) {
        run("""
        tell application "Music"
            ignoring application responses
                \(cmd)
            end ignoring
        end tell
        """)
    }

    // Transport buttons skip the AppleScript queue entirely: they send Music's raw
    // Apple Events (suite 'hook') without waiting for a reply, so a slow status
    // poll or playlist load can never delay a button press.
    private static func code(_ s: String) -> FourCharCode {
        s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
    private let eventQueue = DispatchQueue(label: "minideck.events", qos: .userInteractive)

    private func send(_ eventID: String, fallback: String) {
        eventQueue.async {
            let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
            let event = NSAppleEventDescriptor(eventClass: Self.code("hook"), eventID: Self.code(eventID),
                                               targetDescriptor: target, returnID: -1, transactionID: 0)
            // AppleScript always adds an empty "subject"; some commands need it.
            event.setAttribute(.null(), forKeyword: Self.code("subj"))
            do {
                // Wait for Music's answer (on this queue only) so a refusal isn't silent.
                let reply = try event.sendEvent(options: [.waitForReply], timeout: 3)
                if let errn = reply.paramDescriptor(forKeyword: Self.code("errn")), errn.int32Value != 0 {
                    let msg = reply.paramDescriptor(forKeyword: Self.code("errs"))?.stringValue ?? ""
                    Log.write("Music refused direct \(eventID): \(errn.int32Value) \(msg); using AppleScript")
                    self.command(fallback)
                }
            } catch {
                Log.write("direct \(eventID) failed (\(error)); using AppleScript")
                self.command(fallback)
            }
        }
    }

    func playPause() { send("PlPs", fallback: "playpause") }
    func next() { send("Next", fallback: "next track") }
    /// Music's own volume (not the Mac's). 0...100.
    func setVolume(_ v: Int) { command("set sound volume to \(max(0, min(100, v)))") }
    func setShuffle(_ on: Bool) { command("set shuffle enabled to \(on)") }
    func previous() { send("Prev", fallback: "previous track") }
    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        command("set player position to \(Int(seconds))")
    }

    /// Start playing (after a play press that came in while loading).
    func play() { command("play") }

    func play(_ p: Playlist) {
        // Persistent IDs are hex, so they are safe to embed.
        let id = p.id.filter { $0.isHexDigit }
        command("play (first user playlist whose persistent ID is \"\(id)\")")
    }
}
