<p align="center">
  <img src="docs/icon.png" width="128" alt="MiniDeck icon">
</p>

<h1 align="center">MiniDeck</h1>

<p align="center">
  A tiny, playlist-focused mini player for Apple Music on macOS.<br>
  Native Swift + SwiftUI · No Electron · No API keys · Talks to Music.app directly.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="420" alt="MiniDeck playing Take Me Away by FM Attack, with the playlist picker open and a fuzzy search for 'sw' highlighting the matched letters">
</p>

---

## Why

Apple Music's own MiniPlayer hides its controls until you hover, and there's no quick way to switch playlists from it.
Third-party clients like Cider or Sidra rebuild the whole app; I just wanted a small, glanceable deck that:

- **always shows** previous / play / next — no hover, no hunting;
- lets me **pick a playlist** from the player itself;
- floats on top, looks at home on modern macOS, and stays out of the way.

MiniDeck doesn't stream anything itself. It's a remote control for the Music app you already have, so your library,
Apple Music subscription, AirPlay, EQ and lossless settings all keep working exactly as before.

## Features

**Player**
- Always-on transport controls: previous, play/pause, next
- Album art (from Music, with an online fallback when Music has none), title, artist and album
- Live progress bar — drag it to seek
- Shuffle toggle that reflects Music's real state
- **Volume for Music only** (not the Mac's): click the speaker for a slider, scroll over it to adjust, Option-click to mute
- "Playing from" line showing the current playlist

**Playlists**
- Playlist picker with fuzzy search: type a few letters ("dmh" finds "Deep/Minimal House"), arrows to move, Return to play; a checkmark marks the one that's playing
- Optional **song list** under the player that follows along and jumps to the current song; double-click to play any song

**Controls only**

<img src="docs/strip.png" width="386" alt="MiniDeck as a slim strip: grip, previous, pause, next, 'Space Love — Silenx', volume and the playlist button">

- A slim strip just as tall as your menu bar: previous / play / next, the song, volume and the playlist picker
- Drop it anywhere: drag it by the `⋮` grip or the title
- A title too long to fit scrolls slowly while music plays, and pauses while your pointer is over it (with *Reduce motion* on it just truncates)
- Switch with the button next to the pin, the right-click menu or ⇧⌘M; double-click the strip's title to go back
- The strip and the full player each remember their own spot

**Window**
- Borderless panel that stays on the Space you opened it on and keeps out of full-screen apps, with a **pin button** to keep it always on top (or not)
- **Liquid Glass** background on macOS 26 (clear or frosted), or the classic dark blur — one-click toggle next to the pin
- Built-in close / minimize buttons, Dock icon, ⌘Q
- Remembers its position
- Hover any button for a tooltip saying what it does
- Works with **VoiceOver**: every button is named, the song position and volume can be adjusted, and songs and playlists can be played from the list

**Lifecycle**
- Starts Music **hidden in the background** — you never have to see the big window
- Optionally quits Music when you quit MiniDeck
- **Resumes where you left off**: the last playlist, song and position are restored, paused, with the rest of the playlist still queued
- Loading indicator while Music wakes up instead of a confusing "Not playing"; pressing play meanwhile plays as soon as it's ready
- **About MiniDeck** (app menu or right-click) shows the version

**Light on resources**: Music announces song changes itself, so MiniDeck only checks in every few seconds and stops redrawing when it is out of sight. Album art, each playlist's songs and the playlist list are cached (in `~/Library/Caches/local.minideck`, art capped at 50 MB), so things you've seen before show up instantly without asking Music or the internet again.

Everything else lives in the right-click menu.

## Requirements

- macOS 14 Sonoma or later (Liquid Glass needs macOS 26)
- Apple's Music app
- To build: Xcode **or** just the Command Line Tools (`xcode-select --install`)

## Download

Grab the latest **MiniDeck-x.y.zip** from [Releases](https://github.com/eftalor/MiniDeck/releases/latest), unzip it,
drag **MiniDeck.app** into Applications and open it. It isn't notarized, so the first time use right-click → **Open**
(or *System Settings → Privacy & Security → Open Anyway*).

**Terminal install (advanced users).** Installs or updates to the latest release in one go. A download made
with `curl` isn't marked as coming from the internet, so there's no Gatekeeper prompt. That also helps on
company-managed Macs, where security software can stop a browser-downloaded copy from ever starting:

```sh
pkill -x MiniDeck; cd /tmp && rm -rf minideck && mkdir minideck && cd minideck \
  && curl -fsSLO https://github.com/eftalor/MiniDeck/releases/latest/download/MiniDeck.zip \
  && ditto -x -k MiniDeck.zip . && rm -rf /Applications/MiniDeck.app \
  && ditto MiniDeck.app /Applications/MiniDeck.app && open /Applications/MiniDeck.app
```

## Build & install

```sh
git clone https://github.com/eftalor/MiniDeck.git
cd MiniDeck
./build.sh --install     # universal app (Apple Silicon + Intel) into ~/Applications
```

`build.sh` without `--install` leaves `MiniDeck.app` and `dist/MiniDeck.zip` in the project folder.

On first launch macOS asks whether MiniDeck may control **Music** — allow it.
If you said no by accident: *System Settings → Privacy & Security → Automation → MiniDeck → Music*.

The app is ad-hoc signed, not notarized. If you copy the zip to another Mac, right-click → **Open** the first time.

### Releasing

The version lives in `VERSION`. GitHub Actions builds every push to `main` that changes code, on macOS 26 with
Xcode 26; a version tag also publishes a release. To publish a new version (updates `VERSION`, tags, pushes, then
follows the build):

```sh
./release.sh X.Y "What changed"
```

The tag message becomes the release notes. Each release gets `MiniDeck-x.y.zip` plus a plain `MiniDeck.zip`
(used by the terminal install's "latest" link). A failed build is retried once automatically.

## How it works

| Piece | What it does |
|---|---|
| `MusicBridge.swift` | Talks to Music.app: compiled AppleScript on a serial queue for queries, raw Apple Events for the transport buttons so they never wait behind a slow query |
| `PlayerModel.swift` | State, polling, Music's `playerInfo` notifications for instant track changes, resume, volume, artwork fallback |
| `PlayerView.swift` | The SwiftUI player and controls-only strip, glass background, playlist picker |
| `UIState.swift` | Small state that changes often: volume, hover, the playlist picker |
| `Marquee.swift` | The strip's scrolling title and drag areas |
| `TrackListView.swift` | The optional song list |
| `main.swift` | The floating borderless panel, app menu and lifecycle |
| `Cache.swift` | Caches for album art (per album, memory + disk), song lists and the playlist list |
| `About.swift` | The About window |
| `Tooltip.swift` | Tooltips that show even while MiniDeck isn't the active app |
| `Log.swift` | The debug log |
| `Sources/MiniDeckCore` | Logic without UI: fuzzy search, reading Music's answers, the script that loads a song, window placement. Checked with `swift run core-checks` |
| `icon/make-icon.swift` | Draws the app icon (`swift icon/make-icon.swift`) |

A debug log is written to `~/Library/Logs/MiniDeck.log`.

### Known limits

- **AutoPlay and AutoMix** aren't exposed to scripting by Music, so MiniDeck can't show or toggle them.
- Album-art fallback uses the public iTunes Search API. It's sent the artist, the album (or the song's title if there's
  no album) and your Mac's region.
- Starting in the middle of a playlist (resume, or double-clicking a song) takes about a third of a second for each song
  before it: Music's scripting can only queue a playlist from its start, so MiniDeck starts it muted and skips ahead.
  If that takes more than 25 seconds, which can happen from about 60 songs in, only that song is loaded, and next has
  nothing to play.

## Roadmap

Ideas, not promises:

- Repeat button
- Keyboard shortcuts / media keys
- Album art in the song list

## Credits

Vibe-coded with [Claude Code](https://claude.com/claude-code).

## License

[MIT](LICENSE)
