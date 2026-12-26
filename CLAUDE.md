# MiniDeck: notes for working on it

A floating mini player for Apple Music on macOS that controls Music.app through AppleScript and Apple Events.
User-facing docs are in `README.md`. This file covers how to build, test and release, and the traps found so far
(up to 0.36, 2026-12-25).

## Build

- Swift Package Manager. Only the **Command Line Tools** are installed on the dev Mac (no Xcode).
  - SwiftUI's `@State` (and other macro-based property wrappers) **don't compile** there: the macro plugin is
    missing. Keep view state in ObservableObjects (`PlayerModel`, or `UIState.swift` for fast-changing state)
    and pass `Binding(get:set:)` or `$object.property`.
  - `@Binding` in an `NSViewRepresentable` works.
  - `@Observable` is a macro too, so observation is plain `ObservableObject`. Any `@Published` change rebuilds
    every view watching that object, so state that changes often (hover, progress drag, volume, the playlist
    picker) lives in small objects in `UIState.swift`, each watched only by the subview that shows it
    (`WindowButtons`, `ProgressBar`, `VolumeButton`, `PlaylistMenu`). `TrackListView` takes plain values and is
    used with `.equatable()`. Keep new fast-changing state out of `PlayerModel`'s `@Published` properties.
- **Strict concurrency is on** (`StrictConcurrency` in `Package.swift`, as warnings) and the build has **zero compiler
  warnings**: keep it that way. (The linker's `search path ... not found` lines come from the Command Line Tools.)
  `PlayerModel`, `AppDelegate`, `About` and `Tooltip` are `@MainActor`. MusicBridge parses
  script results into `Sendable` values on its queue and calls `@MainActor @Sendable` completions on main.
  Main-queue callbacks (Timer, NotificationCenter with `queue: .main`) use `MainActor.assumeIsolated`.
- **Checks:** `swift run core-checks` runs the checks in `Sources/CoreChecks` against `MiniDeckCore` (what's in it: see
  the code map) and exits 1 on a failure. It's a plain executable because the Command Line Tools have no XCTest and
  Swift Testing needs macros; `swift test` finds no tests. Put new pure logic in `MiniDeckCore` and add checks for it.
- `swift build` is a quick compile check. `./build.sh` makes the real app: arm64 and x86_64 built separately
  (`--scratch-path .build-arm64` / `.build-x86`), joined with `lipo`, ad-hoc signed, bundle id `local.minideck`,
  version from `VERSION`. It leaves `MiniDeck.app` and `dist/MiniDeck.zip`; `--install` copies to `~/Applications`.
  - Binaries are found with `swift build --show-bin-path`, because the output folder differs between Swift versions.
- The user runs MiniDeck from `/Applications`. To test a build locally:
  `pkill -x MiniDeck; rm -rf /Applications/MiniDeck.app && cp -R MiniDeck.app /Applications/ && open /Applications/MiniDeck.app`.

## Release

- `CHANGELOG.md` (since 0.35): one section per version, written from the commits since the last release.
- `./release.sh X.Y "notes"`:
  - checks for a clean tree on `main`;
  - writes `VERSION` and commits it;
  - makes an annotated tag (its message becomes the release notes), pushes, then follows the CI run.
    Git strips lines starting with `#` from the tag message, so CHANGELOG headings (`### Interface`) vanish:
    pass them as `**bold**` lines (done for 0.35 and 0.36).
  - It can end with `failed to get jobs: HTTP 404` right after the push, when GitHub hasn't listed the run's jobs yet.
    The release is still being built: don't run it again, follow the run with `gh run list --workflow build.yml` and
    `gh run watch <id>`.
- `.github/workflows/build.yml`:
  - runner `macos-26`, newest `/Applications/Xcode_26.*`, fails if the SDK is below 26 (Liquid Glass needs it);
  - builds with one retry, then checks both architectures, `NSGlassEffectView`, the version and the signature;
  - uploads the artifact; on a `v*` tag, publishes the release with `MiniDeck-X.Y.zip` and a plain `MiniDeck.zip`
    (the README's terminal install uses `releases/latest/download/MiniDeck.zip`).
  - `paths-ignore` skips docs, `*.md` and `VERSION`.
- `rerun-once.yml` re-runs a failed Build once (macOS arm64 runners sometimes aren't available:
  "job was not acquired by Runner").
  - A run that sits queued and is cancelled after 15 min with 0 steps can keep failing the same way on re-runs.
    Start a fresh run on the tag instead: `gh workflow run build.yml --ref vX.Y` (still a tag build, so it publishes
    the release). On 2026-12-14 that got a runner at once after three failed tries.
- Pushing workflow files needs the gh token's `workflow` scope (`gh auth refresh -h github.com -s workflow`). The
  repo's credential helper is reset to only `!gh auth git-credential`, because a global osxkeychain helper held a
  stale token.
- Only release when the user asks ("release it"). Show the exact diff before committing, and push to `main` only with
  the user's explicit approval.

## Code map

- `Sources/MiniDeckCore` (library: no UI, never talks to Music), checked by `Sources/CoreChecks`:
  - `Types.swift`: `PlayerState`, `TrackInfo`, `QueueTrack`; `MusicParse` (status and song-list answers); `PlayIntent`
    (play once loading ends?), `PollGate` (drops a status answer from before a change), `StateHold` (keeps the pressed
    state and a loaded position on screen for a moment); `VolumeBeforePlay`, `VolumeSteps`, `SongClock`,
    `PickerSelection`, `LogFile`, `Placement`;
  - `CueScript.swift`: the scripts that load a song and put the volume back (see the queue section below);
  - `Fuzzy.swift`: the picker's search (subsequence match that scores word starts and runs, ignores case and accents).
- `BUGS.md` (Hebrew): the 2026-12-20 code review and the two fix rounds of 0.36: what was fixed, what was skipped and
  why. **The open bugs are listed at its end.**
- `MusicBridge.swift`:
  - all Music access: NSAppleScripts run on one serial queue (NSAppleScript isn't thread-safe; `execute` asserts
    it). Only fixed scripts are cached (`cacheable: false` for any with a value in them, or each value would add a
    compiled copy for good);
  - **every script starts with `if application "Music" is not running then return ...`**: `tell application
    "Music"` launches a closed Music with its window in front, and a script can wait in the queue while Music quits;
  - transport buttons send raw Apple Events (`hookPlPs` / `hookNext` / `hookPrev`) so they never wait behind a slow
    query. A timeout isn't resent (the event is already in Music's queue); the AppleScript fallback is only for
    events Music didn't get or doesn't handle;
  - `status` returns 11 fields separated by U+001F, logged as `|` (the last is Music's `sound volume`);
  - `cue(trackID:playlistID:position:)`: see the queue section below. Its script is `CueScript` in `MiniDeckCore`;
    core-checks runs it with stand-ins for Music's commands.
- `PlayerModel.swift`:
  - state; polling (1 s tick timer, polls every 1 s while loading, 5 s while playing and visible, 15 s otherwise, and
    soon after a button press); Music's `com.apple.Music.playerInfo` distributed notification for instant updates;
  - resume (saved in UserDefaults on quit and every 10 s while playing), volume, refreshing the playlists and playing
    the picker's choice.
- `PlayerView.swift`:
  - the player; the volume popover; the playlist picker popover; the right-click menu;
  - `ScrollCatcher` (scroll over the volume icon);
  - `SearchField` (an NSSearchField wrapper that handles arrows, Return and Esc).
- **Controls-only strip** (`model.compact`, 2026-11-29; user's spec):
  - `PlayerView.strip`: grip, prev/play/next, `Marquee` title, volume, playlist picker; 340 pt wide, as tall as
    the menu bar (`model.stripHeight`, from `safeAreaInsets.top` on a notched screen, else
    `frame.maxY - visibleFrame.maxY`; 34 pt on the Air). Switch: the button left of the pin, right-click menu,
    ⇧⌘M (app menu), double-click the strip's title or grip.
  - `Marquee.swift`: `DragAreaView` (drags the window with `performDrag`, double-click action) and `MarqueeView`
    (a `CATextLayer` with a keyframe `position.x` animation: 2 s hold, 30 pt/s, the text twice with a `•` gap;
    paused on hover via layer `speed`/`timeOffset`; only while playing and visible; truncates with Reduce Motion).
    It restarts only when its key (content, size, scroll on/off, scale) changes, so polls don't reset it.
  - `main.swift` placement: each mode's top-left corner in UserDefaults `fullTopLeft` / `stripTopLeft` (the old
    `NSWindow Frame MiniDeckPanel` autosave is read once to migrate, then no longer used). On a switch the mode's
    saved spot wins if half of it is on a screen; otherwise the corner nearest the screen edges stays put.
    `placing` stops saves while code moves the window.
  - **Spaces (both modes, user's choice):** `collectionBehavior = []`, so the panel stays on the Space it opened on
    and never shows over full-screen apps. Before 2026-11-29 it was `[.canJoinAllSpaces, .fullScreenAuxiliary]`.
- `UIState.swift`: `Observed<T>`, `VolumeState`, `PlaylistPicker` (query, selection, and the fuzzy-filtered
  list, recomputed only when the query or the playlists change).
- `TrackListView.swift`: the song list (`Equatable`; VoiceOver: one button per song).
- `main.swift`: the borderless non-activating `NSPanel`, app menu, occlusion tracking, placement.
- `About.swift`: the standard About panel. `Log.swift`: `~/Library/Logs/MiniDeck.log`, written on
  its own queue; `Log.flush()` before the process ends.
- `Tooltip.swift` (0.34): `.tip("...")`, tooltips that work while MiniDeck isn't active. Use it, never `.help`
  or AppKit's `toolTip` (`DragAreaView` has its own `help` for the strip). Give `.tip(text, id:)` an id when the
  text can change while hovered (the volume's), or leaving the view won't hide it.
- `Cache.swift` (0.31), in `~/Library/Caches/local.minideck`:
  - `ArtCache`: per album (artist + album), memory plus 600 px JPEGs on disk, LRU-trimmed to 50 MB;
  - `TrackCache`: song list per playlist ID; shown at once, re-asked from Music only when over 5 minutes old or when the
    list is switched on (Refresh reloads only the playlists);
  - `PlaylistCache`: the playlist list, loaded at start and refreshed once per launch (an empty answer, which
    Music gives while its library loads, keeps the cached list).
  - The log shows `art: cache|from Music|online` per new album.

## Traps (all found the hard way)

- **Queue:** AppleScript `play <track>` gives Music a **one-song queue**, even as `tell playlist to play track N` or
  while that playlist is already playing, so "next" goes nowhere. Only `play <playlist>` queues the rest.
  - To start mid-playlist, `cue`:
    1. mutes Music and turns shuffle off;
    2. plays the playlist, waits until it really plays, then sends `next track` until the wanted persistent ID is
       current, waiting for each skip to land (~0.35 s a song; fast `next` loops get ignored);
    3. pauses, seeks and restores shuffle. `restoreSavedVolume` then puts the volume back.
  - **Music starts a song 0.2-0.35 s after `play` returns.** Until then it ignores a pause, may still name the song
    before, and can lose a skip. So the script waits for "playing", and repeats a pause until it works. (Before 0.36,
    resuming a playlist's first song sometimes ended up playing.) Position and shuffle read wrong for up to ~2 s more
    (`StateHold.loaded` keeps the position on screen until then).
  - **Music drops a volume change that comes within ~0.1 s of another one**, without an error (90 ms: 3 of 20 lost).
    So `setVolume` sends only the newest of those waiting and then waits 0.15 s; otherwise a mute during a load made
    Music play at volume 0.
  - It gives up after 25 s and loads only that song (`resume: single`: Next has nothing to play). The 60th song of a
    playlist takes 20-24 s, so one 3 s stall in Music is enough. Music doesn't restore its own queue after a relaunch.
  - **The volume around a cue** (since 0.35): before the script, `cue` saves Music's volume in UserDefaults
    `volumeToRestore`, removed only once `restoreSavedVolume` has checked that it's back (the script leaves it at 1,
    which Music reads back as 0). If MiniDeck quits mid-cue, it pauses Music and sets the volume back with raw Apple
    Events; anything missed is restored (only if Music is still at 1 or lower) when Music next answers. Before 0.35 a
    quit mid-cue left Music at volume 1.
  - While a cue runs (`cueInProgress`), the spinner stays up until it ends, and Next/Previous wait in `afterLoading`
    (Play/Pause in `playIntent`), so they can't land inside the skip loop. The cue always ends paused; the model
    plays when loading ends if `playIntent` still says so: the saved song if it's still waiting (`resumePending`),
    a playlist chosen meanwhile (`chosenPlaylist`), or else what Music has.
  - No status answer at launch means unknown, not idle: no cue then (it could cut off playing music). The saved song
    stays on screen until Play, or until Music plays something.
  - `with timeout` applies per command and `try` swallows a timeout, so in `CueScript` every `try` rethrows -1712.
    A stuck Music still runs the last command it got once it's free, so giving up there left it playing some song.
    The cue starts over instead (`patiently`), and this second try waits for Music as long as it takes.
  - **A script waiting for Music when it's force-quit gets -609**, and any further command starts Music again. So every
    `try` rethrows that too, and `execute` waits 0.5 s: a dead Music still counts as running for 10-20 ms.
- **macOS can say Music isn't running although it is:** `NSRunningApplication.runningApplications(withBundleIdentifier:)`
  was empty in 6 of 8 quits by Apple Event (`osascript`; the Dock's Quit sends one too), while
  `NSWorkspace.shared.runningApplications` was right each time. `isMusicRunning`, `quitMusicIfWanted` and `showMusic`
  still use the first one, so a quit can leave Music open, or nearly silent if a song was loading (see `BUGS.md`).
- **AppleScript reserved words** in Music's dictionary: `st`, `before`. Prefix script variables with `md`. When
  changing a script, check it with `osacompile`. (The cue script's error paths don't put the volume back:
  `restoreSavedVolume` does that after it.)
- **Startup:** Music sends Paused/Stopped notifications while launching. `apply()` ignores notifications while
  `loadingText` is set, or the UI flashes "Not playing".
- **Starting a song:** Music announces "paused" just before "playing", and a slow status answer can still say "paused"
  after that. So `StateHold` shows the pressed state for 1.5 s, and Music is asked again when that ends if it said
  otherwise. Don't hold back "stopped" while a song is on screen: the song list, the saved place and a quitting Music
  rely on it. (Tried: the list stayed on the old playlist's songs, because `current playlist` fails until the new one
  really starts.)
- **Popovers must not change size while open**: resizing one while typing crashed AppKit (`NSPopoverFrame
  setFrameSize` during a constraints pass). The playlist picker has a fixed size.
- **Music stops answering while it shows a message** (on the Pro: a warning when asked to play at volume 0).
  Every script that waits for an answer has a `with timeout`; a -1712 timeout sets `musicBlocked`, and the player shows
  a "Music is showing a message" button that brings Music forward. Only a status answer, or Music quitting, clears it:
  other scripts can end without an error while Music is stuck. `ensureAudible()` raises a 0 volume before any play;
  `cue` skips at volume 1, not 0. To simulate an unresponsive Music: `kill -STOP $(pgrep -x Music)`, then `kill -CONT`.
  - Music shows that warning on its own whenever it *starts* at volume 0, whatever the volume is by then. Until it's
    dismissed, Music does answer, but it plays on, ignores a pause and refuses to quit. Not handled.
- **SF Symbols that don't exist render as nothing**, with no error: `circle.grid.2x3.fill` (the planned grip) is
  missing on macOS 27. Check with `NSImage(systemSymbolName:accessibilityDescription:) != nil` in `swift -e`.
- **Non-activating panel**: to type into a popover, call `NSApp.activate` and make the field first responder.
  AppKit tooltips (SwiftUI `.help`) show only while the app is active, so they never appeared on the player: use
  `.tip("...")` from `Tooltip.swift` (a borderless panel shown after a 0.7 s hover, hidden on click, scroll or key).
- **Unsigned builds on a company-managed Mac:** a browser-downloaded copy can freeze at launch (main thread stuck at
  `_dyld_start`, no log line, no crash report) because endpoint security holds new unsigned binaries. Removing the
  quarantine flag afterwards didn't help, but a copy fetched with `curl` (no quarantine) ran. Hence the terminal
  install in the README. Real fix: Developer ID signing plus notarization (not done; needs a paid account).

## Testing the UI without a person

- Find the window: CGWindowList, owner `MiniDeck`. The player is about 360×140 pt; popovers are separate windows.
- Capture one window with `screencapture -x -o -l <windowID>`. Glass windows look flat grey that way; for README
  shots, capture the screen region (`screencapture -R`) and use a window capture's alpha as a mask.
  - A region capture shows whatever is behind the glass (on the Air, often the user's mail), so README shots are
    window captures in dark mode (matching `docs/screenshot.png`). A per-app `AppleInterfaceStyle Dark` default
    did nothing; toggle the system briefly instead and put it back:
    `tell application "System Events" to tell appearance preferences to set dark mode to true|false`.
  - `docs/strip.png` (2026-11-29): `screencapture -x -l <id>` (with shadow) right after a mode switch, during the
    marquee's 2 s hold.
- Mode switch without clicking: `click menu item "Controls Only / Full Player" of menu 1 of menu bar item
  "MiniDeck" of menu bar 1` of process "MiniDeck". Saved spots: `defaults read local.minideck` (`*TopLeft`).
- Synthetic clicks and typing with CGEvent work when posted to `.cgSessionEventTap` (on 2026-12-09
  `.cghidEventTap` didn't move the pointer). With "Always on top" off, the terminal can cover the player and eat
  the clicks: `open /Applications/MiniDeck.app` (Dock reopen) brings it forward first. Check that MiniDeck is the
  front app before typing, so keystrokes can't land in another app. Universal Control, or the user, can take the
  mouse away: check `CGEvent(source: nil)!.location` if a hover doesn't show.
- Opening the About panel via System Events: `click menu item "About MiniDeck" of menu 1 of menu bar item "MiniDeck"
  of menu bar 1` of process "MiniDeck".
- Most behaviour is visible in `~/Library/Logs/MiniDeck.log` (past 1 MB it moves to `MiniDeck.log.1`): notifications,
  `resume: queue|single|failed`, `play from list: ...`. The `status raw:` line comes at most once a minute, so for the
  state right now ask Music.
- Tests against the real Music:
  - one at a time: two runs drive the same two apps, and then neither result counts;
  - with every `kill -STOP`, start a background `kill -CONT` that runs by itself, in case the test dies;
  - wait 1.5 s after setting Music's volume or shuffle before quitting it, or it may not save them. Never quit it at
    volume 0 (see the warning above).

## Ideas not done yet

- **Parked by the user (2026-11-29): menu bar support.** Their menu bar is crowded and notched Macs hide overflowing
  items. Options were a real `NSStatusItem` with inline buttons, or the strip placed inside the menu bar itself
  (override `constrainFrameRect`, status-bar window level; risks the notch and covering menu items).
- Not yet checked by hand: Spaces and full-screen behaviour (needs a person to switch Spaces), and the strip moving
  between screens with different menu bar heights (needs a second display).
- **Resume for songs outside a playlist:** a song played from an Apple Music station or "Up Next" is saved with
  `playlist = ""` and may not be in the library, so `cue` can't find it and logs `resume: failed`. Handle it more
  gracefully (e.g. show "Couldn't resume" and stay on the saved song, or skip the resume).
- Polling while playing could go from every 5 s to 10 s (notifications already catch song changes). It's a small gain.
- An online cover that's wrong gets cached; maybe a "Refresh artwork" in the right-click menu.
- Repeat button, media keys / shortcuts, album art in the song list, a shorter startup spinner
  (with Music closed: ~4 s until the cue starts, then ~0.35 s a song), Developer ID signing and notarization, a
  Homebrew cask.
