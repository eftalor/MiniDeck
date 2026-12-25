import AppKit
import SwiftUI

/// Tooltips that show while MiniDeck isn't the active app. AppKit's own tooltips (SwiftUI's
/// `.help`) appear only for the active app, and the player is a non-activating panel, so they
/// never showed. This is a small borderless panel shown after a short hover, styled like a tooltip.
@MainActor final class Tooltip {
    static let shared = Tooltip()

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var pending: Task<Void, Never>?
    private var monitor: Any?
    private var globalMonitor: Any?
    /// Which view's tip is showing or waiting: its id, or its text when it has none. A view whose
    /// text changes while hovered (the volume's) needs an id, or leaving it wouldn't match.
    private(set) var owner: String?
    private let pad = NSSize(width: 7, height: 4)

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]

        let bg = NSVisualEffectView()
        bg.material = .toolTip
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 5
        bg.layer?.masksToBounds = true
        label.font = .toolTipsFont(ofSize: 0)
        label.textColor = .labelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = 300
        bg.addSubview(label)
        panel.contentView = bg
    }

    /// Show `text` near the pointer after a short hover. `owner` identifies the view (see `owner`).
    func schedule(_ text: String, owner: String) {
        pending?.cancel()
        self.owner = owner
        installMonitors()   // now, not when it shows: a click during the wait cancels it too
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.owner == owner else { return }
            self.show(text)
        }
    }

    /// Hide it; with `owner`, only if that view's tip is the one showing or waiting.
    func hide(owner: String? = nil) {
        if let owner, owner != self.owner { return }
        pending?.cancel()
        pending = nil
        self.owner = nil
        panel.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        monitor = nil
        globalMonitor = nil
    }

    private func show(_ text: String) {
        label.stringValue = text
        let size = label.fittingSize
        label.frame = NSRect(x: pad.width, y: pad.height, width: size.width, height: size.height)
        let w = size.width + pad.width * 2, h = size.height + pad.height * 2

        // Below and right of the pointer, like the system's; kept on the screen.
        let mouse = NSEvent.mouseLocation
        var origin = NSPoint(x: mouse.x + 2, y: mouse.y - 22 - h)
        if let vis = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            if origin.y < vis.minY { origin.y = mouse.y + 8 }
            origin.x = min(max(origin.x, vis.minX + 2), vis.maxX - w - 2)
        }
        panel.setFrame(NSRect(x: origin.x, y: origin.y, width: w, height: h), display: true)
        panel.orderFrontRegardless()
    }

    /// A click, scroll or key press hides it, as with the system's. The local monitor sees
    /// MiniDeck's own events; the global one sees clicks and scrolls in other apps (MiniDeck is
    /// usually not the active app). Key presses in other apps would need Accessibility access.
    private func installMonitors() {
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
            ) { event in
                MainActor.assumeIsolated { Tooltip.shared.hide() }
                return event
            }
        }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
            ) { _ in
                Task { @MainActor in Tooltip.shared.hide() }
            }
        }
    }
}

extension View {
    /// A tooltip that works while MiniDeck isn't active (use this instead of `.help`).
    /// Give an `id` when the text can change while the pointer is over the view.
    func tip(_ text: String, id: String? = nil) -> some View {
        let owner = id ?? text
        return onHover { inside in
            inside ? Tooltip.shared.schedule(text, owner: owner) : Tooltip.shared.hide(owner: owner)
        }
        .onDisappear { Tooltip.shared.hide(owner: owner) }
        .accessibilityHint(text)
    }
}
