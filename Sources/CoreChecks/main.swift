// Checks for MiniDeckCore. Run with `swift run core-checks`; exits 1 if any check fails.
import CoreGraphics
import Foundation
import MiniDeckCore

struct Checks {
    private(set) var total = 0
    private(set) var failed = 0

    mutating func expect(_ ok: Bool, _ what: String, line: Int = #line) {
        total += 1
        if !ok { failed += 1; print("FAIL (main.swift:\(line)) \(what)") }
    }

    mutating func equal<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
        expect(a == b, "\(what): got \(a), expected \(b)", line: line)
    }
}

func fuzzy(_ c: inout Checks) {
    c.expect(Fuzzy.match("", "Anything").map { $0.hits.isEmpty } == true, "empty query matches everything")
    c.expect(Fuzzy.match("xyz", "Classic Rock") == nil, "letters that aren't there")
    c.expect(Fuzzy.match("rockx", "Rock") == nil, "query longer than the name")
    c.equal(Fuzzy.match("cr", "Classic Rock")?.hits ?? [], [0, 8], "word starts are preferred")
    c.equal(Fuzzy.match("ra", "Classic Rock Anthems")?.hits ?? [], [8, 13], "next letter at a word start")
    // A greedy walk jumped from "c" to the "A" of "Anthems" and then found no "k" (review, 2026-12-20).
    c.equal(Fuzzy.match("cak", "Classic Rock Anthems")?.hits ?? [], [0, 2, 11], "no false negative after a word-start jump")
    c.equal(Fuzzy.match("ock", "Rock Rocks")?.hits ?? [], [1, 2, 3], "a run beats letters spread out")
    c.equal(Fuzzy.match("CAFE", "Café del Mar")?.hits ?? [], [0, 1, 2, 3], "case and accents ignored")
    c.equal(Fuzzy.match("rock", " Rock")?.hits ?? [], [1, 2, 3, 4], "spaces in the name")
    c.equal(Fuzzy.match("r o", "Rock")?.hits ?? [], [0, 1], "spaces in the query are ignored")
    // Folding changes lengths: "ß" is "ss", "ﬁ" is "fi". Hits are positions in the original text.
    c.equal(Fuzzy.match("strasse", "Straße")?.hits ?? [], [0, 1, 2, 3, 4, 5], "ß matches ss")
    c.equal(Fuzzy.match("fine", "ﬁne")?.hits ?? [], [0, 1, 2], "ﬁ matches fi")
    if let a = Fuzzy.match("rock", "Rock Classics"), let b = Fuzzy.match("rock", "Hard Rock") {
        c.expect(a.score > b.score, "a match at the start ranks higher (\(a.score) vs \(b.score))")
    } else { c.expect(false, "rock matches both names") }
    if let a = Fuzzy.match("chill", "Chill Mix"), let b = Fuzzy.match("chill", "Coach Hill") {
        c.expect(a.score > b.score, "a run ranks above scattered letters (\(a.score) vs \(b.score))")
    } else { c.expect(false, "chill matches both names") }
}

func status(_ c: inout Checks) {
    let s = "\u{1F}"
    let full = ["playing", "true", "Song", "Artist", "Album", "215000", "12500", "ABC123", "My List", "DEF456", "64"]
        .joined(separator: s)
    if let t = MusicParse.status(full) {
        c.equal(t.state, .playing, "state")
        c.equal(t.shuffle, true, "shuffle")
        c.equal([t.name, t.artist, t.album], ["Song", "Artist", "Album"], "names")
        c.equal(t.duration, 215, "duration in seconds")
        c.equal(t.position, 12.5, "position in seconds")
        c.equal([t.trackID, t.playlist, t.playlistID], ["ABC123", "My List", "DEF456"], "IDs and playlist")
        c.equal(t.volume, 64, "volume")
    } else { c.expect(false, "full status parses") }

    let stopped = ["stopped", "false", "", "", "", "0", "0", "", "", "", "55"].joined(separator: s)
    c.equal(MusicParse.status(stopped)?.state, .stopped, "stopped")
    c.equal(MusicParse.status(stopped)?.volume, 55, "stopped keeps the volume")
    c.equal(MusicParse.status(stopped)?.name, "", "stopped has no song")

    let comma = ["paused", "false", "S", "A", "B", "215000,0", "2500,0", "X", "", "", "-1"].joined(separator: s)
    c.equal(MusicParse.status(comma)?.duration, 215, "decimal comma")
    c.equal(MusicParse.status(comma)?.position, 2.5, "decimal comma in the position")

    let short = ["paused", "true"].joined(separator: s)
    c.equal(MusicParse.status(short)?.state, .paused, "missing fields: state")
    c.equal(MusicParse.status(short)?.volume, -1, "missing fields: volume unknown")
    c.equal(MusicParse.status(short)?.duration, 0, "missing fields: no duration")

    c.equal(MusicParse.status("fast forwarding")?.state, .paused, "other states count as paused")
    c.expect(MusicParse.status("") == nil, "empty answer (Music not running) is nil")
}

