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

    /// `cacheable`: keep the compiled script for next time. Only for fixed scripts: one with a value
    /// in it (a volume, a position, an ID) would add a compiled copy per value, kept forever.
    private func execute(_ source: String, cacheable: Bool = true) -> NSAppleEventDescriptor? {
        let script: NSAppleScript
        if let s = cache[source] { script = s } else {
            guard let s = NSAppleScript(source: source) else { return nil }
            var err: NSDictionary?
            guard s.compileAndReturnError(&err) else {
                Log.write("AppleScript didn't compile: \(err ?? [:])")
                return nil
            }
            if cacheable { cache[source] = s }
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
    func run(_ source: String, cacheable: Bool = true) {
        queue.async { _ = self.execute(source, cacheable: cacheable) }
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

    // Every script starts by checking that Music is running (a check that doesn't launch it):
    // `tell application "Music"` launches a closed Music, with its window in front. A script
    // can sit in the queue while Music quits, so the earlier isMusicRunning check isn't enough.
    private static let statusScript = """
    if application "Music" is not running then return ""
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

    /// nil means the script failed (see the log) or Music isn't running; keep the last known state then.
    func status(_ done: @escaping @MainActor @Sendable (TrackInfo?) -> Void) {
        run(Self.statusScript, parse: { d -> TrackInfo? in
            var info = TrackInfo()
            guard let s = d?.stringValue, !s.isEmpty else { return nil }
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
        if application "Music" is not running then return ""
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
        if application "Music" is not running then return ""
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
        if application "Music" is not running then return ""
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

    // MARK: - Music's volume around a cue

    /// UserDefaults: Music's volume from before a `cue` turned it down to 1. Set before the cue
    /// starts and removed once the volume is known to be back, so a cue that's cut short (MiniDeck
    /// quit or killed, Music stuck on a message) can't leave Music nearly silent for good.
    static let volumeToRestoreKey = "volumeToRestore"

    /// Puts back the volume a cut-short `cue` saved, if Music is still at the cue's 1 (or lower).
    /// Only on `queue`. Keeps the saved value if Music isn't running or doesn't answer.
    private func restoreSavedVolume() {
        guard let v = UserDefaults.standard.object(forKey: Self.volumeToRestoreKey) as? Int else { return }
        let r = execute("""
        if application "Music" is not running then return "not running"
        with timeout of 5 seconds
        tell application "Music"
            if sound volume < 2 then
                set sound volume to \(max(0, min(100, v)))
                return "restored"
            end if
        end tell
        end timeout
        return "ok"
        """, cacheable: false)?.stringValue
        guard r == "restored" || r == "ok" else { return }
        UserDefaults.standard.removeObject(forKey: Self.volumeToRestoreKey)
        if r == "restored" { Log.write("put Music's volume back to \(v) (a resume had been cut short)") }
    }

    /// Restore the volume a cut-short `cue` left behind, if any (queued behind other scripts).
    func restoreVolumeIfNeeded() {
        queue.async { self.restoreSavedVolume() }
    }

    /// At quit, while a `cue` is still running: pause Music and put its volume back now. The cue's
    /// script holds `queue` and can't be stopped, so this sends raw Apple Events from the calling
    /// thread (at most ~2 s each). Best effort: the saved volume stays, and whatever this misses is
    /// restored the next time Music runs.
    func restoreVolumeBeforeQuit() {
        guard let v = UserDefaults.standard.object(forKey: Self.volumeToRestoreKey) as? Int,
              isMusicRunning else { return }
        Log.write("quitting during a resume: pausing Music and setting its volume back to \(v)")
        sendNow(Self.code("hook"), Self.code("Paus"))
        // set sound volume to v: core/setd, direct object = property 'pVol' of the application.
        let spec = NSAppleEventDescriptor.record().coerce(toDescriptorType: Self.code("obj "))
        spec?.setDescriptor(NSAppleEventDescriptor(typeCode: Self.code("prop")), forKeyword: Self.code("want"))
        spec?.setDescriptor(NSAppleEventDescriptor(enumCode: Self.code("prop")), forKeyword: Self.code("form"))
        spec?.setDescriptor(NSAppleEventDescriptor(typeCode: Self.code("pVol")), forKeyword: Self.code("seld"))
        spec?.setDescriptor(.null(), forKeyword: Self.code("from"))
        guard let spec else { return }
        sendNow(Self.code("core"), Self.code("setd")) { e in
            e.setParam(spec, forKeyword: Self.code("----"))
            e.setParam(NSAppleEventDescriptor(int32: Int32(max(0, min(100, v)))), forKeyword: Self.code("data"))
        }
    }

    /// Sends one Apple Event to Music from the calling thread and waits up to 2 s for the reply.
    private func sendNow(_ eventClass: FourCharCode, _ eventID: FourCharCode,
                         setUp: (NSAppleEventDescriptor) -> Void = { _ in }) {
        let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleID)
        let event = NSAppleEventDescriptor(eventClass: eventClass, eventID: eventID,
                                           targetDescriptor: target, returnID: -1, transactionID: 0)
        event.setAttribute(.null(), forKeyword: Self.code("subj"))
        setUp(event)
        do {
            let reply = try event.sendEvent(options: [.waitForReply], timeout: 2)
            if let errn = reply.paramDescriptor(forKeyword: Self.code("errn")), errn.int32Value != 0 {
                Log.write("Music refused an event at quit: \(errn.int32Value)")
            }
        } catch {
            Log.write("event at quit failed: \(error)")
        }
    }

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
        let source = Self.currentIDHandler + """

        if application "Music" is not running then return "failed"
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
        """
        queue.async {
            let finish = { (result: String) in DispatchQueue.main.async { done(result) } }
            // A volume left over from a cue that was cut short goes back first, then the volume
            // the script is about to lower is saved, so it can be put back if this cue is cut short too.
            self.restoreSavedVolume()
            let key = Self.volumeToRestoreKey
            if UserDefaults.standard.object(forKey: key) == nil {
                guard let v = self.execute(Self.volumeScript)?.stringValue.flatMap({ Int($0) }) else {
                    Log.write("cue: couldn't read Music's volume; not cueing")
                    return finish("failed")
                }
                UserDefaults.standard.set(v, forKey: key)
            }
            // The script puts the volume back itself when it finishes; if it didn't finish (timed
            // out, Music stuck), restoreSavedVolume tries again and keeps the value until it can.
            let result = self.execute(source, cacheable: false)?.stringValue
            if result != nil { UserDefaults.standard.removeObject(forKey: key) } else { self.restoreSavedVolume() }
            finish(result ?? "failed")
        }
    }

    private static let volumeScript = """
    if application "Music" is not running then return ""
    with timeout of 5 seconds
    tell application "Music" to return (sound volume as string)
    end timeout
    """

    // MARK: - Commands

    /// Fire-and-forget: don't wait for Music to finish (starting a playlist can
    /// take seconds, and waiting would stall every status update behind it).
    /// Does nothing if Music isn't running (it would launch it, window in front).
    /// `cacheable: false` for commands with a value in them (see `execute`).
    private func command(_ cmd: String, cacheable: Bool = true) {
        run("""
        if application "Music" is not running then return
        tell application "Music"
            ignoring application responses
                \(cmd)
            end ignoring
        end tell
        """, cacheable: cacheable)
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
            // The AppleScript fallback is only for an event Music never got or doesn't handle. One that
            // timed out is already in Music's queue and runs once Music is free (say, after its message
            // is dismissed): sending the command again would undo a play/pause or skip two songs.
            do {
                // Wait for Music's answer (on this queue only) so a refusal isn't silent.
                let reply = try event.sendEvent(options: [.waitForReply], timeout: 3)
                if let errn = reply.paramDescriptor(forKeyword: Self.code("errn")), errn.int32Value != 0 {
                    let code = errn.int32Value
                    let msg = reply.paramDescriptor(forKeyword: Self.code("errs"))?.stringValue ?? ""
                    // -1708: event not handled, -1717: no handler for it.
                    let unhandled = code == -1708 || code == -1717
                    Log.write("Music refused direct \(eventID): \(code) \(msg)\(unhandled ? "; using AppleScript" : "")")
                    if unhandled { self.command(fallback) }
                }
            } catch let e as NSError where e.code == -1712 {
                Log.write("direct \(eventID) timed out; not resending (Music runs it once it's free)")
            } catch {
                Log.write("direct \(eventID) failed (\(error)); using AppleScript")
                self.command(fallback)
            }
        }
    }

    func playPause() { send("PlPs", fallback: "playpause") }
    func next() { send("Next", fallback: "next track") }
    /// Music's own volume (not the Mac's). 0...100.
    func setVolume(_ v: Int) { command("set sound volume to \(max(0, min(100, v)))", cacheable: false) }
    func setShuffle(_ on: Bool) { command("set shuffle enabled to \(on)") }
    func previous() { send("Prev", fallback: "previous track") }
    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        command("set player position to \(Int(seconds))", cacheable: false)
    }

    /// Start playing (after a play press that came in while loading).
    func play() { command("play") }

    func play(_ p: Playlist) {
        // Persistent IDs are hex, so they are safe to embed.
        let id = p.id.filter { $0.isHexDigit }
        command("play (first user playlist whose persistent ID is \"\(id)\")", cacheable: false)
    }
}
