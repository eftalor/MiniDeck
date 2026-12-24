import AppKit
import Combine
import MiniDeckCore

/// Everything runs on the main thread: MusicBridge and the caches call back there.
@MainActor final class PlayerModel: ObservableObject {
    @Published var info = TrackInfo()
    @Published var artwork: NSImage?
    /// The playlist picker and its list (refreshed from Music once per launch). Kept out of this
    /// object so hovering and typing in the picker don't rebuild the whole player.
    let picker = PlaylistPicker(playlists: PlaylistCache.load())
    private var playlistsFresh = false
    private var playlistsLoading = false
    /// After an empty answer, polls ask again only from this time on (a library with no
    /// playlists at all always answers empty).
    private var playlistsRetryAt = Date.distantPast
    @Published var running = false
    @Published var errorText = ""
    /// The pointer is over the close and minimize buttons (only those buttons watch it).
    let windowButtonsHover = Observed(false)
    /// Non-nil while starting Music or restoring the last song; the view shows a spinner.
    @Published var loadingText: String? {
        didSet {
            // Ready: play if that's what was asked for (and not paused meanwhile).
            guard loadingText == nil, oldValue != nil else { return }
            if playIntent.finish() {
                ensureAudible()
                bridge.play()
                // The poll that follows may still find Music paused.
                info.state = .playing; positionStamp = Date()
                holdStateUntil = Date().addingTimeInterval(1.5)
            }
            let waiting = afterLoading
            afterLoading = []
            waiting.forEach { $0() }
        }
    }
    private var playIntent = PlayIntent()
    /// Show the spinner. `thenPlay`: play once loading ends, unless Pause is pressed first.
    private func startLoading(_ text: String, thenPlay: Bool) {
        playIntent.begin(thenPlay: thenPlay, alreadyLoading: loadingText != nil)
        loadingText = text
    }
    /// Next/previous pressed while loading, run once it's done. During a resume they'd land in
    /// the middle of its skip loop.
    private var afterLoading: [() -> Void] = []

    /// Song list below the player.
    @Published var showQueue = UserDefaults.standard.bool(forKey: "showQueue") {
        didSet {
            UserDefaults.standard.set(showQueue, forKey: "showQueue")
            if showQueue { loadTracks(force: true) }
            onLayoutChange?()
        }
    }
    @Published var tracks: [QueueTrack] = []
    private var tracksFor = ""          // playlist ID the list was loaded for
    /// Called when the window should resize to fit (list shown or hidden).
    var onLayoutChange: (() -> Void)?

