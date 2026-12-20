import AppKit
import SwiftUI

final class PlayerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: PlayerPanel!
    let model = PlayerModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = PlayerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 100),
            // No system title bar: the player draws its own close and minimize buttons.
            styleMask: [.borderless, .miniaturizable, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        // Transparent window so the glass (and its rounded corners) shows through.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Plain window behaviour: the player stays on the Space it was opened on, and a
        // full-screen app (which gets a Space of its own) never has it on top.
        panel.collectionBehavior = []
        panel.title = "MiniDeck"   // shown on the minimized window in the Dock
        panel.delegate = self

        panel.level = model.floating ? .floating : .normal
        model.onFloatingChange = { [weak self] on in self?.panel.level = on ? .floating : .normal }

        let view = PlayerView(model: model,
                              onClose: { NSApp.terminate(nil) },
                              onMinimize: { [weak self] in self?.minimize() })
        let host = NSHostingView(rootView: view)
        panel.contentView = host

        // Each mode remembers its own top-left corner. Up to 0.31 the full player's frame
        // was kept by AppKit's autosave; take it over once.
        if UserDefaults.standard.string(forKey: Self.key(compact: false)) == nil,
           panel.setFrameUsingName("MiniDeckPanel") {
            UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: panel.frame.minX, y: panel.frame.maxY)),
                                      forKey: Self.key(compact: false))
        }
        placing = true
        let saved = savedTopLeft(compact: model.compact)
        if model.compact {
            model.stripHeight = Self.menuBarHeight(saved.flatMap(Self.screen(at:)) ?? NSScreen.main)
        }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        if let tl = saved, Self.onSomeScreen(tl, size) {
            panel.setFrame(NSRect(x: tl.x, y: tl.y - size.height, width: size.width, height: size.height), display: true)
        } else {
            panel.setContentSize(size)
            panel.center()
        }
        placing = false
        saveTopLeft()
        model.onCompactChange = { [weak self] in self?.switchMode() }
        panel.orderFrontRegardless()
        // The song list grows the window downward; keep the top edge where it is.
        model.onLayoutChange = { [weak self] in
            DispatchQueue.main.async { DispatchQueue.main.async { self?.fitToContent(animated: true) } }
        }
        // Stop redrawing and slow polling while the player can't be seen.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {   // delivered on the main queue
                guard let self else { return }
                self.model.windowVisible = self.panel.occlusionState.contains(.visible)
            }
        }
        model.start()
    }

    // MARK: - Modes and placement

    /// True while the window is being placed by code, so moves aren't saved halfway.
    private var placing = false

    static func key(compact: Bool) -> String { compact ? "stripTopLeft" : "fullTopLeft" }

    private func savedTopLeft(compact: Bool) -> NSPoint? {
        UserDefaults.standard.string(forKey: Self.key(compact: compact)).map(NSPointFromString)
    }

    private func saveTopLeft() {
        guard !placing else { return }
        UserDefaults.standard.set(NSStringFromPoint(NSPoint(x: panel.frame.minX, y: panel.frame.maxY)),
                                  forKey: Self.key(compact: model.compact))
    }

    static func screen(at topLeft: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSPoint(x: topLeft.x + 1, y: topLeft.y - 1)) }
    }

    /// At least half of the window would be on a connected screen.
    static func onSomeScreen(_ topLeft: NSPoint, _ size: NSSize) -> Bool {
        let r = NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height)
        return NSScreen.screens.contains {
            let i = $0.frame.intersection(r)
            return i.width >= r.width / 2 && i.height >= r.height / 2
        }
    }

    /// The menu bar's height on that screen (taller on a MacBook with a notch).
    static func menuBarHeight(_ screen: NSScreen?) -> CGFloat {
        guard let s = screen ?? NSScreen.main else { return 24 }
        if s.safeAreaInsets.top > 0 { return s.safeAreaInsets.top }
        let h = s.frame.maxY - s.visibleFrame.maxY
        // 0 when the menu bar hides itself; fall back to the standard thickness.
        return (20...44).contains(h) ? h : max(22, NSStatusBar.system.thickness)
    }

    /// Full player <-> strip. Goes back to where that mode was last left; the first time,
    /// keeps the corner nearest the screen's edges where it was.
    func switchMode() {
        let old = panel.frame
        let screen = panel.screen ?? NSScreen.main
        placing = true
        if model.compact { model.stripHeight = Self.menuBarHeight(screen) }
        DispatchQueue.main.async { DispatchQueue.main.async { [self] in
            guard let host = panel.contentView else { placing = false; return }
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            var tl = Self.anchored(old, size, in: screen?.visibleFrame ?? old)
            if let saved = savedTopLeft(compact: model.compact), Self.onSomeScreen(saved, size) { tl = saved }
            panel.setFrame(NSRect(x: tl.x, y: tl.y - size.height, width: size.width, height: size.height),
                           display: true)
            panel.invalidateShadow()
            placing = false
            saveTopLeft()
            if model.compact, let s = panel.screen { model.stripHeight = Self.menuBarHeight(s) }
        }}
    }

    /// Top-left for a window of `size` that keeps `old`'s corner nearest the screen edges.
    static func anchored(_ old: NSRect, _ size: NSSize, in vf: NSRect) -> NSPoint {
        let left = old.minX - vf.minX <= vf.maxX - old.maxX
        let top = vf.maxY - old.maxY <= old.minY - vf.minY
        var x = left ? old.minX : old.maxX - size.width
        var y = top ? old.maxY : old.minY + size.height
        x = min(max(x, vf.minX), vf.maxX - size.width)
        y = min(max(y, vf.minY + size.height), vf.maxY)
        return NSPoint(x: x, y: y)
    }

    func windowDidMove(_ notification: Notification) { saveTopLeft() }

    /// The strip follows the menu bar height of whichever screen it's dragged to.
    func windowDidChangeScreen(_ notification: Notification) {
        guard model.compact, !placing, let s = panel.screen else { return }
        let h = Self.menuBarHeight(s)
        guard h != model.stripHeight else { return }
        model.stripHeight = h
        DispatchQueue.main.async { [weak self] in self?.fitToContent(animated: false) }
    }

    @objc func toggleCompact() { model.compact.toggle() }

    func fitToContent(animated: Bool) {
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height),
                       display: true, animate: animated)
        panel.invalidateShadow()
    }

    // Yellow button: minimize to the Dock. Borderless windows can refuse to
    // minimize, so fall back to hiding; the Dock icon brings it back either way.
    func minimize() {
        panel.miniaturize(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.panel.isMiniaturized, self.panel.isVisible else { return }
            self.panel.orderOut(nil)
        }
    }

    // Clicking the Dock icon brings a minimized player back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        Log.write("quit")
        model.saveResumePoint()
        model.finishCueBeforeQuit()   // before Music quits, or it keeps the resume's volume of 1
        model.quitMusicIfWanted()
    }
}

NSSetUncaughtExceptionHandler { e in
    Log.write("UNCAUGHT \(e.name.rawValue): \(e.reason ?? "") \(e.callStackSymbols.prefix(15).joined(separator: "\n"))")
}
Log.write("start \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "")")
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// A Dock icon is needed so a minimized player can be brought back, and for Cmd+Q.
app.setActivationPolicy(.regular)
let mainMenu = NSMenu()
let appItem = NSMenuItem()
mainMenu.addItem(appItem)
let appMenu = NSMenu()
let aboutItem = NSMenuItem(title: "About MiniDeck", action: #selector(About.Target.show), keyEquivalent: "")
aboutItem.target = About.target
appMenu.addItem(aboutItem)
appMenu.addItem(.separator())
let compactItem = NSMenuItem(title: "Controls Only / Full Player",
                             action: #selector(AppDelegate.toggleCompact), keyEquivalent: "m")
compactItem.keyEquivalentModifierMask = [.command, .shift]
compactItem.target = delegate
appMenu.addItem(compactItem)
appMenu.addItem(.separator())
appMenu.addItem(withTitle: "Quit MiniDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu
app.mainMenu = mainMenu
app.run()
