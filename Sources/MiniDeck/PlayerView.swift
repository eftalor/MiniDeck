import MiniDeckCore
import SwiftUI

/// The window's background: Liquid Glass (macOS 26+) when `glass` is on,
/// otherwise the original dark blur. Rebuilt only when the settings change.
struct WindowBackground: NSViewRepresentable {
    var glass: Bool
    var clear: Bool
    var radius: CGFloat = 16

    final class Holder: NSView { var key = "" }

    func makeNSView(context: Context) -> Holder { let v = Holder(); apply(v); return v }
    func updateNSView(_ v: Holder, context: Context) { apply(v) }

    private func apply(_ v: Holder) {
        let key = "\(glass)-\(clear)-\(radius)"
        guard key != v.key else { return }
        v.key = key
        v.subviews.forEach { $0.removeFromSuperview() }
        let bg: NSView
        if glass, #available(macOS 26, *) {
            let g = NSGlassEffectView()
            g.style = clear ? .clear : .regular
            g.cornerRadius = radius
            bg = g
        } else {
            let e = NSVisualEffectView()
            e.material = .hudWindow
            e.blendingMode = .behindWindow
            e.state = .active
            e.wantsLayer = true
            e.layer?.cornerRadius = radius
            e.layer?.masksToBounds = true
            if glass { e.alphaValue = 0.7 }   // older macOS: a lighter blur instead of glass
            bg = e
        }
        bg.frame = v.bounds
        bg.autoresizingMask = [.width, .height]
        v.addSubview(bg)
    }
}

struct PlayerView: View {
    @ObservedObject var model: PlayerModel
    var onClose: () -> Void
    var onMinimize: () -> Void

    var body: some View {
        if model.compact {
            strip
        } else {
            VStack(spacing: 0) {
                player
                if model.showQueue {
                    Divider().padding(.horizontal, 12)
                    TrackListView(tracks: model.tracks, current: model.currentTrackIndex,
                                  isPlaying: model.info.isPlaying, inPlaylist: !model.info.playlistID.isEmpty,
                                  onPlay: model.playTrack)
                        .equatable()
                        .frame(height: 220)
                        .padding(.bottom, 6)
                }
            }
            .frame(width: 360)
            .background(WindowBackground(glass: model.glass, clear: model.glassClear))
        }
    }

    // MARK: - Controls-only strip

    static let stripWidth: CGFloat = 340

    /// ⠿ ⏮ ⏯ ⏭  Title — Artist  🔊 ♫▾, as tall as the menu bar.
    private var strip: some View {
        let h = model.stripHeight
        let toggle = { model.compact.toggle() }
        return HStack(spacing: 2) {
            Image(systemName: "ellipsis")   // turned upright: a ⋮ grip
                .font(.system(size: 11, weight: .bold))
                .rotationEffect(.degrees(90))
                .foregroundStyle(.secondary)
                .frame(width: 14, height: h)
                .overlay(DragArea(help: "Drag to move. Double-click for the full player", onDoubleClick: toggle))
                .accessibilityHidden(true)
            stripControl("backward.fill", size: 11, height: h, label: "Previous song", action: model.previous)
            stripControl(model.info.isPlaying ? "pause.fill" : "play.fill", size: 14, height: h,
                         label: model.info.isPlaying ? "Pause" : "Play", action: model.playPause)
            stripControl("forward.fill", size: 11, height: h, label: "Next song", action: model.next)
            if model.musicBlocked {
                Button(action: model.showMusic) {
                    Image(systemName: "exclamationmark.bubble.fill").font(.system(size: 11))
                        .foregroundStyle(Color.orange).frame(width: 20, height: h)
                }
                .buttonStyle(.plain)
                .tip("Music isn't answering, usually because it's waiting for you to click a message. Click to bring Music forward.")
                .accessibilityLabel("Music is showing a message. Show Music")
            }
            if model.loadingText != nil {
                ProgressView().controlSize(.small).scaleEffect(0.5).frame(width: 14, height: h)
            }
            Marquee(content: stripContent, running: stripScrolls,
                    help: "\(stripContent.title)\(stripContent.detail.isEmpty ? "" : " — " + stripContent.detail)\nDouble-click for the full player",
                    onDoubleClick: toggle)
                .frame(maxWidth: .infinity)
                .frame(height: h)
            VolumeButton(vol: model.vol, model: model)
            playlistMenu
        }
        .padding(.horizontal, 8)
        .frame(width: Self.stripWidth, height: h)
        .background(WindowBackground(glass: model.glass, clear: model.glassClear, radius: min(h / 2, 10)))
        .contextMenu { menuItems }
    }

