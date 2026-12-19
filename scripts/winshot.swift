// Prints the window id of an on-screen window owned by the given app; optional 2nd arg: part of the window title.
import CoreGraphics
import Foundation
let name = CommandLine.arguments.dropFirst().first ?? "Papyr"
let title = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == name && (w[kCGWindowLayer as String] as? Int) == 0 {
    if let title, !((w[kCGWindowName as String] as? String) ?? "").contains(title) { continue }
    print(w[kCGWindowNumber as String] as! Int); break
}
