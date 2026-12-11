// A stand-in for a game in exclusive fullscreen, for trying #216 by hand. It covers the main display, then quits
// by itself, so nothing stays stuck. Click it so it is frontmost, then press ⌘Tab: the picked window should come forward.
//
//   swiftc tools/display-holder/holder.swift -o build/display-holder/holder
//   build/display-holder/holder capture|shield|float|overlay [seconds, default 20]
//
// capture: captures the display and draws at the shielding level, like an SDL game in exclusive fullscreen.
//          Like a game, it lets go of the display when hidden and takes it back when shown again. A process that
//          keeps its capture while hidden keeps the display black, and no window switcher can get past that.
// shield:  a borderless window at the shielding level, no capture.
// float:   a borderless floating window over the whole display.
// overlay: a click-through dimmer from an accessory app. Switch must leave this one alone.
import AppKit

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "shield"
let seconds = args.count > 2 ? Double(args[2]) ?? 20 : 20
guard ["capture", "shield", "float", "overlay"].contains(mode) else {
    FileHandle.standardError.write(Data("usage: holder capture|shield|float|overlay [seconds]\n".utf8))
    exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(mode == "overlay" ? .accessory : .regular)
let display = CGMainDisplayID()
if mode == "capture", CGDisplayCapture(display) != .success {
    FileHandle.standardError.write(Data("Could not capture the display.\n".utf8))
    exit(1)
}

let screen = NSScreen.screens[0]
let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
window.isOpaque = false
window.backgroundColor = NSColor.black.withAlphaComponent(mode == "overlay" ? 0.3 : 0.85)
window.ignoresMouseEvents = mode == "overlay"
window.level = mode == "float" ? .floating : NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
if mode != "overlay" {
    let label = NSTextField(labelWithString: "Test game (\(mode)) holding this display for \(Int(seconds)) s. Press ⌘Tab.")
    label.font = .systemFont(ofSize: 24, weight: .medium)
    label.textColor = .white
    label.sizeToFit()
    label.setFrameOrigin(NSPoint(x: (screen.frame.width - label.frame.width) / 2, y: screen.frame.height / 2))
    window.contentView?.addSubview(label)
}
window.orderFrontRegardless()
if mode == "capture" {
    NotificationCenter.default.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { _ in
        CGDisplayRelease(display)
        print("hidden: released the display")
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { _ in
        print(CGDisplayCapture(display) == .success ? "shown: captured the display again" : "shown: could not capture the display")
    }
}
app.activate()
print("holder \(mode), pid \(ProcessInfo.processInfo.processIdentifier), quits in \(Int(seconds)) s")

DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
    if mode == "capture", !app.isHidden { CGDisplayRelease(display) }
    exit(0)
}
app.run()