    private var stripContent: MarqueeView.Content {
        if let loading = model.loadingText { return .init(title: loading, dim: true) }
        if model.musicBlocked { return .init(title: "Music is showing a message", warn: true) }
        let detail: String
        if !model.running, model.info.name.isEmpty { detail = "press play to start it" }
        else if !model.errorText.isEmpty { detail = model.errorText }
        else { detail = model.info.artist }
        return .init(title: title, detail: detail)
    }

    /// Scroll only while Music plays and the strip can be seen.
    private var stripScrolls: Bool {
        model.info.isPlaying && model.windowVisible && model.loadingText == nil
    }

    private func stripControl(_ symbol: String, size: CGFloat, height: CGFloat, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 22, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var playlistMenu: some View {
        PlaylistMenu(picker: model.picker, model: model, currentID: model.info.playlistID,
                     currentName: model.info.playlist, running: model.running)
    }

    @ViewBuilder private var menuItems: some View {
        Button(model.compact ? "Full player" : "Controls only") { model.compact.toggle() }
        if !model.compact {
            Button(model.showQueue ? "Hide song list" : "Show song list") { model.showQueue.toggle() }
        }
        Toggle("Always on top", isOn: Binding(get: { model.floating }, set: { model.floating = $0 }))
        Button(model.glass ? "Turn glass off" : "Turn glass on") { model.glass.toggle() }
        Button(model.glassClear ? "Glass style: frosted" : "Glass style: clear") { model.glassClear.toggle() }
        Divider()
        Button("Refresh playlists", action: model.refreshPlaylists)
        Toggle("Start Music hidden with MiniDeck", isOn: Binding(
            get: { model.autoStartMusic }, set: { model.autoStartMusic = $0 }))
        Toggle("Quit Music when MiniDeck quits", isOn: Binding(
            get: { model.quitMusicOnExit }, set: { model.quitMusicOnExit = $0 }))
        Divider()
        Button("About MiniDeck \(About.version)") { About.show() }
        Button("Quit MiniDeck") { NSApp.terminate(nil) }
    }

    // MARK: - Full player

    private var player: some View {
        HStack(spacing: 12) {
            artwork
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if model.musicBlocked {
                    // Music is stuck on a message (it answers nothing until it's dismissed).
                    Button(action: model.showMusic) {
                        Label("Music is showing a message: click to see it", systemImage: "exclamationmark.bubble")
                            .font(.system(size: 11)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.orange)
                    .tip("Music isn't answering, usually because it's waiting for you to click a message. Click to bring Music forward.")
                } else if model.automationDenied {
                    Button(action: model.openAutomationSettings) {
                        Label("Not allowed to control Music: click for Settings", systemImage: "lock")
                            .font(.system(size: 11)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.orange)
                    .tip("macOS blocks MiniDeck from controlling Music. Turn on Music under MiniDeck in Privacy & Security > Automation.")
                } else {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                // Always laid out (hidden when empty) so the window height stays fixed.
                if let loading = model.loadingText {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                        Text(loading).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                } else {
                    let showList = !model.info.playlist.isEmpty && model.info.state != .stopped
                    Label(showList ? model.info.playlist : "—", systemImage: "music.note.list")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                        .opacity(showList ? 1 : 0)
                        .tip("Playing from this playlist")
                        .accessibilityHidden(!showList)
                        .accessibilityLabel("Playlist: \(model.info.playlist)")
                }
                ProgressBar(drag: model.progressDrag, position: model.info.position, stamp: model.positionStamp,
                            duration: model.info.duration, isPlaying: model.info.isPlaying,
                            visible: model.windowVisible, onSeek: model.seek(fraction:))
                HStack(spacing: 10) {
                    control("backward.fill", size: 14, label: "Previous song", action: model.previous)
                    control(model.info.isPlaying ? "pause.fill" : "play.fill", size: 20,
                            label: model.info.isPlaying ? "Pause" : "Play", action: model.playPause)
                    control("forward.fill", size: 14, label: "Next song", action: model.next)
                    toggleButton("shuffle", on: model.info.shuffle, label: "Shuffle",
                                 help: model.info.shuffle ? "Shuffle is on" : "Shuffle is off",
                                 action: model.toggleShuffle)
                    toggleButton("list.bullet", on: model.showQueue, label: "Song list",
                                 help: model.showQueue ? "Hide the song list" : "Show the playlist's songs",
                                 action: { model.showQueue.toggle() })
                    VolumeButton(vol: model.vol, model: model)
                    Spacer(minLength: 4)
                    playlistMenu
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 28)   // room for the close and minimize buttons
        .overlay(alignment: .topLeading) {
            WindowButtons(hover: model.windowButtonsHover,
                          closeHelp: model.quitMusicOnExit ? "Quit MiniDeck and Music" : "Quit MiniDeck",
                          onClose: onClose, onMinimize: onMinimize)
                .padding(.top, 9)
                .padding(.leading, 12)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                cornerButton("rectangle.compress.vertical", on: false, label: "Controls only",
                             help: "Controls only: a slim strip (double-click its title to come back)",
                             action: { model.compact = true })
                cornerButton(model.floating ? "pin.fill" : "pin", on: model.floating, label: "Always on top",
                             help: model.floating ? "Always on top (click to turn off)"
                                                  : "Not on top (click to keep above other windows)",
                             rotation: model.floating ? 0 : 45, action: { model.floating.toggle() })
                cornerButton(model.glass ? "drop.fill" : "drop", on: model.glass, label: "Glass",
                             help: model.glass ? "Glass is on (click to turn off)" : "Glass is off (click to turn on)",
                             action: { model.glass.toggle() })
            }
            .padding(.top, 4)
            .padding(.trailing, 8)
        }
        .contextMenu { menuItems }
    }

    private var title: String {
        // A saved song (waiting to resume) is shown even before Music is up.
        if !model.running, model.info.name.isEmpty { return "Music isn't running" }
        if model.info.state == .stopped { return "Not playing" }
        return model.info.name.isEmpty ? "—" : model.info.name
    }

    private var subtitle: String {
        if !model.running, model.info.name.isEmpty { return "Press play to start it in the background" }
        if !model.errorText.isEmpty { return model.errorText }
        return [model.info.artist, model.info.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let img = model.artwork {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: 26)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 76, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private func control(_ symbol: String, size: CGFloat, label: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Shuffle and song list: tinted and bold while on.
    private func toggleButton(_ symbol: String, on: Bool, label: String, help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: on ? .bold : .regular))
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24)
                .background(on ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .tip(help, id: label)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
    }

    /// The small buttons in the top-right corner.
    private func cornerButton(_ symbol: String, on: Bool, label: String, help: String, rotation: Double = 0,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .tip(help, id: label)
        .accessibilityLabel(label)
    }
}

/// "1:05"
func formatTime(_ s: Double) -> String {
    guard s.isFinite, s > 0 else { return "0:00" }
    let t = Int(s)
    return String(format: "%d:%02d", t / 60, t % 60)
}

/// "1 minute, 5 seconds", for VoiceOver.
func spokenTime(_ s: Double) -> String {
    Duration.seconds(Int(s.isFinite ? max(0, s) : 0))
        .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
}

// MARK: - Parts that watch their own small state

/// Elapsed time, the bar, and the length. It watches only `drag`, so dragging the bar
/// redraws just this view, not the whole player.
struct ProgressBar: View {
    @ObservedObject var drag: Observed<Double?>
    /// Seconds into the song at `stamp`.
    let position: Double
    let stamp: Date
    let duration: Double
    let isPlaying: Bool
    let visible: Bool
    /// Seek to a fraction (0...1) of the song.
    let onSeek: (Double) -> Void

    /// Position now, counting time played since the last poll.
    private func live(at now: Date) -> Double {
        var p = position
        if isPlaying { p += now.timeIntervalSince(stamp) }
        return duration > 0 ? min(p, duration) : p
    }

    var body: some View {
        // Ticks once a second only while playing and on screen; otherwise it's idle.
        TimelineView(.animation(minimumInterval: 1, paused: !(isPlaying && visible))) { ctx in
            let d = duration
            let pos = drag.value.map { $0 * d } ?? live(at: ctx.date)
            let frac = d > 0 ? max(0, min(1, pos / d)) : 0
            HStack(spacing: 6) {
                Text(formatTime(pos)).monospacedDigit()
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(drag.value == nil ? Color.secondary : Color.accentColor)
                            .frame(width: g.size.width * frac)
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                guard g.size.width > 0 else { return }
                                drag.value = max(0, min(1, v.location.x / g.size.width))
                            }
                            .onEnded { _ in
                                if let f = drag.value { onSeek(f) }
                                drag.value = nil
                            }
                    )
                }
                .frame(height: 12)
                Text(formatTime(d)).monospacedDigit()
            }
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            // VoiceOver: one adjustable "Song position" (VO-Up/Down moves 10 s).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Song position")
            .accessibilityValue(d > 0 ? "\(spokenTime(pos)) of \(spokenTime(d))" : "No song")
            .accessibilityAdjustableAction { direction in
                guard d > 0 else { return }
                let step = 10 / d
                let now = live(at: Date()) / d
                switch direction {
                case .increment: onSeek(now + step)
                case .decrement: onSeek(now - step)
                @unknown default: break
                }
            }
        }
    }
}

/// Music's own volume: click for a slider, scroll over the icon to adjust, Option-click to mute.
/// It watches only `vol`, so scrolling or dragging the slider doesn't rebuild the player.
struct VolumeButton: View {
    @ObservedObject var vol: VolumeState
    /// For actions only; nothing here is read from it while drawing.
    let model: PlayerModel

    private var symbol: String {
        switch vol.level {
        case ..<1: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        Button(action: {
            if NSEvent.modifierFlags.contains(.option) { model.toggleMute() } else { vol.showPopover.toggle() }
        }) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(vol.level < 1 ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24, alignment: .center)
        }
        .buttonStyle(.plain)
        .overlay(ScrollCatcher { dy in model.setVolume(model.volume + dy) })
        .tip("Music volume \(Int(vol.level))% (only Music, not the Mac). Scroll to adjust, Option-click to mute",
             id: "volume")
        .accessibilityLabel("Music volume")
        .accessibilityValue("\(Int(vol.level)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.setVolume(model.volume + 10)
            case .decrement: model.setVolume(model.volume - 10)
            @unknown default: break
            }
        }
        .popover(isPresented: $vol.showPopover, arrowEdge: .bottom) {
            HStack(spacing: 8) {
                Button(action: model.toggleMute) {
                    Image(systemName: symbol).frame(width: 18)
                }
                .buttonStyle(.plain)
                .tip(vol.level < 1 ? "Unmute" : "Mute", id: "mute")
                .accessibilityLabel(vol.level < 1 ? "Unmute" : "Mute")
                Slider(value: Binding(get: { vol.level }, set: { model.setVolume($0) }), in: 0...100)
                    .frame(width: 140)
                    .accessibilityLabel("Music volume")
                Text("\(Int(vol.level))%").monospacedDigit()
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .padding(10)
        }
    }
}

/// The playlist button and its picker popover. It watches only `picker`, so hovering rows
/// and typing don't rebuild the player; the current playlist comes in as plain values.
struct PlaylistMenu: View {
    @ObservedObject var picker: PlaylistPicker
    /// For actions only.
    let model: PlayerModel
    let currentID: String
    let currentName: String
    let running: Bool

    var body: some View {
        Button(action: { picker.isOpen.toggle() }) {
            HStack(spacing: 2) {
                Image(systemName: "music.note.list").font(.system(size: 13))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(picker.isOpen ? Color.accentColor : Color.primary)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip("Choose a playlist to play")
        .accessibilityLabel("Choose a playlist")
        .popover(isPresented: $picker.isOpen, arrowEdge: .bottom) {
            pickerView
        }
    }

    private var pickerView: some View {
        let list = picker.filtered
        return VStack(spacing: 6) {
            SearchField(text: $picker.query,
                        placeholder: "Search \(picker.playlists.count) playlists",
                        onMove: picker.move,
                        onSubmit: { model.choosePlaylist() },
                        onCancel: { picker.close() })
                .frame(width: 244, height: 22)
            // Fixed height: resizing a popover while typing crashes AppKit.
            ZStack {
                if list.isEmpty {
                    Text(picker.playlists.isEmpty
                         ? (running ? "No playlists found" : "Start Music to load playlists")
                         : "No match")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                                    row(item, selected: i == picker.selection)
                                        .onTapGesture { model.choosePlaylist(item.playlist) }
                                        .onHover { if $0 { picker.hovered(i) } }
                                        .accessibilityAction { model.choosePlaylist(item.playlist) }
                                }
                            }
                        }
                        .onAppear { scroll(proxy, to: picker.selection, anchor: .center) }
                        .onChange(of: picker.selection) { _, i in scroll(proxy, to: i, anchor: nil) }
                    }
                }
            }
            .frame(width: 244, height: 288, alignment: .top)
            HStack {
                Text(picker.query.isEmpty ? "↑↓ to pick, Return to play"
                                          : "\(list.count) of \(picker.playlists.count)")
                Spacer()
                Button("Refresh", action: model.refreshPlaylists).buttonStyle(.link)
                    .accessibilityLabel("Refresh playlists")
            }
            .font(.system(size: 10)).foregroundStyle(.secondary)
            .frame(width: 244)
        }
        .padding(8)
        .fixedSize()
    }

