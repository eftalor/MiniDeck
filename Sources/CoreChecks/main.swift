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
    c.equal(uneven?.tracks.count, 0, "lists that don't line up give no songs")
    c.equal(uneven?.playlistID, "PID", "but keep the playlist ID")
    c.equal(MusicParse.tracks("PID" + p + p + p)?.tracks.count, 0, "empty playlist")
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
}

/// A stuck Music must end the cue at the first command that times out (-1712): each command waits
/// 10 s at most, and no `try` may swallow the timeout and go on to the next command.
func cueScript(_ c: inout Checks) {
    for playlist in ["DEF456", ""] {
        let what = playlist.isEmpty ? "cue without a playlist" : "cue in a playlist"
        let source = CueScript.source(track: "ABC123", playlist: playlist, position: 42)
        let lines = source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }

        let timeouts = lines.filter { $0.hasPrefix("with timeout of ") }.compactMap { Int($0.split(separator: " ")[3]) }
        c.expect(!timeouts.isEmpty && timeouts.allSatisfy { $0 <= 10 }, "\(what): timeouts are short, got \(timeouts)")

        let tries = lines.filter { $0 == "try" }.count
        let rethrown = lines.indices.dropLast().filter {
            lines[$0] == "on error number mdErr" && lines[$0 + 1] == "if mdErr is -1712 then error number mdErr"
        }.count
        c.equal(rethrown, tries, "\(what): every try passes a timeout on")
        c.expect(lines.contains("set player position to 42"), "\(what): seeks to the position")

        // A stuck Music at any command ends the script with -1712.
        let steps = playlist.isEmpty ? ["library", "pause"] : ["play", "id", "pause"]
        for step in steps { c.equal(runCue(source, failing: [step: -1712]), "-1712", "\(what): stuck at \(step)") }
        c.equal(runCue(source, failing: [:]), playlist.isEmpty ? "single" : "queue", "\(what): normal run")
        // Other errors still fall back, or report "failed".
        c.equal(runCue(source, failing: ["library": -1728, "play": -1728, "single": -1728]), "failed", "\(what): song not found")
        c.equal(runCue(source, failing: ["library": -1728, "play": -1728, "single": -1728, "pause": -1712]), "-1712",
                "\(what): song not found still pauses Music")
        if !playlist.isEmpty {
            c.equal(runCue(source, failing: ["play": -1728]), "single", "\(what): falls back to the single song")
            c.equal(runCue(source, failing: ["play": -1728, "single": -1712]), "-1712", "\(what): stuck in the fallback")
        }
    }
}

/// Runs a cue script with stand-ins for Music's commands (nothing is sent to Music, and its dictionary
/// isn't needed). `failing`: commands that fail, with their error numbers. Returns the script's result
/// or its error number.
func runCue(_ source: String, failing: [String: Int]) -> String {
    var s = source
    for (from, to) in [
        ("application \"Music\" is not running", "false"),
        ("tell application \"Music\"", "tell me"),
        ("sound volume", "mdFakeVolume"), ("shuffle enabled", "mdFakeShuffle"), ("player position", "mdFakePosition"),
        ("persistent ID of current track", "my mdCommand(\"id\")"),
        ("tell (first playlist whose persistent ID is \"DEF456\") to play (first track whose persistent ID is \"ABC123\")",
         "my mdCommand(\"single\")"),
        ("play (first track of library playlist 1 whose persistent ID is \"ABC123\")", "my mdCommand(\"library\")"),
        ("(first playlist whose persistent ID is \"DEF456\")", "\"list\""),
        ("play mdPl", "my mdCommand(\"play\")"), ("next track", "my mdCommand(\"next\")"),
        (" pause\n", " my mdCommand(\"pause\")\n"),
        // Standard Additions aren't there in a sandbox.
        ("current date", "0"), ("delay 0.05", ""), ("delay 0.6", ""),
    ] { s = s.replacingOccurrences(of: from, with: to) }
    let failures = failing.map { "if mdName is \"\($0.key)\" then error number \($0.value)" }.joined(separator: "\n")
    s = """
    property mdFakeVolume : 64
    property mdFakeShuffle : false
    property mdFakePosition : 0
    on mdCommand(mdName)
    \(failures)
    return "ABC123"
    end mdCommand

    """ + s
    var err: NSDictionary?
    let result = NSAppleScript(source: s)?.executeAndReturnError(&err)
    if let err { return "\(err[NSAppleScript.errorNumber] ?? err)" }
    return result?.stringValue ?? "no result"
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
}

func volumeBeforePlay(_ c: inout Checks) {
    c.equal(VolumeBeforePlay(level: 50, known: false), .unknown, "the default 50 isn't trusted")
    c.equal(VolumeBeforePlay(level: 50, known: true), .fine, "a volume read from Music is")
    c.equal(VolumeBeforePlay(level: 0, known: true), .raise, "0 is raised")
    c.equal(VolumeBeforePlay(level: 0, known: false), .raise, "muted here before the first read")
}

var checks = Checks()
playIntent(&checks)
volumeBeforePlay(&checks)
fuzzy(&checks)
status(&checks)
tracks(&checks)
placement(&checks)
cueScript(&checks)
print(checks.failed == 0 ? "All \(checks.total) checks passed" : "\(checks.failed) of \(checks.total) checks failed")
exit(checks.failed == 0 ? 0 : 1)
