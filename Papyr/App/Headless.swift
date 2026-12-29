import AppKit
import SwiftUI
import ObjectiveC

/// Entry point. Test runs must not be seen or heard on the Mac they run on: no Dock icon, no activation, no window on
/// screen, no beep. Self-test therefore runs in a plain NSApplication without the SwiftUI scenes. `PAPYR_ONSCREEN=1`
/// runs it inside the real app with windows. Demo and benchmark runs need windows and screen recording, so they refuse
/// to start without that variable.
@main
enum Launch {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        if Headless.active { Headless.runSelfTest() }
        if (env["PAPYR_DEMO"] != nil || env["PAPYR_BENCH"] != nil) && env["PAPYR_ONSCREEN"] == nil {
            print("demo/bench shows windows and takes the screen: set PAPYR_ONSCREEN=1 when nobody is using the Mac")
            exit(2)
        }
        PapyrApp.main()
    }
}

enum Headless {
    static var active: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["PAPYR_SELFTEST"] != nil && env["PAPYR_ONSCREEN"] == nil
    }

    static func beep() { if !active { NSSound.beep() } }

    static func runSelfTest() -> Never {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            keepWindowsOffScreen()
            let delegate = SelfTestDelegate()
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        }
        exit(1)
    }

    /// Every way a window, sheet or popover gets onto the screen does nothing; views still lay out and draw offscreen.
    private static func keepWindowsOffScreen() {
        func replace(_ cls: AnyClass, _ name: String, _ block: Any) {
            guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)) else { return }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }
        let plain: @convention(block) (AnyObject) -> Void = { _ in }
        let sender: @convention(block) (AnyObject, AnyObject?) -> Void = { _, _ in }
        let relative: @convention(block) (AnyObject, Int, Int) -> Void = { _, _, _ in }
        let sheet: @convention(block) (AnyObject, AnyObject, AnyObject?) -> Void = { _, _, _ in }
        let popover: @convention(block) (AnyObject, NSRect, NSView, UInt) -> Void = { _, _, _, _ in }
        replace(NSWindow.self, "orderFrontRegardless", plain)
        replace(NSWindow.self, "orderFront:", sender)
        replace(NSWindow.self, "orderBack:", sender)
        replace(NSWindow.self, "makeKeyAndOrderFront:", sender)
        replace(NSWindow.self, "orderWindow:relativeTo:", relative)
        replace(NSWindow.self, "beginSheet:completionHandler:", sheet)
        replace(NSWindow.self, "beginCriticalSheet:completionHandler:", sheet)
        replace(NSPopover.self, "showRelativeToRect:ofView:preferredEdge:", popover)
    }
}

private final class SelfTestDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { SelfTest.run() }
}
