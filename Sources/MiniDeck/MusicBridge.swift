import AppKit
import MiniDeckCore
import os

// PlayerState, TrackInfo, QueueTrack and the parsers are in MiniDeckCore.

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
/// `@unchecked Sendable`: `cache`, `unresponsive` and the two callbacks are only touched on
/// `queue` (the callbacks are set through `setCallbacks`, which hops there).
final class MusicBridge: @unchecked Sendable {
    static let bundleID = "com.apple.Music"
    private let queue = DispatchQueue(label: "minideck.applescript")
    private var cache: [String: NSAppleScript] = [:]
    /// Called (on main) with false when Music stops answering in time, true when it answers again.
    /// Music stops answering while it shows a message (for example about its volume being at 0).
    private var onResponsiveChange: (@MainActor @Sendable (Bool) -> Void)?
    /// Called (on main) when macOS refuses to let MiniDeck control Music.
    private var onAutomationDenied: (@MainActor @Sendable () -> Void)?
    private var unresponsive = false

    /// Set the callbacks above. They're stored on `queue`, ahead of any script queued after this.
    func setCallbacks(responsive: @escaping @MainActor @Sendable (Bool) -> Void,
                      automationDenied: @escaping @MainActor @Sendable () -> Void) {
        queue.async {
            self.onResponsiveChange = responsive
            self.onAutomationDenied = automationDenied
        }
    }

    var isMusicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    /// `cacheable`: keep the compiled script for next time. Only for fixed scripts: one with a value
    /// in it (a volume, a position, an ID) would add a compiled copy per value, kept forever.
    private func execute(_ source: String, cacheable: Bool = true) -> NSAppleEventDescriptor? {
        // `cache`, `unresponsive` and NSAppleScript itself are only safe on `queue`. (A cheap check.)
        dispatchPrecondition(condition: .onQueue(queue))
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
        // Ending without an error doesn't mean Music answered: commands ignore the reply, and a `try` can
        // swallow a timeout. Only a status answer clears `unresponsive` (see `status`).
        if (err?[NSAppleScript.errorNumber] as? Int) == -1712 { setUnresponsive(true) }
        if let err {
            Log.write("AppleScript error: \(err)")
            // -1743: macOS doesn't let MiniDeck control Music (Privacy & Security > Automation).
            if (err[NSAppleScript.errorNumber] as? Int) == -1743 {
                let callback = onAutomationDenied
                DispatchQueue.main.async { callback?() }
            }
            // -609: Music quit, or was force-quit, while a script waited for it. For a moment it still counts
            // as running, and the next script would start it again.
            if (err[NSAppleScript.errorNumber] as? Int) == -609 { Thread.sleep(forTimeInterval: 0.5) }
            return nil
        }
        return result
    }

