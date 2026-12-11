import AppKit
import Carbon.HIToolbox
import SwiftUI

struct KeyRecorderField: NSViewRepresentable {
    let binding: HotkeyBinding?
    /// Returns false when the binding is rejected, so the field keeps showing the saved one (#192).
    let onCapture: (HotkeyBinding) -> Bool
    /// Called when recording can't start, which happens while Accessibility is off.
    var onUnavailable: () -> Void = {}
    var accent: Color
    var accessibilityName: String

    func makeNSView(context: Context) -> KeyRecorderNSView {
        let v = KeyRecorderNSView()
        v.binding = binding
        v.onCapture = onCapture
        v.onUnavailable = onUnavailable
        v.accentNSColor = NSColor(accent)
        v.setAccessibilityLabel(accessibilityName)
        return v
    }

    func updateNSView(_ view: KeyRecorderNSView, context: Context) {
        if view.binding != binding {
            view.binding = binding
        }
        view.onCapture = onCapture
        view.onUnavailable = onUnavailable
        view.accentNSColor = NSColor(accent)
    }
}

extension Notification.Name {
    static let switchRecorderBegan = Notification.Name("com.sanyamgarg.switch.recorderBegan")
    static let switchRecorderEnded = Notification.Name("com.sanyamgarg.switch.recorderEnded")
}

final class KeyRecorderNSView: NSView {
    var onCapture: ((HotkeyBinding) -> Bool)?
    var onUnavailable: (() -> Void)?
    var accentNSColor: NSColor = .controlAccentColor { didSet { redraw() } }
    private let label = NSTextField(labelWithString: "")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var resignToken: NSObjectProtocol?
    private var recording = false { didSet { redraw() } }

    var binding: HotkeyBinding? {
        didSet { redraw() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor

        label.alignment = .center
        label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // Like a standard button: Tab reaches it only with Full Keyboard Access, so opening Settings
    // doesn't put the focus ring on the first shortcut, where Return would start recording.
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func mouseDown(with event: NSEvent) {
        if recording { stopRecording() } else { startRecording() }
    }

    // Space or Return starts recording, like pressing a button, for Full Keyboard Access.
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock]).isEmpty
        if !recording, plain, [kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
            startRecording()
        } else {
            super.keyDown(with: event)
        }
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityValue() -> Any? { label.stringValue }
    override func accessibilityPerformPress() -> Bool {
        if recording { stopRecording() } else { startRecording() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        stopRecording()
        return super.resignFirstResponder()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopRecording() } else { redraw() }
    }

    // Through stopRecording so Ended is posted; otherwise the hotkeys stay suspended.
    deinit { stopRecording() }

    // NSEvent local monitors never see Cmd+Tab (system app switcher grabs it upstream).
    // Session tap at head fires first, swallows. keyDown only: modifier edges must reach everyone else (#211).
    private func startRecording() {
        recording = true
        window?.makeFirstResponder(self)
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<KeyRecorderNSView>.fromOpaque(info).takeUnretainedValue().capture(type, event)
        }, userInfo: info) else {
            recording = false
            NSSound.beep()
            onUnavailable?()
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = src
        if let win = window {
            resignToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: win, queue: .main
            ) { [weak self] _ in
                self?.stopRecording()
            }
        }
        NotificationCenter.default.post(name: .switchRecorderBegan, object: nil)
    }

    private func stopRecording() {
        let wasRecording = eventTap != nil || recording
        teardownTap()
        recording = false
        if wasRecording {
            NotificationCenter.default.post(name: .switchRecorderEnded, object: nil)
        }
    }

    private func teardownTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let src = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .commonModes) }
        eventTap = nil
        runLoopSource = nil
        if let resignToken { NotificationCenter.default.removeObserver(resignToken) }
        resignToken = nil
    }

    fileprivate func capture(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard type == .keyDown else { return Unmanaged.passUnretained(event) }
        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let held = event.flags.intersection(.primaryModifiers)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Bare Esc cancels; Esc with a modifier is a recordable combo (#116).
            if kc != CGKeyCode(kVK_Escape) || !held.isEmpty {
                let b = HotkeyBinding(keyCode: UInt16(kc), modifiersRaw: held.rawValue)
                if self.onCapture?(b) == true { self.binding = b }
            }
            self.stopRecording()
        }
        return nil
    }

    // Layer colors are resolved when set, so a Theme unlike macOS's would keep the other mode's colors without this.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    private func redraw() {
        effectiveAppearance.performAsCurrentDrawingAppearance { self.applyColors() }
    }

    private func applyColors() {
        if recording {
            label.stringValue = "Press a key…"
            label.textColor = .secondaryLabelColor
            layer?.borderColor = accentNSColor.cgColor
            layer?.backgroundColor = accentNSColor.withAlphaComponent(0.10).cgColor
        } else {
            if let binding {
                label.stringValue = binding.displayString
                label.textColor = .labelColor
            } else {
                label.stringValue = "Not set"
                label.textColor = .tertiaryLabelColor
            }
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
        }
    }
}