    private func scroll(_ proxy: ScrollViewProxy, to i: Int, anchor: UnitPoint?) {
        guard picker.filtered.indices.contains(i) else { return }
        proxy.scrollTo(picker.filtered[i].id, anchor: anchor)
    }

    private func row(_ m: PlaylistPicker.Match, selected: Bool) -> some View {
        let current = m.playlist.isCurrent(id: currentID, name: currentName)
        return HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .semibold))
                .opacity(current ? 1 : 0)
            highlighted(m.playlist.name, m.hits)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(m.playlist.name)
        .accessibilityValue(current ? "Playing" : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The name with the letters the search matched in bold.
    private func highlighted(_ name: String, _ hits: [Int]) -> Text {
        let chars = Array(name)
        guard !hits.isEmpty, hits.allSatisfy({ $0 < chars.count }) else { return Text(name) }
        let set = Set(hits)
        var out = Text("")
        var run = "", runBold = false
        for (i, c) in chars.enumerated() {
            let b = set.contains(i)
            if b != runBold, !run.isEmpty {
                out = out + (runBold ? Text(run).bold() : Text(run)); run = ""
            }
            runBold = b; run.append(c)
        }
        return out + (runBold ? Text(run).bold() : Text(run))
    }
}

/// Mac-style close and minimize buttons; their symbols show while the pointer is over the pair.
/// Watches only `hover`.
struct WindowButtons: View {
    @ObservedObject var hover: Observed<Bool>
    let closeHelp: String
    let onClose: () -> Void
    let onMinimize: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            light(Color(red: 1.0, green: 0.37, blue: 0.34), symbol: "xmark", help: closeHelp,
                  label: "Quit", action: onClose)
            light(Color(red: 1.0, green: 0.74, blue: 0.18), symbol: "minus", help: "Minimize to the Dock",
                  label: "Minimize", action: onMinimize)
        }
        .onHover { hover.value = $0 }
    }

    private func light(_ color: Color, symbol: String, help: String, label: String,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color)
                Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5)
                Image(systemName: symbol)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.55))
                    .opacity(hover.value ? 1 : 0)
            }
            .frame(width: 12, height: 12)
        }
        .buttonStyle(.plain)
        .tip(help, id: label)
        .accessibilityLabel(label)
    }
}