    var currentTrackIndex: Int? {
        info.trackID.isEmpty ? nil : tracks.firstIndex { $0.trackID == info.trackID }
    }
    /// Liquid Glass window background, remembered between launches.
    @Published var glass = UserDefaults.standard.bool(forKey: "glass") {
        didSet {
            UserDefaults.standard.set(glass, forKey: "glass")
            // The window shadow follows the background's shape; redraw it.
            DispatchQueue.main.async { NSApp.windows.forEach { $0.invalidateShadow() } }
        }
    }
    /// Keep the player above other windows (remembered between launches).
    @Published var floating = UserDefaults.standard.object(forKey: "floating") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(floating, forKey: "floating")
            onFloatingChange?(floating)
        }
    }
    var onFloatingChange: ((Bool) -> Void)?

    /// Controls-only strip instead of the full player (remembered between launches).
    @Published var compact = UserDefaults.standard.bool(forKey: "compact") {
        didSet {
            guard compact != oldValue else { return }
            UserDefaults.standard.set(compact, forKey: "compact")
            // Popovers anchored to a view that's about to vanish: close them first.
            vol.showPopover = false
            picker.isOpen = false
            onCompactChange?()
        }
    }
    var onCompactChange: (() -> Void)?
    /// The strip is as tall as the menu bar on its screen; set by the window.
    @Published var stripHeight: CGFloat = 24

    // MARK: - Volume (Music's own, not the Mac's)
    /// Watched only by the volume button, so scrolling or dragging the slider doesn't rebuild the player.
    let vol = VolumeState()
    var volume: Double {
        get { vol.level }
        set { vol.level = newValue }
    }
    /// Music's volume has been read at least once; until then `volume` is only a default.
    private var volumeKnown = false
    private var volumeHoldUntil = Date.distantPast
    private var volumeSendScheduled = false
    private var volumeBeforeMute: Double = 50

    /// Ask Music for its status. Every answer carries the volume, also while loading.
    private func readStatus(_ done: @escaping @MainActor (TrackInfo?) -> Void) {
        bridge.status { [weak self] st in
            if let self, let st, st.volume >= 0 {
                self.volumeKnown = true
                if Date() >= self.volumeHoldUntil, Double(st.volume) != self.volume { self.volume = Double(st.volume) }
            }
            done(st)
        }
    }

    /// Scroll and VoiceOver steps. Relative to the real volume, so not before it's been read.
    func changeVolume(by d: Double) {
        guard volumeKnown else { return }
        setVolume(volume + d)
    }

    /// Change Music's volume; slider drags and scrolls are sent at most ~12 times a second.
    func setVolume(_ v: Double) {
        volume = max(0, min(100, v.rounded()))
        volumeHoldUntil = Date().addingTimeInterval(2)   // don't let a poll undo the change
        guard !volumeSendScheduled, running else { return }
        volumeSendScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            self.volumeSendScheduled = false
            self.bridge.setVolume(Int(self.volume))
        }
    }
    /// Music may stop and show a warning when asked to play at volume 0, and while that
    /// warning is up it answers nothing. So before playing, bring a muted Music back up.
    /// Returns true when it queued a volume change (or check). It's queued ahead of the play.
    @discardableResult
    func ensureAudible() -> Bool {
        let v = volumeBeforeMute >= 1 ? volumeBeforeMute : 50
        switch VolumeBeforePlay(level: volume, known: volumeKnown) {
        case .fine: return false
        case .unknown: bridge.raiseVolumeIfMuted(to: Int(v)); return true
        case .raise: break
        }
        Log.write("volume was 0; setting it to \(Int(v)) before playing")
        volume = v
        volumeHoldUntil = Date().addingTimeInterval(2)
        bridge.setVolume(Int(v))
        return true
    }

    // MARK: - Music not answering (usually: it's showing a message)
    @Published var musicBlocked = false
    func showMusic() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: MusicBridge.bundleID).first
        else { return }
        app.unhide()
        app.activate()
    }

    // MARK: - Not allowed to control Music (Privacy & Security > Automation)
    /// macOS refused MiniDeck's Apple Events to Music. The app is signed ad hoc, so an update can
    /// lose the permission.
    @Published var automationDenied = false
    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        else { return }
        NSWorkspace.shared.open(url)
    }

    func toggleMute() {
        if volume > 0 { volumeBeforeMute = volume; setVolume(0) }
        else { setVolume(volumeBeforeMute > 0 ? volumeBeforeMute : 50) }
    }
    /// Clear (most see-through) or regular (frosted) glass.
    @Published var glassClear = UserDefaults.standard.object(forKey: "glassClear") as? Bool ?? true {
        didSet { UserDefaults.standard.set(glassClear, forKey: "glassClear") }
    }
    /// When `info.position` was last read, so the bar can move smoothly between polls.
    @Published var positionStamp = Date()
    /// Set while the user drags the progress bar (0...1). Only the progress bar watches it.
    let progressDrag = Observed<Double?>(nil)

    /// Position now, counting time played since the last poll.
    func livePosition(at now: Date) -> Double {
        var p = info.position
        if info.isPlaying { p += now.timeIntervalSince(positionStamp) }
        return info.duration > 0 ? min(p, info.duration) : p
    }

    private let bridge = MusicBridge()
    private var timer: Timer?
    private var artTrackID = ""
    private var polling = false
    /// After a play/pause press, ignore polled play state until this time.
    private var holdStateUntil = Date.distantPast

    // MARK: - Polling budget
    // Music announces track and play/pause changes itself, and the progress bar
    // is computed locally, so asking Music for its status is only a safety net.
    /// True while the window is on screen (not minimized, hidden or covered).
    @Published var windowVisible = true {
        didSet { if windowVisible && !oldValue { pollSoon() } }
    }
    private var nextPollAt = Date.distantPast
    private var pollInterval: TimeInterval {
        if loadingText != nil { return 1 }
        if info.isPlaying { return windowVisible ? 5 : 15 }
        return 15
    }
    /// Check Music's status within about a second (after a button press, say).
    func pollSoon(in seconds: TimeInterval = 0.8) {
        nextPollAt = min(nextPollAt, Date().addingTimeInterval(seconds))
    }
    private func tick() {
        // Cheap local check; also keeps "Music isn't running" up to date.
        let isUp = bridge.isMusicRunning
        if isUp != running || Date() >= nextPollAt { poll() }
    }

    /// Start Music hidden in the background when MiniDeck opens.
    @Published var autoStartMusic = UserDefaults.standard.object(forKey: "autoStartMusic") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoStartMusic, forKey: "autoStartMusic") }
    }
    private var launching = false

    /// Quit Music (and so stop playback) when MiniDeck quits.
    @Published var quitMusicOnExit = UserDefaults.standard.object(forKey: "quitMusicOnExit") as? Bool ?? true {
        didSet { UserDefaults.standard.set(quitMusicOnExit, forKey: "quitMusicOnExit") }
    }

    // MARK: - Resume where you left off

    private var resumePending = UserDefaults.standard.dictionary(forKey: "resume") != nil
    private var lastResumeSave = Date.distantPast
    /// True while `bridge.cue` runs (Music muted, skipping through the playlist).
    private(set) var cueInProgress = false

    /// Start a cue; `cueInProgress` stays on until it's done.
    private func cue(trackID: String, playlistID: String, position: Double,
                     done: @escaping @MainActor (String) -> Void) {
        cueInProgress = true
        bridge.cue(trackID: trackID, playlistID: playlistID, position: position) { [weak self] r in
            self?.cueInProgress = false
            if r == "failed" { self?.playIntent.cancel(); self?.info.state = .paused }
            done(r)
        }
    }

    /// At quit: a cue that's still running has Music turned down to 1; put it back now.
    func finishCueBeforeQuit() {
        guard cueInProgress else { return }
        bridge.restoreVolumeBeforeQuit()
    }

    /// Remember the playlist, song and position (also saved every 10 s while playing,
    /// in case MiniDeck doesn't quit cleanly).
    func saveResumePoint() {
        guard running, !info.trackID.isEmpty, info.state != .stopped, !resumePending else { return }
        lastResumeSave = Date()
        UserDefaults.standard.set(["track": info.trackID, "playlist": info.playlistID,
                                   "playlistName": info.playlist,
                                   "position": livePosition(at: Date()), "duration": info.duration,
                                   "name": info.name, "artist": info.artist, "album": info.album],
                                  forKey: "resume")
    }

    /// Load the saved song paused (or playing, if `thenPlay`). Used once per launch.
    func resume(thenPlay: Bool, completion: (() -> Void)? = nil) {
        guard resumePending, let r = UserDefaults.standard.dictionary(forKey: "resume"),
              let track = r["track"] as? String else {
            // (A playlist was chosen meanwhile, say.) Don't leave the resume spinner up.
            resumePending = false; loadingText = nil; completion?(); return
        }
        resumePending = false
        startLoading("Picking up where you left off…", thenPlay: thenPlay)
        Log.write("resuming \(r["name"] ?? "") at \(Int(r["position"] as? Double ?? 0)) s")
        cue(trackID: track, playlistID: r["playlist"] as? String ?? "",
            position: r["position"] as? Double ?? 0) { [weak self] result in
            Log.write("resume: \(result)")
            self?.loadingText = nil
            self?.poll()
            completion?()
        }
    }

    /// At launch: resume unless Music is actually playing something, so it never
    /// interrupts. (Music often reopens with its own last song paused; that counts as idle.)
    private func resumeIfIdle() {
        guard resumePending, bridge.isMusicRunning else { loadingText = nil; return }
        readStatus { [weak self] st in
            guard let self else { return }
            if let st, st.isPlaying {
                Log.write("Music is already playing; not resuming")
                self.resumePending = false
                self.loadingText = nil
                return
            }
            // Music usually reopens with its own last song paused, queue intact. Re-playing
            // the song ourselves would lose that queue (next does nothing, previous only
            // restarts the song), so if it's the same song just move to the saved spot.
            if let st, let r = UserDefaults.standard.dictionary(forKey: "resume"),
               let saved = r["track"] as? String, st.trackID == saved {
                self.resumePending = false
                let pos = r["position"] as? Double ?? 0
                Log.write("Music restored the same song; seeking to \(Int(pos)) s")
                if abs(st.position - pos) > 2 { self.bridge.seek(to: pos) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.loadingText = nil
                    self.poll()
                }
                return
            }
            Log.write("Music has a different song (\(st?.trackID ?? "none")); cueing the saved one")
            self.resume(thenPlay: false)
        }
    }

    /// Show the saved song straight away, before Music is ready.
    private func showSavedSong() {
        guard let r = UserDefaults.standard.dictionary(forKey: "resume") else { return }
        var t = TrackInfo()
        t.state = .paused
        t.trackID = r["track"] as? String ?? ""
        t.playlistID = r["playlist"] as? String ?? ""
        t.playlist = r["playlistName"] as? String ?? ""
        t.name = r["name"] as? String ?? ""
        t.artist = r["artist"] as? String ?? ""
        t.album = r["album"] as? String ?? ""
        t.position = r["position"] as? Double ?? 0
        t.duration = r["duration"] as? Double ?? 0
        info = t
        artTrackID = artKey(t)
        // Music isn't up yet: use the cached picture, else the catalog art.
        if let cached = ArtCache.image(for: artTrackID) { artwork = cached } else { fetchOnlineArtwork(for: t) }
        if showQueue { loadTracks() }
    }

    func quitMusicIfWanted() {
        guard quitMusicOnExit else { return }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: MusicBridge.bundleID)
        if !apps.isEmpty { Log.write("quitting Music") }
        apps.forEach { $0.terminate() }   // a normal quit, as if you chose Music > Quit
    }

    /// Run `action` once Music is running, starting Music hidden first if needed.
    /// (A plain AppleScript command would start Music with its window in front.)
    /// `thenPlay`: the action is a Play press, which Pause can still take back while Music starts.
    func withMusic(thenPlay: Bool = false, _ action: @escaping () -> Void) {
        if bridge.isMusicRunning, !launching { action(); return }
        launchMusicHidden(thenPlay: thenPlay, then: action)
    }

    /// Actions waiting for Music to answer; all run, in order, once it does.
    private var afterLaunch: [() -> Void] = []

    func launchMusicHidden(thenPlay: Bool = false, then action: (() -> Void)? = nil) {
        if let action { afterLaunch.append(action) }
        guard !launching else { return }   // already starting: the action runs when it's up
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicBridge.bundleID) else {
            afterLaunch = []
            return
        }
        launching = true
        Log.write("starting Music hidden")
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false
        c.hides = true
        c.addsToRecentItems = false
        if loadingText == nil { startLoading("Starting Music…", thenPlay: thenPlay) }
        NSWorkspace.shared.openApplication(at: url, configuration: c) { [weak self] _, error in
            let model = self   // a constant, so the main-thread closure can capture it
            DispatchQueue.main.async {
                if let error { Log.write("couldn't start Music: \(error)") }
                model?.waitUntilMusicAnswers(tries: 30) {
                    guard let self = model else { return }
                    self.launching = false
                    self.bridge.restoreVolumeIfNeeded()
                    // Before the spinner goes: a resume among these takes over the loading (and its intent).
                    let waiting = self.afterLaunch
                    self.afterLaunch = []
                    waiting.forEach { $0() }
                    if self.loadingText == "Starting Music…" { self.loadingText = nil }
                    self.poll()
                }
            }
        }
    }

    /// Ask Music for its status until it replies (it can't answer while still starting).
    private func waitUntilMusicAnswers(tries: Int, then done: @escaping () -> Void) {
        readStatus { [weak self] st in
            if st != nil || tries <= 0 {
                Log.write(st != nil ? "Music is ready" : "Music didn't answer in time")
                done(); return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.waitUntilMusicAnswers(tries: tries - 1, then: done)
            }
        }
    }

    func start() {
        ArtCache.pruneSoon()
        bridge.setCallbacks(responsive: { [weak self] ok in
            guard let self else { return }
            self.setIfChanged(\.musicBlocked, !ok)
            if ok { self.setIfChanged(\.errorText, ""); self.pollSoon(); self.bridge.restoreVolumeIfNeeded() }
        }, automationDenied: { [weak self] in
            guard let self, !self.automationDenied else { return }
            Log.write("not allowed to control Music (Privacy & Security > Automation)")
            self.automationDenied = true
        })
        if resumePending {
            showSavedSong()
            loadingText = "Picking up where you left off…"
        }
        // Never leave the spinner up if Music doesn't respond. A cue is left alone: a cold start
        // can take ~14 s before it even begins, and it clears the spinner itself when it ends
        // (its script gives up 10 s after Music stops answering). Clearing it early would show the
        // songs it skips through and let the buttons act in the middle of it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, self.loadingText != nil else { return }
            if self.cueInProgress { Log.write("still resuming after 25 s"); return }
            Log.write("gave up waiting for Music")
            self.loadingText = nil
            self.poll()
        }
        if autoStartMusic, !bridge.isMusicRunning {
            launchMusicHidden(then: { [weak self] in self?.resumeIfIdle() })
        } else if bridge.isMusicRunning {
            resumeIfIdle()
        } else {
            loadingText = nil   // Music stays closed until you press play
        }
        poll()
        // The timer and the observer below are on the main run loop / queue.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.5   // let macOS batch the wake-ups
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Music.app announces play/pause/track changes; refresh right away on those.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main
        ) { [weak self] note in
            let info = PlayerInfo(note.userInfo ?? [:])
            MainActor.assumeIsolated {
                self?.apply(info)
                self?.poll()
            }
        }
    }

    /// Music.app's own broadcast carries the track details, so the display
    /// updates even when AppleScript is slow or failing.
    /// The fields MiniDeck uses from Music's `com.apple.Music.playerInfo` notification.
    private struct PlayerInfo: Sendable {
        var state, name, artist, album: String?
        var duration: Double?   // seconds
        init(_ u: [AnyHashable: Any]) {
            state = u["Player State"] as? String
            name = u["Name"] as? String
            artist = u["Artist"] as? String
            album = u["Album"] as? String
            if let ms = u["Total Time"] as? Double { duration = ms / 1000 }
            else if let ms = u["Total Time"] as? Int { duration = Double(ms) / 1000 }
        }
    }

    private func apply(_ u: PlayerInfo) {
        // While starting or resuming, Music announces in-between states (a "stopped" as it
        // opens, then the muted play/pause of the resume). Keep the saved song on screen;
        // the status check after the resume shows the real state.
        if loadingText != nil {
            Log.write("notification ignored while starting: \(u.state ?? "") \(u.name ?? "")")
            return
        }
        var new = info
        if let st = u.state { new.state = PlayerState(music: st) }
        if new.state == .stopped { new = TrackInfo(); new.shuffle = info.shuffle }
        else {
            if let v = u.name, v != new.name { new.name = v; new.position = 0 }
            if let v = u.artist { new.artist = v }
            if let v = u.album { new.album = v }
            if let d = u.duration { new.duration = d }
        }
        Log.write("notification: \(new.state) \(new.name)")
        update(with: new)
    }

    /// Artwork is per album (artist + album), so songs from one album share it, and the cache
    /// is keyed the same way. Music's IDs aren't used: the broadcast doesn't share them in the same form.
    private func artKey(_ t: TrackInfo) -> String {
        ArtCache.key(artist: t.artist, album: t.album, name: t.name)
    }

    private func update(with new: TrackInfo) {
        var merged = new
        if Date() < holdStateUntil, merged.trackID == info.trackID {
            merged.state = info.state; merged.position = info.position
        }
        if info != merged { info = merged; positionStamp = Date() }
        if showQueue, merged.playlistID != tracksFor { loadTracks() }
        let key = artKey(merged)
        guard key != artTrackID else { return }
        artTrackID = key
        if let cached = ArtCache.image(for: key) { artwork = cached; Log.write("art: cache"); return }   // no request at all
        artwork = nil
        guard !key.isEmpty else { return }
        bridge.artwork { [weak self] data in
            guard let self, self.artTrackID == key else { return }
            if let data, let img = NSImage(data: data) {
                self.artwork = img; ArtCache.store(data, image: img, for: key); Log.write("art: from Music")
            } else { self.fetchOnlineArtwork(for: merged) }
        }
    }

    /// Assign only when the value changes: any assignment to a @Published property (even of the
    /// same value) rebuilds every view watching the model.
    func setIfChanged<T: Equatable>(_ property: ReferenceWritableKeyPath<PlayerModel, T>, _ value: T) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    func poll() {
        nextPollAt = Date().addingTimeInterval(pollInterval)
        let isUp = bridge.isMusicRunning
        // Music (re)appeared: if a resume was cut short last time, it kept the volume at 1.
        // (While MiniDeck starts Music itself, that's done once Music answers.)
        if isUp, !running, !launching { bridge.restoreVolumeIfNeeded() }
        setIfChanged(\.running, isUp)
        guard running else {
            // Keep showing the saved song while it's waiting to be resumed.
            if !resumePending, loadingText == nil, info != TrackInfo() {
                info = TrackInfo(); artwork = nil; artTrackID = ""
            }
            return
        }
        if !playlistsFresh, Date() >= playlistsRetryAt { refreshPlaylists() }
        guard !polling else { return }
        polling = true
        readStatus { [weak self] new in
            guard let self else { return }
            self.polling = false
            guard let new else {
                // Music quit while the status was waiting in the queue: not an error.
                if !self.bridge.isMusicRunning { self.setIfChanged(\.running, false); return }
                self.setIfChanged(\.errorText, self.automationDenied
                    ? "MiniDeck isn't allowed to control Music (Privacy & Security > Automation)"
                    : self.musicBlocked
                    ? "Music isn't answering. It may be showing a message: click to show Music"
                    : "Can't read Music's status (see ~/Library/Logs/MiniDeck.log)")
                return
            }
            self.setIfChanged(\.automationDenied, false)
            self.setIfChanged(\.errorText, "")
            // While starting or resuming, Music's half-ready state would flash "Not playing".
            guard self.loadingText == nil else { return }
            self.update(with: new)
            self.nextPollAt = Date().addingTimeInterval(self.pollInterval)
            if new.isPlaying, Date().timeIntervalSince(self.lastResumeSave) > 10 { self.saveResumePoint() }
        }
    }

    /// Albums the online lookup found nothing for (this launch only).
    private var noOnlineArt = Set<String>()

    /// Apple Music streaming tracks often have no artwork in AppleScript,
    /// so look the album up in Apple's public iTunes Search API instead.
    private func fetchOnlineArtwork(for t: TrackInfo) {
        guard !t.artist.isEmpty, !noOnlineArt.contains(artKey(t)) else { return }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        let useAlbum = !t.album.isEmpty
        c.queryItems = [
            .init(name: "term", value: "\(t.artist) \(useAlbum ? t.album : t.name)"),
            .init(name: "entity", value: useAlbum ? "album" : "song"),
            .init(name: "limit", value: "1"),
            .init(name: "country", value: Locale.current.region?.identifier ?? "US"),
        ]
        guard let url = c.url else { return }
        let id = artKey(t)
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            let model = self   // a constant, so the closures below can capture it
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                Log.write("online artwork: lookup failed (HTTP \(status)) \(error.map { "\($0)" } ?? "")")
                return
            }
            guard let first = (obj["results"] as? [[String: Any]])?.first,
                  let small = first["artworkUrl100"] as? String,
                  let big = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
            else {
                // A real "no match": don't ask again for this album until MiniDeck restarts.
                Log.write("online artwork: no match for \(t.artist) / \(t.album)")
                DispatchQueue.main.async { model?.noOnlineArt.insert(id) }
                return
            }
            URLSession.shared.dataTask(with: big) { d, r, _ in
                guard (r as? HTTPURLResponse)?.statusCode == 200, let d, !d.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let img = NSImage(data: d) else { return }
                    ArtCache.store(d, image: img, for: id)
                    Log.write("art: online")
                    if model?.artTrackID == id { model?.artwork = img }
                }
            }.resume()
        }.resume()
    }

    /// Show the playlist's songs: from the cache at once, then from Music only when the
    /// cached list is over 5 minutes old (or `force`, from Refresh).
    func loadTracks(force: Bool = false) {
        guard showQueue else { return }
        let pid = info.playlistID
        if !force, pid == tracksFor { return }
        tracksFor = pid                       // don't re-request on every poll
        guard !pid.isEmpty else { tracks = []; return }
        let cached = TrackCache.load(pid)
        if let cached { tracks = cached.tracks }
        if !force, let cached, Date().timeIntervalSince(cached.saved) < 300 { return }
        guard running else {
            if cached == nil { tracks = [] }
            tracksFor = ""                    // ask Music once it's up
            return
        }
        bridge.tracks { [weak self] result in
            guard let self, let r = result else { return }
            TrackCache.save(r.playlistID, r.tracks)
            guard r.playlistID == self.tracksFor else { return }   // the playlist changed meanwhile
            if r.tracks != self.tracks { self.tracks = r.tracks }
            Log.write("loaded \(r.tracks.count) songs for the list\(cached == nil ? "" : " (refreshed)")")
        }
    }

    /// Double-click in the song list: play that song with the rest of the playlist queued.
    func playTrack(_ t: QueueTrack) {
        guard !tracksFor.isEmpty, loadingText == nil else { return }
        resumePending = false
        info.name = t.name; info.artist = t.artist; info.trackID = t.trackID
        info.position = 0; positionStamp = Date()
        info.state = .playing   // so the button offers Pause while it loads
        startLoading("Loading song…", thenPlay: true)
        ensureAudible()
        cue(trackID: t.trackID, playlistID: tracksFor, position: 0) { [weak self] result in
            Log.write("play from list: \(result)")
            self?.loadingText = nil
            self?.poll()
        }
    }

    func isCurrent(_ p: Playlist) -> Bool {
        p.isCurrent(id: info.playlistID, name: info.playlist)
    }

    func refreshPlaylists() {
        guard !playlistsLoading else { return }
        playlistsLoading = true
        bridge.playlists { [weak self] list in
            guard let self else { return }
            self.playlistsLoading = false
            // Music still loading its library (or there are no playlists): keep the cached list,
            // and let polls ask again in a minute rather than every time.
            guard !list.isEmpty else { self.playlistsRetryAt = Date().addingTimeInterval(60); return }
            self.playlistsFresh = true
            if list != self.picker.playlists { self.picker.playlists = list; PlaylistCache.save(list) }
        }
    }

    // MARK: - Playlist picker (popover with fuzzy search; its state is in `picker`)

    init() {
        picker.onOpen = { [weak self] in self?.pickerOpened() }
    }

    private func pickerOpened() {
        picker.query = ""
        picker.selection = picker.filtered.firstIndex { isCurrent($0.playlist) } ?? 0
        if !playlistsFresh, running { refreshPlaylists() }
    }

    /// Play `p`, or the picker's highlighted playlist.
    func choosePlaylist(_ p: Playlist? = nil) {
        guard let pick = p ?? picker.selected else { return }
        picker.close()
        if !isCurrent(pick) || !info.isPlaying { play(pick) }
    }

    func playPause() {
        if loadingText != nil {
            // Loading (starting Music, resuming, or a song from the list): remember the press.
            playIntent.toggle()
            info.state = playIntent.wantsPlayback ? .playing : .paused
            return
        }
        let starting = !info.isPlaying
        let launchFirst = launching || !bridge.isMusicRunning
        info.position = livePosition(at: Date()); positionStamp = Date()
        info.state = info.isPlaying ? .paused : .playing   // instant feedback
        holdStateUntil = Date().addingTimeInterval(1.5)
        withMusic(thenPlay: starting) { [weak self] in
            guard let self else { return }
            if self.resumePending { self.ensureAudible(); self.resume(thenPlay: true) }
            // Music was just started for this press: it plays when the spinner goes, unless paused meanwhile.
            else if self.loadingText != nil { return }
            // The volume change goes through the AppleScript queue, so play through it too (in order).
            // After a slow launch the play may have been sent already: a toggle would undo it.
            else if starting, self.ensureAudible() || launchFirst { self.bridge.play() }
            else { self.bridge.playPause() }
        }
        pollSoon(in: 1.6)   // after the 1.5 s hold, confirm the real state
    }
    func next() {
        if loadingText != nil { afterLoading.append { [weak self] in self?.next() }; return }
        // The user moved on from the saved song: a later Play mustn't jump back to it.
        resumePending = false
        let before = info.trackID
        withMusic { [weak self] in self?.bridge.next() }
        pollSoon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.info.trackID == before, !before.isEmpty else { return }
            Log.write("next: song didn't change (still \(self.info.name), playlist '\(self.info.playlist)')")
        }
    }
    func toggleShuffle() {
        info.shuffle.toggle()   // instant feedback; the next status poll confirms it
        let on = info.shuffle
        withMusic { [weak self] in self?.bridge.setShuffle(on) }
        pollSoon()
    }
    func previous() {
        if loadingText != nil { afterLoading.append { [weak self] in self?.previous() }; return }
        resumePending = false   // as in next()
        withMusic { [weak self] in self?.bridge.previous() }
        pollSoon()
    }
    func play(_ p: Playlist) {
        Log.write("play playlist \(p.name)")
        resumePending = false
        // Let the menu finish closing before changing state that resizes the view.
        info.playlist = p.name; info.playlistID = p.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.withMusic { self?.ensureAudible(); self?.bridge.play(p) }
        }
    }
    func seek(fraction: Double) {
        guard info.duration > 0, fraction.isFinite else { return }
        let t = max(0, min(1, fraction)) * info.duration
        info.position = t
        positionStamp = Date()
        // The saved song is on screen but not loaded in Music yet: move the spot the resume
        // starts from, rather than starting Music to seek in whatever song it has.
        if resumePending, var r = UserDefaults.standard.dictionary(forKey: "resume") {
            r["position"] = t
            UserDefaults.standard.set(r, forKey: "resume")
            return
        }
        withMusic { [weak self] in self?.bridge.seek(to: t) }
        pollSoon(in: 1.5)
    }
}