func tracks(_ c: inout Checks) {
    let p = "\u{1D}", t = "\u{1E}"
    let ok = MusicParse.tracks("PID" + p + "a" + t + "b" + p + "One" + t + "Two" + p + "X" + t + "Y")
    c.equal(ok?.playlistID, "PID", "playlist ID")
    c.equal(ok?.tracks, [QueueTrack(id: 0, trackID: "a", name: "One", artist: "X"),
                         QueueTrack(id: 1, trackID: "b", name: "Two", artist: "Y")], "two songs in order")
    let uneven = MusicParse.tracks("PID" + p + "a" + t + "b" + p + "One" + p + "X" + t + "Y")
    // An empty list here would replace the good one in the cache.
    c.expect(uneven == nil, "lists that don't line up are no answer, not an empty playlist")
    c.expect(MusicParse.tracks("PID" + p + p + "One" + p) == nil, "a name without an ID is no answer either")
    c.equal(MusicParse.tracks("PID" + p + p + p)?.tracks.count, 0, "empty playlist")
    c.equal(MusicParse.tracks("PID" + p + "a" + p + p)?.tracks.count, 1, "a song without a name or artist")
    c.expect(MusicParse.tracks("") == nil, "empty answer is nil")
    c.expect(MusicParse.tracks("PID" + p + "a") == nil, "wrong number of parts is nil")
}

func placement(_ c: inout Checks) {
    let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let size = NSSize(width: 300, height: 50)
    func at(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x, y: y, width: 200, height: 100) }
    c.equal(Placement.anchored(at(10, 690), size, in: screen), NSPoint(x: 10, y: 790), "top-left corner stays")
    c.equal(Placement.anchored(at(790, 690), size, in: screen), NSPoint(x: 690, y: 790), "top-right corner stays")
    c.equal(Placement.anchored(at(10, 10), size, in: screen), NSPoint(x: 10, y: 60), "bottom-left corner stays")
    c.equal(Placement.anchored(at(790, 10), size, in: screen), NSPoint(x: 690, y: 60), "bottom-right corner stays")
    c.equal(Placement.anchored(at(-150, 690), size, in: screen), NSPoint(x: 0, y: 790), "kept on the screen")

    // The song list makes the window taller (100 to 320 here); a Dock takes the lowest 60 points.
    let vf = NSRect(x: 0, y: 60, width: 1000, height: 700)
    c.equal(Placement.resizedTop(at(10, 500), to: 320, in: vf), 600, "room below: the top edge stays")
    c.equal(Placement.resizedTop(at(10, 100), to: 320, in: vf), 380, "no room below: moved up onto the screen")
    c.equal(Placement.resizedTop(at(10, 100), to: 900, in: vf), 760, "taller than the screen: the top stays visible")
    c.equal(Placement.resizedTop(at(10, 20), to: 50, in: vf), 120, "shrinking never moves the top")
    c.equal(Placement.resizedTop(at(10, 710), to: 900, in: vf), 810, "never moved down")
}

func songClock(_ c: inout Checks) {
    let start = Date(timeIntervalSinceReferenceDate: 1000), later = start.addingTimeInterval(7)
    func at(_ p: Double, of d: Double, running: Bool) -> Double {
        SongClock.position(p, since: start, duration: d, running: running, at: later)
    }
    c.equal(at(30, of: 200, running: true), 37, "counts the time played since the last read")
    c.equal(at(30, of: 200, running: false), 30, "stands still while paused or loading")
    c.equal(at(198, of: 200, running: true), 200, "stops at the end of the song")
    c.equal(at(30, of: 0, running: true), 37, "unknown length")
}

