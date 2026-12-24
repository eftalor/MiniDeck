/// The AppleScript that loads a song with the rest of its playlist queued (see `MusicBridge.cue`).
///
/// `with timeout` applies to each command, not to the whole script, and a `try` catches a timeout like
/// any other error. So the timeouts are short and every `try` passes -1712 on: once Music stops
/// answering, the script ends at that command instead of waiting again for each of the next ones.
public enum CueScript {
    /// `track` and `playlist` are persistent IDs, already reduced to hex digits; `playlist` may be empty.
    public static func source(track t: String, playlist p: String, position: Int) -> String {
        let rethrow = "if mdErr is -1712 then error number mdErr"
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
            with timeout of 10 seconds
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
        with timeout of 10 seconds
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
                set player position to \(position)
            on error number mdErr
                \(rethrow)
                set mdResult to "failed"
                pause
            end try
            try
                set shuffle enabled to mdShuffle
            on error number mdErr
                \(rethrow)
            end try
            set sound volume to mdVol
            return mdResult
        end tell
        end timeout
        """
    }
}
