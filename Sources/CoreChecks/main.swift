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

var checks = Checks()
fuzzy(&checks)
status(&checks)
tracks(&checks)
placement(&checks)
print(checks.failed == 0 ? "All \(checks.total) checks passed" : "\(checks.failed) of \(checks.total) checks failed")
exit(checks.failed == 0 ? 0 : 1)