func volumeSteps(_ c: inout Checks) {
    var s = VolumeSteps()
    c.equal((1...8).map { _ in s.add(0.25) }, [0, 0, 0, 1, 0, 0, 0, 1], "a slow scroll adds up")
    c.equal((1...4).map { _ in s.add(-0.25) }.reduce(0, +), -1, "and down")
    c.equal(s.add(10), 10, "whole steps pass through")
    c.equal(s.add(2.5), 2, "the rest is kept")
    c.equal(s.add(0.5), 1, "for the next step")
}

func pickerSelection(_ c: inout Checks) {
    let old = ["a", "b", "c"], new = ["x", "a", "b", "c"]
    c.equal(PickerSelection.refreshed("b", in: new), "b", "the same playlist stays selected when the list changes")
    c.equal(PickerSelection.refreshed(nil, in: new), "x", "the first one when the list arrives")
    c.equal(PickerSelection.refreshed("gone", in: new), nil, "a deleted one isn't swapped for another")
    c.equal(PickerSelection.moved("b", by: 1, in: old), "c", "down")
    c.equal(PickerSelection.moved("b", by: -10, in: old), "a", "a page up stops at the first")
    c.equal(PickerSelection.moved("c", by: 1, in: old), "c", "down stops at the last")
    c.equal(PickerSelection.moved(nil, by: 1, in: old), "a", "an arrow with nothing selected")
    c.equal(PickerSelection.moved("a", by: 1, in: []), nil, "empty list")
}

func logFile(_ c: inout Checks) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("core-checks-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("log")
    LogFile.append(Data("one\n".utf8), to: file)
    LogFile.append(Data("two\n".utf8), to: file)
    c.equal(try? String(contentsOf: file, encoding: .utf8), "one\ntwo\n", "creates the file, then appends")
    LogFile.append(Data("x".utf8), to: dir.appendingPathComponent("missing/log"))
    // A pipe opens but can't seek: `seekToEndOfFile` throws an NSException there, which ends the process.
    let pipe = dir.appendingPathComponent("pipe")
    c.equal(mkfifo(pipe.path, 0o600), 0, "test pipe")
    let fd = open(pipe.path, O_RDWR | O_NONBLOCK)
    c.expect(fd >= 0, "test pipe opens")
    if fd >= 0 { LogFile.append(Data("x".utf8), to: pipe); close(fd) }
    c.expect(true, "an I/O error doesn't crash")
}

/// Putting back the volume a cut-short cue left at 1. The bridge forgets the saved volume only after
/// "restored" or "ok".
func restoreVolume(_ c: inout Checks) {
    let source = CueScript.restoreVolume(to: 64)
    c.expect(source.contains("set sound volume to 64"), "restores the saved volume")
    c.equal(runCue(source, failing: [:], volume: 1), "restored", "still at the cue's 1")
    c.equal(runCue(source, failing: [:], volume: 30), "ok", "changed since: left alone")
    c.expect(CueScript.restoreVolume(to: 300).contains("set sound volume to 100"), "kept within 0...100")
    c.equal(runCue(CueScript.ask("sound volume"), failing: [:]), "64", "asks for the volume to put back")
    c.expect(CueScript.ask("sound volume", retry: true).contains("with timeout of 86400 seconds"), "the next try is patient")
    c.equal(runCue(source.replacingOccurrences(of: "\"Music\" is not running", with: "\"Music\" is not running or true"),
                   failing: [:], volume: 1), "not running", "Music closed: not confirmed")
}

