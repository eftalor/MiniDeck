/// The AppleScript that loads a song with the rest of its playlist queued (see `MusicBridge.cue`).
///
/// `with timeout` applies to each command, not to the whole script, and a `try` catches a timeout like
/// any other error. So the timeouts are short and every `try` passes -1712 on: once Music stops
/// answering, the script ends at that command instead of waiting again for each of the next ones.
/// The same goes for -609, Music quit or force-quit meanwhile: a further command would start it again.
public enum CueScript {
    /// `track` and `playlist` are persistent IDs, already reduced to hex digits; `playlist` may be empty.
    /// `shuffle`: what to leave shuffle at. `retry`: see `timeout`.
    public static func source(track t: String, playlist p: String, position: Int, shuffle: Bool,
                              retry: Bool = false) -> String {
        let rethrow = "if mdErr is in {-1712, -609} then error number mdErr"
        // Music starts a song a moment after `play`. Until then it ignores a pause, may still name the song
        // before, and can lose a skip. So wait for the start, and repeat a pause until it works.
        let started = """
            repeat 100 times
                if player state is playing then exit repeat
                delay 0.05
            end repeat
            """
        let paused = """
            repeat 20 times
                pause
                delay 0.05
                if not (player state is playing) then exit repeat
            end repeat
            """
        let walk = p.isEmpty ? "" : """
            try
                set mdPl to (first playlist whose persistent ID is "\(p)")
                set shuffle enabled to false
                play mdPl
                \(started)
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
            on error number mdErr
                \(rethrow)
            end try
            """
        let single = p.isEmpty
            ? "play (first track of library playlist 1 whose persistent ID is \"\(t)\")"
            : """
              try
                  tell (first playlist whose persistent ID is "\(p)") to play (first track whose persistent ID is "\(t)")
              on error number mdErr
                  \(rethrow)
                  play (first track of library playlist 1 whose persistent ID is "\(t)")
              end try
              """
        return """
        on mdCurrentID()
            with timeout of \(timeout(retry: retry)) seconds
            tell application "Music"
                try
                    return persistent ID of current track
                on error number mdErr
                    \(rethrow)
                    return ""
                end try
            end tell
            end timeout
        end mdCurrentID

        if application "Music" is not running then return "failed"
        with timeout of \(timeout(retry: retry)) seconds
        tell application "Music"
            set mdResult to "failed"
            try
                delay 0.15 -- a volume change just before could make Music drop this one (see restoreVolume)
                -- Nearly silent, but not 0: playing at 0 can make Music stop and show a warning.
                set sound volume to 1
                \(retry ? "delay 1" : "")
                \(paused)
                \(walk)
                if mdResult is not "queue" then
                    \(single)
                    delay 0.6
                    \(started)
                    set mdResult to "single"
                end if
                \(paused)
                set player position to \(position)
            on error number mdErr
                \(rethrow)
                set mdResult to "failed"
                \(paused)
            end try
            try
                set shuffle enabled to \(shuffle)
            on error number mdErr
                \(rethrow)
            end try
            return mdResult
        end tell
        end timeout
        """
    }

    /// Asks Music for `property`, as text.
    public static func ask(_ property: String, retry: Bool = false) -> String {
        """
        if application "Music" is not running then return ""
        with timeout of \(timeout(retry: retry)) seconds
        tell application "Music" to return (\(property) as string)
        end timeout
        """
    }

    /// Seconds, for each command. Short at first, so a stuck Music shows soon. The retry waits as long as it
    /// takes: a stuck Music still runs the last command it got once it's free, so giving up could leave it
    /// playing the wrong song.
    static func timeout(retry: Bool) -> Int { retry ? 86400 : 10 }

    /// Puts Music's volume back to `v` if it's still at the cue's 1 (or lower). "restored" and "ok" mean
    /// Music answered and the volume is right; anything else leaves that unknown.
    public static func restoreVolume(to v: Int) -> String {
        let v = max(0, min(100, v))
        return """
        if application "Music" is not running then return "not running"
        with timeout of 5 seconds
        tell application "Music"
            if sound volume > 1 then return "ok"
            -- Music drops a volume change that comes within ~0.1 s of another one, so check that it worked.
            repeat 5 times
                set sound volume to \(v)
                delay 0.15
                if sound volume > 1 or \(v) < 2 then return "restored"
            end repeat
        end tell
        end timeout
        return "failed"
        """
    }
}
