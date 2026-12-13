import AppKit
import GibbyCore

/// Große Schrift: Text bildschirmfüllend auf abgedunkeltem Grund, Schrift so groß, wie der Text mit Zeilenumbruch passt.
/// Esc, Klick oder jede Taste schließt (Auto-Repeat der auslösenden Taste nicht). VoiceOver liest den Text vor.
@MainActor
final class LargeTypeWindow: NSPanel {
    static let shared = LargeTypeWindow()

    private let label = NSTextField(wrappingLabelWithString: "")
    private var onClose: (() -> Void)?
    private static let sizes: ClosedRange<CGFloat> = 18...280

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.moveToActiveSpace, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        backgroundColor = NSColor.black.withAlphaComponent(0.8)
        label.textColor = .white
        label.alignment = .center
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        let root = NSView()
        root.addSubview(label)
        contentView = root
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Zeigt `text` auf `screen` (sonst Hauptbildschirm). `font` liefert die Schrift zur Größe, `onClose` läuft beim Schließen.
    func show(_ text: String, on screen: NSScreen?, font: (CGFloat) -> NSFont, onClose: @escaping () -> Void) {
        guard let screen = screen ?? NSScreen.main else { return }
        self.onClose = onClose
        setAccessibilityLabel(L10n.t("action.largeType"))
        let frame = screen.frame
        setFrame(frame, display: false)
        let box = NSSize(width: frame.width * 0.88, height: frame.height * 0.8)
        label.stringValue = text
        label.font = font(fittingSize(in: box, font: font))
        let fit = measure(box.width)
        label.frame = NSRect(x: (frame.width - box.width) / 2, y: (frame.height - fit.height) / 2, width: box.width, height: fit.height)
        alphaValue = Motion.reduced ? 1 : 0
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        if !Motion.reduced {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.fast
                animator().alphaValue = 1
            }
        }
        NSAccessibility.post(element: label, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// Größte Schrift, bei der der umbrochene Text in `box` passt (Halbierungssuche).
    private func fittingSize(in box: NSSize, font: (CGFloat) -> NSFont) -> CGFloat {
        var lo = Self.sizes.lowerBound, hi = Self.sizes.upperBound
        while hi - lo > 1 {
            let mid = ((lo + hi) / 2).rounded()
            label.font = font(mid)
            let s = measure(box.width)
            if s.width <= box.width && s.height <= box.height { lo = mid } else { hi = mid }
        }
        return lo
    }

    private func measure(_ width: CGFloat) -> NSSize {
        label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)) ?? .zero
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if !event.isARepeat { dismiss() }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            dismiss()
        default:
            super.sendEvent(event)
        }
    }

    /// Tastenkürzel (z. B. Cmd+C) schließen ebenfalls, statt an das Menü zu gehen.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isVisible else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { dismiss() }
        return true
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    private func dismiss() {
        guard isVisible else { return }
        orderOut(nil)
        let done = onClose
        onClose = nil
        done?()
    }
}