/// A stuck Music must end the cue at the first command that times out (-1712): each command waits
/// 10 s at most, and no `try` may swallow the timeout and go on to the next command.
func cueScript(_ c: inout Checks) {
    for playlist in ["DEF456", ""] {
        let what = playlist.isEmpty ? "cue without a playlist" : "cue in a playlist"
        let source = CueScript.source(track: "ABC123", playlist: playlist, position: 42, shuffle: true)
        let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        let timeouts = lines.filter { $0.hasPrefix("with timeout of ") }.compactMap { Int($0.split(separator: " ")[3]) }
        c.expect(!timeouts.isEmpty && timeouts.allSatisfy { $0 <= 10 }, "\(what): timeouts are short, got \(timeouts)")

        let tries = lines.filter { $0 == "try" }.count
        let rethrown = lines.filter { $0 == "if mdErr is in {-1712, -609} then error number mdErr" }.count
        c.equal(rethrown, tries, "\(what): every try passes a timeout on")
        c.expect(lines.contains("set player position to 42"), "\(what): seeks to the position")

        // A stuck Music at any command ends the script with -1712. The next try waits as long as it takes.
        let steps = playlist.isEmpty ? ["library", "pause"] : ["play", "id", "pause"]
        for step in steps { c.equal(runCue(source, failing: [step: -1712]), "-1712", "\(what): stuck at \(step)") }
        // Music force-quit while the script waits for it: any further command would start it again.
        for step in steps { c.equal(runCue(source, failing: [step: -609]), "-609", "\(what): Music quit at \(step)") }
        // The stand-in needs a moment to start a song, as Music does: until then it ignores a pause and names
        // the song before. A resume of a playlist's first song could end up playing (2026-12-25).
        c.equal(runCue(source, failing: [:]), playlist.isEmpty ? "single" : "queue", "\(what): normal run, ends paused")
        c.equal(runCue(source, failing: [:], playing: true), playlist.isEmpty ? "single" : "queue", "\(what): while Music plays")
        let retry = CueScript.source(track: "ABC123", playlist: playlist, position: 42, shuffle: true, retry: true)
        c.equal(retry.components(separatedBy: "with timeout of 86400 seconds").count, 3, "\(what): the next try is patient")
        c.equal(runCue(retry, failing: [:], late: true), playlist.isEmpty ? "single" : "queue", "\(what): next try")
        // Other errors still fall back, or report "failed".
        c.equal(runCue(source, failing: ["library": -1728, "play": -1728, "single": -1728]), "failed", "\(what): song not found")
        if !playlist.isEmpty {
            c.equal(runCue(source, failing: [:], at: 3), "queue", "\(what): skips to the third song")
            c.equal(runCue(source, failing: [:], at: 0), "single", "\(what): song no longer in the playlist")
            c.equal(runCue(source, failing: ["library": -1728, "single": -1728], at: 0), "failed",
                    "\(what): song gone altogether, Music paused in the middle of a skip")
            let unshuffled = CueScript.source(track: "ABC123", playlist: playlist, position: 42, shuffle: false)
            c.equal(runCue(unshuffled, failing: [:]), "queue, shuffle off", "\(what): shuffle was off")
            c.equal(runCue(source, failing: ["play": -1728]), "single", "\(what): falls back to the single song")
            c.equal(runCue(source, failing: ["play": -1728, "single": -1712]), "-1712", "\(what): stuck in the fallback")
        }
    }
}