/// Receives scroll-wheel and trackpad scrolls over a view, and lets clicks pass through.
struct ScrollCatcher: NSViewRepresentable {
    var onScroll: (Double) -> Void

    final class CatcherView: NSView {
        var onScroll: ((Double) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .scrollWheel ? super.hitTest(point) : nil
        }
        override func scrollWheel(with e: NSEvent) {
            // The glide after the fingers leave the trackpad: the volume stops where they let go.
            guard e.momentumPhase.isEmpty else { return }
            // Trackpads report fine-grained deltas; mouse wheels coarse lines.
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 4 : e.scrollingDeltaY * 4
            // Rolling or swiping up means louder, whatever the "natural scrolling" setting.
            onScroll?(e.isDirectionInvertedFromDevice ? -dy : dy)
        }
    }

    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.onScroll = onScroll; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.onScroll = onScroll }
}


/// A search field that keeps the keyboard: arrows move the selection, Return picks, Esc clears or closes.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.delegate = context.coordinator
        f.placeholderString = placeholder
        f.focusRingType = .none
        f.sendsSearchStringImmediately = true
        // The player is a non-activating panel, so make MiniDeck active to receive typing.
        DispatchQueue.main.async {
            NSApp.activate()
            f.window?.makeKey()
            f.window?.makeFirstResponder(f)
        }
        return f
    }

    func updateNSView(_ f: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        f.placeholderString = placeholder
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ p: SearchField) { parent = p }

        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): parent.onMove(-10)
            case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): parent.onMove(10)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)):
                if parent.text.isEmpty { parent.onCancel() } else { parent.text = "" }
            default: return false
            }
            return true
        }
    }
}
