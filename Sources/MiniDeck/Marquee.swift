import AppKit
import SwiftUI

/// An area that moves the window when dragged and runs an action on a double-click.
/// Used by the strip's grip and title, where SwiftUI gestures would fight the window drag.
class DragAreaView: NSView {
    var onDoubleClick: (() -> Void)?
    /// Its tooltip, shown with `Tooltip` (AppKit's `toolTip` only shows while MiniDeck is active).
    var help = ""
    private var tipArea: NSTrackingArea?
    private var tipOwner: String { "drag-area-\(ObjectIdentifier(self).hashValue)" }

    override var mouseDownCanMoveWindow: Bool { false }   // the drag is done in mouseDown
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { onDoubleClick?(); return }
        window?.performDrag(with: e)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tipArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tipArea = t
    }
    override func mouseEntered(with e: NSEvent) {
        if !help.isEmpty { Tooltip.shared.schedule(help, owner: tipOwner) }
    }
    override func mouseExited(with e: NSEvent) { Tooltip.shared.hide(owner: tipOwner) }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { Tooltip.shared.hide(owner: tipOwner) }
        super.viewWillMove(toWindow: newWindow)
    }
}

struct DragArea: NSViewRepresentable {
    var help: String
    var onDoubleClick: () -> Void
    func makeNSView(context: Context) -> DragAreaView { DragAreaView() }
    func updateNSView(_ v: DragAreaView, context: Context) {
        v.onDoubleClick = onDoubleClick
        v.help = help
    }
}

/// "Title — Artist" on one line. When it doesn't fit and `running` is true it scrolls:
/// a 2 s hold at the start, then a slow seamless loop (the text is drawn twice with a gap).
/// It pauses while the pointer is over it. With Reduce Motion, or while not running, it
/// truncates instead. The scroll is a Core Animation layer animation, so it costs almost no CPU.
final class MarqueeView: DragAreaView {
    struct Content: Equatable {
        var title = ""
        var detail = ""
        var warn = false   // title in orange (Music is stuck on a message)
        var dim = false    // everything secondary (loading)
    }

    static let speed: CGFloat = 30   // points per second
    static let hold: CFTimeInterval = 2
    static let gap = "     •     "
    /// Width of the soft edges; the text starts this far in so the fade doesn't eat its first letter.
    static let inset: CGFloat = 6

    private(set) var content = Content()
    private var running = false
    private let text = CATextLayer()
    private let fade = CAGradientLayer()
    private var key = ""
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        text.anchorPoint = .zero
        // No implicit animations when the text or frame changes.
        text.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "string": NSNull()]
        layer?.addSublayer(text)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.actions = ["position": NSNull(), "bounds": NSNull()]
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    func update(content: Content, running: Bool) {
        self.content = content
        self.running = running
        configure()
    }

    @objc private func displayOptionsChanged() { configure() }

    // VoiceOver: the text is drawn by a layer, so describe it here. Pressing it toggles the mode,
    // like a double-click.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        content.detail.isEmpty ? content.title : "\(content.title), \(content.detail)"
    }
    override func accessibilityHelp() -> String? { "Shows the full player" }
    override func accessibilityPerformPress() -> Bool { onDoubleClick?(); return onDoubleClick != nil }
    override func layout() { super.layout(); configure() }
    override func viewDidChangeEffectiveAppearance() { key = ""; configure() }
    override func viewDidChangeBackingProperties() { key = ""; configure() }

    // DragAreaView's tracking area (for the tooltip) also reports the hover here.
    override func mouseEntered(with e: NSEvent) { super.mouseEntered(with: e); hovering = true; applyPause() }
    override func mouseExited(with e: NSEvent) { super.mouseExited(with: e); hovering = false; applyPause() }

    /// Resolves a dynamic color for this view's light or dark appearance.
    private func resolved(_ c: NSColor) -> NSColor {
        var out = c
        effectiveAppearance.performAsCurrentDrawingAppearance { out = NSColor(cgColor: c.cgColor) ?? c }
        return out
    }

    private func attributed(_ s: String, bold: Bool, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: bold ? .semibold : .regular),
            .foregroundColor: resolved(color),
        ])
    }

    private func line() -> NSAttributedString {
        let primary: NSColor = content.dim ? .secondaryLabelColor : (content.warn ? .systemOrange : .labelColor)
        let s = NSMutableAttributedString(attributedString: attributed(content.title, bold: !content.dim, color: primary))
        if !content.detail.isEmpty {
            s.append(attributed("  —  " + content.detail, bold: false, color: .secondaryLabelColor))
        }
        return s
    }

    private func configure() {
        let one = line()
        let size = one.size()
        let w = ceil(size.width), h = ceil(size.height)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let room = bounds.width - 2 * Self.inset
        let scroll = running && !reduce && w > room + 1
        let scale = window?.backingScaleFactor ?? 2
        let k = "\(content)|\(bounds.size)|\(scroll)|\(scale)"
        guard k != key else { return }
        key = k

        text.removeAllAnimations()
        text.speed = 1; text.timeOffset = 0; text.beginTime = 0
        text.contentsScale = scale
        let y = floor((bounds.height - h) / 2)
        if scroll {
            let gap = attributed(Self.gap, bold: false, color: .tertiaryLabelColor)
            let period = ceil(one.size().width + gap.size().width)   // one copy plus the gap
            let both = NSMutableAttributedString(attributedString: one)
            both.append(gap)
            both.append(one)
            text.string = both
            text.truncationMode = .none
            text.frame = CGRect(x: Self.inset, y: y, width: ceil(both.size().width) + 2, height: h)

            let move = CFTimeInterval(period / Self.speed)
            let total = Self.hold + move
            let a = CAKeyframeAnimation(keyPath: "position.x")
            a.values = [Self.inset, Self.inset, Self.inset - period]
            a.keyTimes = [0, NSNumber(value: Self.hold / total), 1]
            a.duration = total
            a.repeatCount = .infinity
            a.calculationMode = .linear
            a.isRemovedOnCompletion = false
            text.add(a, forKey: "marquee")

            // Soft edges while scrolling.
            let edge = min(0.06, Self.inset / max(bounds.width, 1))
            fade.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
            fade.frame = bounds
            layer?.mask = fade
            applyPause()
        } else {
            text.string = one
            text.truncationMode = .end
            text.frame = CGRect(x: Self.inset, y: y, width: max(0, room), height: h)
            layer?.mask = nil
        }
    }

    /// Freeze the scroll where it is while hovered; carry on from there afterwards.
    private func applyPause() {
        guard text.animation(forKey: "marquee") != nil else { return }
        if hovering, text.speed != 0 {
            let t = text.convertTime(CACurrentMediaTime(), from: nil)
            text.speed = 0
            text.timeOffset = t
        } else if !hovering, text.speed == 0 {
            let paused = text.timeOffset
            text.speed = 1
            text.timeOffset = 0
            text.beginTime = 0
            text.beginTime = text.convertTime(CACurrentMediaTime(), from: nil) - paused
        }
    }
}

struct Marquee: NSViewRepresentable {
    var content: MarqueeView.Content
    var running: Bool
    var help: String
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> MarqueeView { MarqueeView() }
    func updateNSView(_ v: MarqueeView, context: Context) {
        v.onDoubleClick = onDoubleClick
        v.help = help
        v.update(content: content, running: running)
    }
}