/// Runs a cue script with stand-ins for Music's commands (nothing is sent to Music, and its dictionary
/// isn't needed). `failing`: commands that fail, with their error numbers. Returns the script's result
/// or its error number, and what it left wrong: another song, one playing (or played aloud), shuffle not
/// put back, or the volume. `late`: a song is about to start, from a command Music got before it stopped
/// answering. `at`: which song of its playlist the wanted one is (0: not in it).
func runCue(_ source: String, failing: [String: Int], volume: Int = 64, playing: Bool = false,
            late: Bool = false, at place: Int = 1) -> String {
    let start = source.range(of: "if application \"Music\" is not running")!.lowerBound
    var s = String(source[..<start]) + "try\n" + source[start...] + "\non error number mdErr\nreturn my mdEnd(mdErr as text)\nend try"
    for (from, to) in [
        ("application \"Music\" is not running", "false"),
        ("tell application \"Music\"", "tell me"),
        ("set sound volume to ", "my mdSetVolume:"), ("sound volume", "(my mdVolume())"),
        ("shuffle enabled", "mdFakeShuffle"), ("player position", "mdFakePosition"),
        ("persistent ID of current track", "my mdCommand(\"id\")"),
        ("tell (first playlist whose persistent ID is \"DEF456\") to play (first track whose persistent ID is \"ABC123\")",
         "my mdCommand(\"single\")"),
        ("play (first track of library playlist 1 whose persistent ID is \"ABC123\")", "my mdCommand(\"library\")"),
        ("(first playlist whose persistent ID is \"DEF456\")", "\"list\""),
        ("play mdPl", "my mdCommand(\"play\")"), ("next track", "my mdCommand(\"next\")"),
        (" pause\n", " my mdCommand(\"pause\")\n"), ("player state is playing", "my mdCommand(\"state\")"),
        ("return mdResult", "return my mdEnd(mdResult)"),
        ("return \"restored\"", "return my mdEnd(\"restored\")"),
        // Standard Additions aren't there in a sandbox.
        ("current date", "my mdNow()"), ("delay 0.05", "my mdWait(1)"), ("delay 0.15", "my mdWait(3)"),
        ("delay 0.6", "my mdWait(12)"), ("delay 1\n", "my mdWait(20)\n"),
    ] { s = s.replacingOccurrences(of: from, with: to) }
    let failures = failing.map { "if mdName is \"\($0.key)\" then error number \($0.value)" }.joined(separator: "\n")
    s = """
    property mdFakeVolume : \(volume)
    property mdFakeShuffle : true
    property mdFakePosition : 0
    property mdPlaying : \(playing || late)
    property mdBefore : false -- what it did when a song was started
    property mdStarting : \(late ? 15 : 0) -- a song takes this many waits to start
    property mdSong : "0LD"
    property mdSongBefore : "0LD"
    property mdPlace : 0 -- which song of the playlist that is
    property mdAloud : false
    property mdSeconds : 0
    property mdWaited : false -- Music drops a volume change right after another one (as just before the script)
    on mdVolume()
    if mdFakeVolume is 1 then return 0 -- as Music does
    return mdFakeVolume
    end mdVolume
    on mdSetVolume:mdLevel
    if mdWaited then set mdFakeVolume to mdLevel
    set mdWaited to false
    end mdSetVolume:
    on mdCommand(mdName)
    \(failures)
    if mdName is "id" then
        if mdStarting > 0 then return mdSongBefore
        return mdSong
    else if mdName is "state" then
        if mdStarting > 0 then return mdBefore
        return mdPlaying
    else if mdName is "pause" then
        if mdStarting < 0 then set mdPlaying to false -- it may ignore the first one after a start, too
    else if mdName is not "next" or mdStarting ≤ 0 then -- else the skip is lost
        set mdSongBefore to mdSong
        set mdBefore to mdPlaying
        set mdPlaying to true
        if mdFakeVolume > 1 then set mdAloud to true
        set mdPlace to mdPlace + 1
        if mdName is "play" then set mdPlace to 1
        -- Shuffled, or still busy with a `play` from before (a skip doesn't matter): some other song.
        if mdName is "play" and mdFakeShuffle or mdStarting > 7 then set mdPlace to 1000
        set mdSong to "FFF" & mdPlace
        if mdPlace is \(place) or mdPlace < 1000 and mdName is in {"library", "single"} then set mdSong to "ABC123"
        set mdStarting to 15
        if mdName is "next" then set mdStarting to 7
    end if
    end mdCommand
    on mdWait(mdTicks)
    set mdStarting to mdStarting - mdTicks
    if mdTicks > 2 then set mdWaited to true
    end mdWait
    on mdNow()
    set mdSeconds to mdSeconds + 1
    return mdSeconds
    end mdNow
    on mdEnd(mdWhat)
    if mdWhat starts with "-" then return mdWhat
    set mdGoal to 1 -- where a cue leaves it
    if mdWhat is "restored" then set mdGoal to 64
    if mdFakeVolume is not mdGoal then set mdWhat to mdWhat & ", volume " & mdFakeVolume
    if mdPlaying then set mdWhat to mdWhat & ", still playing"
    if mdAloud then set mdWhat to mdWhat & ", played aloud"
    if mdWhat starts with "queue" or mdWhat starts with "single" then
        if mdSong is not "ABC123" then set mdWhat to mdWhat & ", wrong song"
    end if
    if not mdFakeShuffle then set mdWhat to mdWhat & ", shuffle off"
    return mdWhat
    end mdEnd

    """ + s
    var err: NSDictionary?
    let result = NSAppleScript(source: s)?.executeAndReturnError(&err)
    if let err { return "\(err[NSAppleScript.errorNumber] ?? err)" }
    return result?.stringValue ?? "no result"
}

