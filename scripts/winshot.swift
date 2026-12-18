// Prints the window id of the first on-screen window owned by the given app name; used for window-only screenshots.
import CoreGraphics
import Foundation
let name = CommandLine.arguments.dropFirst().first ?? "Papyr"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == name && (w[kCGWindowLayer as String] as? Int) == 0 {
    print(w[kCGWindowNumber as String] as! Int); break
}
