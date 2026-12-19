import Foundation

/// "1 page" / "3 pages": the strings are plain English, so plurals are handled here.
func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    "\(n) \(n == 1 ? one : (many ?? one + "s"))"
}
