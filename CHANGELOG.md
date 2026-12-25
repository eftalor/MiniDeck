# Changelog

## 0.36 (2026-12-25)

### Music and playback
- Pressing Pause while a song loads, or while Music starts after you pressed Play, now keeps it paused. Before, it
  played anyway.
- When Music stops answering while a song loads (for example while showing a message), the "Music is showing a
  message" button appears after about 10 seconds instead of minutes. Once Music answers again, MiniDeck loads the song
  again. Before, Music could then start another song by itself, and your place was lost.
- Resuming the first song of a playlist could start playing by itself. It now stays paused.
- If you quit Music while a song loads, it stays closed. Before, MiniDeck started it again.
- Double-clicking a song in the list while Music is muted no longer plays the songs it skips aloud.
- Music's volume is read while loading too, so Play right after launch no longer runs into Music's volume-0 warning,
  and scrolling the volume starts from the real value.
- Songs from outside a playlist (a station, Up Next) no longer show the previous playlist's name or save it for the
  next resume.
- If a song can't be loaded, MiniDeck stays paused instead of playing whatever Music had.
- Choosing a playlist while Music starts, then pressing Pause, keeps it paused. Play and Pause also work when Music
  takes more than 25 seconds to start.
- If Music doesn't say at launch whether it's playing, MiniDeck leaves it alone. The saved song stays on screen, and
  Play resumes it.
- Pause no longer starts the saved song when Music is already playing something else.
- After you press Play, or choose a playlist while Music starts, the button no longer shows Play while Music is
  playing. Old status answers, and the "paused" Music often reports just before a song starts, are ignored.
- The "Music is showing a message" button stays until Music really answers again.
- Music's volume is put back more reliably after a resume that was cut short, and when the saved song is no longer in
  your library (Music stayed silent).

### Interface
- Slow trackpad scrolling over the volume icon now changes the volume.
- The playlist picker keeps your selection when the list refreshes. If that playlist is gone, Return does nothing
  instead of playing another one.
- Showing the song list near the bottom of the screen moves the window up, so the whole list is visible.
- The progress bar no longer moves or jumps while a song loads.
- A quick click on a button no longer leaves its tooltip popping up afterwards.
- Album art that failed to download is tried again.

### Under the hood
- A full disk can no longer crash the log, and its last lines are written before MiniDeck quits.
- A song list from Music that doesn't add up is ignored, and the saved one is kept.
- `core-checks` grew to 156 checks and runs the song-loading script with stand-ins for Music's commands.

## 0.35 (2026-12-20)

Fixes from a code review (the full list, with what was skipped and why, is in `BUGS.md`).

### Music and playback
- Quitting MiniDeck while it was picking up where you left off could leave Music's volume at 1. The volume is now
  saved first and put back, at quit or the next time Music answers.
- Dragging the progress bar or toggling shuffle while Music was closed opened Music with its window in front.
  Every command now starts Music hidden, and no script can launch it. Dragging the bar on the saved song (before it's
  loaded) moves the spot it will resume from.
- When Music was slow to answer a button (for example while showing a message), the press could be sent twice:
  play/pause did nothing and Next skipped two songs.
- The "picking up where you left off" spinner stays until the resume is really done. Next and Previous pressed
  meanwhile run afterwards instead of landing in the middle of it.
- Next or Previous before the first Play no longer makes a later Play jump back to the saved song.
- If macOS blocks MiniDeck from controlling Music, the player says so, with a button that opens Privacy & Security >
  Automation.

### Interface
- Playlist search finds every match: "cak" now finds "Classic Rock Anthems".
- Tooltips no longer get stuck on screen (the volume's, or after a click in another app). The strip's grip and title
  now have tooltips that work while MiniDeck isn't active.
- In the playlist picker, rows scrolling under a still pointer no longer steal the keyboard selection. After picking
  a playlist or pressing Esc, the keyboard goes back to the app you were typing in.
- Scrolling the volume on a trackpad stops when your fingers do (no glide).

### Under the hood
- Compiled scripts with a value in them (volume, position) are no longer kept forever.
- The album-art cache is trimmed once per launch, keeps only small pictures in memory, and doesn't re-ask the
  internet for albums it found nothing for. Lookups check the HTTP status.
- A library with no playlists no longer re-asks Music on every status check.
- The log rolls over to `MiniDeck.log.1` at 1 MB.
- Fewer redraws when nothing changed. Thread-safety checks in the Music bridge.
- New `MiniDeckCore` library with `swift run core-checks` (43 checks: search, Music's answers, window placement).

Earlier versions: see the GitHub releases.