    /// Only on `queue`. Every timeout is reported, not just the first: the model drops its flag when Music quits.
    private func setUnresponsive(_ on: Bool) {
        guard on || unresponsive else { return }
        if on != unresponsive { Log.write(on ? "Music isn't answering (timed out)" : "Music answers again") }
        unresponsive = on
        let callback = onResponsiveChange
        DispatchQueue.main.async { callback?(!on) }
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
            guard let s = d?.stringValue, !s.isEmpty else { return nil }
            self.setUnresponsive(false)
            MusicBridge.logRawOccasionally(s)
            return MusicParse.status(s)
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
            guard let s = d?.stringValue, !s.isEmpty else { return nil }
            guard let r = MusicParse.tracks(s) else { Log.write("song list: Music's answer doesn't add up"); return nil }
            return TrackList(playlistID: r.playlistID, tracks: r.tracks)
        }, then: done)
    }

    // MARK: - Music's volume around a cue

    /// UserDefaults: Music's volume from before a `cue` turned it down to 1. Set before the cue
    /// starts and removed once the volume is known to be back, so a cue that's cut short (MiniDeck
    /// quit or killed, Music stuck on a message) can't leave Music nearly silent for good.
    static let volumeToRestoreKey = "volumeToRestore"

    /// Puts back the volume a `cue` saved, if Music is still at the cue's 1 (or lower).
    /// Only on `queue`. Keeps the saved value if Music isn't running or doesn't answer.
    private func restoreSavedVolume() {
        guard let v = UserDefaults.standard.object(forKey: Self.volumeToRestoreKey) as? Int else { return }
        let r = execute(CueScript.restoreVolume(to: v), cacheable: false)?.stringValue
        guard r == "restored" || r == "ok" else { return }
        UserDefaults.standard.removeObject(forKey: Self.volumeToRestoreKey)
        if r == "restored" { Log.write("put Music's volume back to \(v)") }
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

    /// An Apple Event addressed to Music.
    private static func event(_ eventClass: FourCharCode, _ eventID: FourCharCode) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: eventClass, eventID: eventID,
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                                           returnID: -1, transactionID: 0)
        // AppleScript always adds an empty "subject"; some commands need it.
        event.setAttribute(.null(), forKeyword: code("subj"))
        return event
    }

    /// Sends one Apple Event to Music from the calling thread and waits up to 2 s for the reply.
    private func sendNow(_ eventClass: FourCharCode, _ eventID: FourCharCode,
                         setUp: (NSAppleEventDescriptor) -> Void = { _ in }) {
        let event = Self.event(eventClass, eventID)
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

    /// Load a song at `position` (seconds), paused, muted while loading. (Playing it afterwards is up to
    /// the caller: Play or Pause may be pressed while this runs.)
    ///
    /// Music only queues the rest of a playlist when the whole playlist is started:
    /// playing one song (even "inside" its playlist) gives a one-song queue, so next
    /// does nothing and playback stops when the song ends. So start the playlist in
    /// order and skip to the song, waiting for each skip to land (~0.35 s a song).
    /// If that takes too long, fall back to the single song. If Music stops answering, start over once it
    /// answers again (see `patiently`).
    /// Result: "queue" (playlist queued), "single" (fallback) or "failed".
    func cue(trackID: String, playlistID: String, position: Double,
             done: @escaping @MainActor @Sendable (String) -> Void) {
        let t = trackID.filter { $0.isHexDigit }, p = playlistID.filter { $0.isHexDigit }
        // With no song ID, `mdCur is ""` would match while Music is still loading and report "queue".
        guard !t.isEmpty else {
            Log.write("cue: no song ID")
            DispatchQueue.main.async { done("failed") }
            return
        }
        let pos = position.isFinite ? max(0, Int(position)) : 0
        queue.async {
            let finish = { (result: String) in DispatchQueue.main.async { done(result) } }
            // A volume left over from a cue that was cut short goes back first, then the volume
            // the script is about to lower is saved, so it can be put back if this cue is cut short too.
            self.restoreSavedVolume()
            let key = Self.volumeToRestoreKey
            if UserDefaults.standard.object(forKey: key) == nil {
                guard let v = self.patiently({ CueScript.ask("sound volume", retry: $0) }).flatMap({ Int($0) }) else {
                    Log.write("cue: couldn't read Music's volume; not cueing")
                    return finish("failed")
                }
                UserDefaults.standard.set(v, forKey: key)
            }
            // Read here, not in the script: a second try would find it off.
            let shuffle = self.patiently { CueScript.ask("shuffle enabled", retry: $0) } == "true"
            let result = self.patiently {
                CueScript.source(track: t, playlist: p, position: pos, shuffle: shuffle, retry: $0)
            }
            self.restoreSavedVolume()   // the script leaves the volume at 1
            finish(result ?? "failed")
        }
    }

    /// Runs `script(false)` and, if Music stops answering, `script(true)`: the retry (see `CueScript.timeout`).
    private func patiently(_ script: (Bool) -> String) -> String? {
        if let result = execute(script(false), cacheable: false)?.stringValue { return result }
        guard unresponsive else { return nil }   // another error, or Music quit
        Log.write("cue: trying again once Music answers")
        return execute(script(true), cacheable: false)?.stringValue
    }

    // MARK: - Commands

    /// Fire-and-forget: don't wait for Music to finish (starting a playlist can
    /// take seconds, and waiting would stall every status update behind it).
    /// Does nothing if Music isn't running (it would launch it, window in front).
    /// `cacheable: false` for commands with a value in them (see `execute`).
    private func command(_ cmd: String, cacheable: Bool = true) { run(Self.telling(cmd), cacheable: cacheable) }
    private static func telling(_ cmd: String) -> String {
        """
        if application "Music" is not running then return
        tell application "Music"
            ignoring application responses
                \(cmd)
            end ignoring
        end tell
        """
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
            let event = Self.event(Self.code("hook"), Self.code(eventID))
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
    /// The newest volume asked for, until it's sent.
    private let wantedVolume = OSAllocatedUnfairLock<Int?>(initialState: nil)
    /// Music's own volume (not the Mac's). 0...100. Music drops a change that comes within ~0.1 s of another
    /// one, so of those waiting (behind a cue, say) only the newest is sent, and the script then waits.
    func setVolume(_ v: Int) {
        wantedVolume.withLock { $0 = max(0, min(100, v)) }
        queue.async {
            guard let v = self.wantedVolume.withLock({ v in defer { v = nil }; return v }) else { return }
            _ = self.execute(Self.telling("set sound volume to \(v)\ndelay 0.15"), cacheable: false)
        }
    }
    /// For a play before Music's volume was ever read: Music's own volume decides. It waits for
    /// Music's answer, so a play queued after it finds the volume already up.
    func raiseVolumeIfMuted(to v: Int) {
        run("""
        if application "Music" is not running then return
        with timeout of 5 seconds
        tell application "Music"
            if sound volume < 1 then set sound volume to \(max(1, min(100, v)))
        end tell
        end timeout
        """, cacheable: false)
    }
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
