import CoreGraphics
import Foundation
import AppKit
// drive <cmd> ...: win | click x y [clicks] | drag x1 y1 x2 y2 [opt] | key code [flags]  (screen points, events go to the Papyr process only)
func papyr() -> (pid: pid_t, win: [String: Any])? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerName as String] as? String) == "Papyr" && (w[kCGWindowLayer as String] as? Int) == 0 {
        return (pid_t(w[kCGWindowOwnerPID as String] as! Int), w)
    }
    return nil
}
guard let (pid, win) = papyr() else { print("no window"); exit(1) }
let b = win[kCGWindowBounds as String] as! [String: CGFloat]
let a = CommandLine.arguments
func mouse(_ type: CGEventType, _ p: CGPoint, clicks: Int64 = 1, flags: CGEventFlags = []) {
    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
    e.setIntegerValueField(.mouseEventClickState, value: clicks); e.flags = flags
    e.post(tap: .cghidEventTap)
}
func pause(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
let saved = CGEvent(source: nil)!.location
defer { CGWarpMouseCursorPosition(saved) }
switch a[1] {
case "win": print(win[kCGWindowNumber as String]!, b["X"]!, b["Y"]!, b["Width"]!, b["Height"]!, pid)
case "click":
    let p = CGPoint(x: b["X"]! + Double(a[2])!, y: b["Y"]! + Double(a[3])!); let n = a.count > 4 ? Int64(a[4])! : 1
    for i in 1...n { mouse(.leftMouseDown, p, clicks: Int64(i)); pause(0.05); mouse(.leftMouseUp, p, clicks: Int64(i)); pause(0.08) }
case "drag":
    let p1 = CGPoint(x: b["X"]! + Double(a[2])!, y: b["Y"]! + Double(a[3])!), p2 = CGPoint(x: b["X"]! + Double(a[4])!, y: b["Y"]! + Double(a[5])!)
    let fl: CGEventFlags = a.count > 6 && a[6] == "opt" ? .maskAlternate : []
    mouse(.leftMouseDown, p1, flags: fl); pause(0.1)
    for i in 1...12 { let t = Double(i) / 12; mouse(.leftMouseDragged, CGPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t), flags: fl); pause(0.03) }
    mouse(.leftMouseUp, p2, flags: fl); pause(0.2)
case "key":
    let code = CGKeyCode(a[2])!; let fl: CGEventFlags = a.count > 3 && a[3] == "cmd" ? .maskCommand : []
    for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!; e.flags = fl; e.post(tap: .cghidEventTap); pause(0.05) }
default: print("?")
}