func pollGate(_ c: inout Checks) {
    var g = PollGate()
    c.expect(g.begin(changed: true), "nothing asked yet: ask")
    c.expect(!g.finish(), "nothing changed meanwhile: the answer counts")
    c.expect(g.begin(changed: false), "answered: ask again")
    c.expect(!g.begin(changed: false), "one question at a time")
    c.expect(!g.finish(), "a skipped routine poll doesn't outdate the answer")
    _ = g.begin(changed: true)
    // Music's paused/playing pair right after a play: the late "paused" stayed on the button (2026-12-25).
    c.expect(!g.begin(changed: true), "still one question at a time")
    c.expect(g.finish(), "a change during the question outdates the answer")
    c.expect(g.begin(changed: false) && !g.finish(), "and only that answer")
}

func stateHold(_ c: inout Checks) {
    let t0 = Date(timeIntervalSinceReferenceDate: 0)
    func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    func song(_ id: String, _ state: PlayerState, _ position: Double = 0) -> TrackInfo {
        var t = TrackInfo(); t.trackID = id; t.name = id; t.state = state; t.position = position; return t
    }
    var h = StateHold()
    c.equal(h.applied(to: song("A", .paused), over: song("A", .playing), at: at(0)).state, .paused, "nothing pressed: Music decides")

    // Play, or a playlist chosen while loading: Music reports the new song paused, then playing. The
    // button stayed on Play for 15 s while Music played (review, 2026-12-25).
    h.begin(.playing, at: at(0))
    var shown = h.applied(to: song("B", .paused), over: song("A", .playing, 50), at: at(0.2))
    c.equal(shown.trackID, "B", "the new song is shown")
    c.equal(shown.state, .playing, "its short 'paused' isn't")
    c.equal(h.nextPoll(in: 15, at: at(0.2)), at(1.5), "Music disagrees: ask again as soon as the hold ends")
    c.equal(h.nextPoll(in: 1, at: at(0.2)), at(1.2), "unless a poll is due sooner")
    shown = h.applied(to: song("B", .playing), over: shown, at: at(0.4))
    c.equal(shown.state, .playing, "and its 'playing' isn't mistaken for an old answer")
    c.equal(h.nextPoll(in: 15, at: at(0.4)), at(15.4), "Music agrees: no extra question")

    // A cold start: nothing is loaded for a moment. That's shown (the song list and the saved song rely on it).
    shown = h.applied(to: TrackInfo(), over: shown, at: at(0.5))
    c.equal(shown, TrackInfo(), "'stopped' counts at once")
    var unnamed = TrackInfo(); unnamed.state = .paused
    c.equal(h.applied(to: unnamed, over: shown, at: at(0.55)).state, .stopped, "a 'paused' without a song changes nothing")
    c.equal(h.applied(to: TrackInfo(), over: shown, at: at(0.55)).state, .stopped, "nor does a second 'stopped'")
    c.equal(h.nextPoll(in: 15, at: at(0.55)), at(15.55), "and what's shown is what Music says")
    unnamed.state = .playing
    _ = h.applied(to: unnamed, over: shown, at: at(0.57))
    c.equal(h.nextPoll(in: 15, at: at(0.57)), at(1.5), "Music plays something without a name: ask again soon")
    unnamed.state = .paused
    c.equal(h.applied(to: song("B", .paused), over: shown, at: at(0.6)).state, .playing, "the song after it starts as playing")

    // A playlist chosen while Music is closed and nothing is on screen: the song takes 2-3 s to start.
    var waiting = TrackInfo(); waiting.state = .playing
    h.begin(.playing, at: at(5))
    c.equal(h.applied(to: unnamed, over: waiting, at: at(5.1)).state, .playing, "nothing on screen: a 'paused' without a song can wait")
    c.equal(h.applied(to: TrackInfo(), over: waiting, at: at(5.2)).state, .playing, "and so can 'stopped'")
    c.equal(h.nextPoll(in: 5, at: at(5.2)), at(6.5), "but Music is asked again when the hold ends")

    // Next, then Pause: a late 'playing' for the new song comes before its 'paused'.
    h.begin(.paused, at: at(10))
    c.equal(h.nextPoll(in: 15, at: at(10)), at(25), "a new press starts afresh")
    shown = h.applied(to: song("B", .playing), over: song("A", .paused), at: at(10.2))
    c.equal(shown.state, .paused, "Pause holds across a song change")

    c.equal(h.applied(to: song("A", .playing, 9), over: song("A", .paused, 7), at: at(10.3)).position, 7, "same song: the position stays")
    c.equal(h.applied(to: song("B", .playing, 9), over: song("A", .paused, 7), at: at(10.3)).position, 9, "another song: Music's position")
    c.equal(h.applied(to: song("A", .playing), over: song("A", .paused), at: at(11.5)).state, .playing, "after 1.5 s Music decides again")
    c.equal(h.nextPoll(in: 15, at: at(11.5)), at(26.5), "and the usual interval applies")

    // Right after a load Music says for up to ~2 s that the position is 0. MiniDeck then jumped to 0:00
    // after a resume, and quitting at that moment lost the place (2026-12-25).
    h = StateHold()
    h.loaded(at: at(20))
    c.equal(h.applied(to: song("A", .paused), over: song("A", .paused, 77), at: at(22)).position, 77, "just loaded: the position asked for stays")
    c.equal(h.applied(to: song("A", .playing), over: song("A", .paused, 77), at: at(22)).state, .playing, "but Music decides whether it plays")
    c.equal(h.applied(to: song("B", .paused, 9), over: song("A", .paused, 77), at: at(22)).position, 9, "and where another song is")
    c.equal(h.applied(to: song("A", .paused), over: song("A", .paused, 77), at: at(22.5)).position, 0, "after 2.5 s its position counts again")
}

