import AppKit
import Carbon.HIToolbox
import GibbyCore

/// Tastenkürzel-Feld: Klick (oder Leertaste/Enter mit Fokus) startet die Aufnahme, eine vollständige Kombination mit
/// Control, Option oder Command wird gespeichert; Command plus einzelner Buchstabe/Ziffer gehört den Apps und wird
/// abgelehnt (`HotKeyRules`). Esc oder Fokusverlust bricht ab. Die Kombination des
/// jeweils anderen Hotkeys (Suchleiste bzw. Zwischenablage) wird abgelehnt, kurz mit „Schon belegt“ im Feld.
final class HotKeyRecorder: NSButton {
    /// Config-Feld der Kombination: Suchleiste (`hotkey`) oder Zwischenablage (`clipboard.hotkey`).
    private let keyPath: WritableKeyPath<GibbyConfig, String>

    private(set) var isRecording = false {
        didSet { updateTitle() }
    }

    /// Kurzer Hinweis im Feld nach abgelehnter Kombination.
    private var conflict = false {
        didSet { updateTitle() }
    }
    private var conflictToken = 0

    /// Tastennamen im Config-Format, gültig sind nur Namen, die `HotKeySpec.parse` kennt.
    private static let keyNames: [UInt16: String] = {
        let names = ["space", "return", "tab"] + "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)
        var map: [UInt16: String] = [:]
        for n in names { if let spec = HotKeySpec.parse(n) { map[UInt16(spec.keyCode)] = n } }
        return map
    }()

    init(_ binder: SettingsBinder, _ keyPath: WritableKeyPath<GibbyConfig, String> = \.hotkey) {
        self.keyPath = keyPath
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
        target = self
        action = #selector(start)
        widthAnchor.constraint(equalToConstant: 160).isActive = true
        binder.bind { [weak self] in self?.updateTitle() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; Tooltip.focus(self, true); return super.becomeFirstResponder() }

    private var hovering = false {
        didSet { needsDisplay = true }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var intrinsicContentSize: NSSize { NSSize(width: 160, height: 24) }

    /// Eigenes Feld-Design, während der Aufnahme mit Rand in Akzentfarbe.
    override func draw(_ dirtyRect: NSRect) {
        // Fokusrahmen wie GControl: Aufnahme oder Tastaturfokus färben den Rand in Akzentfarbe
        GStyle.drawField(bounds, hover: hovering ? 1 : 0, focused: isRecording || window?.firstResponder === self)
        let color = conflict ? GStyle.off : isRecording ? GStyle.accent : GStyle.text
        let font = conflict ? NSFont.systemFont(ofSize: 12.5, weight: .medium) : NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                 withAttributes: attrs)
    }

    private func updateTitle() {
        let raw = ConfigStore.shared.config[keyPath: keyPath]
        title = conflict ? S("hotkey.taken") : isRecording ? "…" : (HotKeySpec.parse(raw)?.display ?? raw)
    }

    /// Config-Feld des anderen Hotkeys.
    private var otherKeyPath: WritableKeyPath<GibbyConfig, String> {
        keyPath == \GibbyConfig.hotkey ? \.clipboard.hotkey : \.hotkey
    }

    @objc private func start() {
        conflict = false
        isRecording = true
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        Tooltip.focus(self, false)
        isRecording = false
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if isRecording { _ = record(event) }
        else if [49, 36, 76].contains(event.keyCode) { start() }
        else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        isRecording ? record(event) : super.performKeyEquivalent(with: event)
    }

    /// Verarbeitet einen Tastendruck während der Aufnahme. Unvollständige Kombinationen werden ignoriert.
    func record(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == UInt16(kVK_Escape) {
            isRecording = false
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var parts: [String] = []
        if flags.contains(.control) { parts.append("ctrl") }
        if flags.contains(.option) { parts.append("option") }
        if flags.contains(.shift) { parts.append("shift") }
        if flags.contains(.command) { parts.append("cmd") }
        guard !flags.isDisjoint(with: [.control, .option, .command]),
              let key = Self.keyNames[event.keyCode] else {
            NSSound.beep()
            return true
        }
        // Cmd + einzelne Taste (Cmd+C, Cmd+Q …) gehört den Apps: „Schon belegt“
        guard HotKeyRules.isAllowed(modifiers: Set(parts), key: key) else {
            isRecording = false
            showConflict()
            return true
        }
        let value = (parts + [key]).joined(separator: "+")
        guard let spec = HotKeySpec.parse(value) else { return true }
        isRecording = false
        if let other = HotKeySpec.parse(ConfigStore.shared.config[keyPath: otherKeyPath]),
           other.keyCode == spec.keyCode, other.modifiers == spec.modifiers {
            showConflict()
            return true
        }
        let kp = keyPath
        ConfigStore.shared.update { $0[keyPath: kp] = value }
        return true
    }

    /// Ton, „Schon belegt“ für 1,5 s im Feld (auch für VoiceOver angesagt), danach wieder die alte Kombination.
    private func showConflict() {
        NSSound.beep()
        conflict = true
        conflictToken += 1
        let token = conflictToken
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: S("hotkey.taken"), .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.conflictToken == token else { return }
            self.conflict = false
        }
    }
}