func playIntent(_ c: inout Checks) {
    var i = PlayIntent()
    i.begin(thenPlay: true, alreadyLoading: false)
    c.equal(i.finish(), true, "a song meant to play plays")
    c.equal(i.finish(), false, "only once")

    i.begin(thenPlay: true, alreadyLoading: false)
    i.toggle()
    c.equal(i.finish(), false, "Pause while loading a song meant to play")

    i.begin(thenPlay: true, alreadyLoading: false)
    i.toggle(); i.toggle()
    c.equal(i.finish(), true, "Pause, then Play again")

    i.begin(thenPlay: false, alreadyLoading: false)
    i.toggle()
    c.equal(i.finish(), true, "Play during the resume at launch")

    // Play starts Music, Pause is pressed, then the resume step begins.
    i.begin(thenPlay: true, alreadyLoading: false)
    i.toggle()
    i.begin(thenPlay: true, alreadyLoading: true)
    c.equal(i.finish(), false, "the next loading step keeps the Pause")

    i.begin(thenPlay: true, alreadyLoading: false)
    i.cancel()
    c.equal(i.finish(), false, "a song that couldn't be loaded doesn't play")

    // A playlist chosen while Music starts or a song loads.
    i.begin(thenPlay: false, alreadyLoading: false)
    i.want()
    c.equal(i.finish(), true, "a playlist chosen while loading plays")
    i.begin(thenPlay: false, alreadyLoading: false)
    i.want(); i.toggle()
    c.equal(i.finish(), false, "unless paused meanwhile")
}

func volumeBeforePlay(_ c: inout Checks) {
    c.equal(VolumeBeforePlay(level: 50, known: false), .unknown, "the default 50 isn't trusted")
    c.equal(VolumeBeforePlay(level: 50, known: true), .fine, "a volume read from Music is")
    c.equal(VolumeBeforePlay(level: 0, known: true), .raise, "0 is raised")
    c.equal(VolumeBeforePlay(level: 0, known: false), .raise, "muted here before the first read")
}

var checks = Checks()
playIntent(&checks)
pollGate(&checks)
stateHold(&checks)
volumeBeforePlay(&checks)
fuzzy(&checks)
status(&checks)
tracks(&checks)
placement(&checks)
songClock(&checks)
volumeSteps(&checks)
pickerSelection(&checks)
logFile(&checks)
restoreVolume(&checks)
cueScript(&checks)
print(checks.failed == 0 ? "All \(checks.total) checks passed" : "\(checks.failed) of \(checks.total) checks failed")
exit(checks.failed == 0 ? 0 : 1)
