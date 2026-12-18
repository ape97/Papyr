import AppKit
import PDFKit

struct TextStyle {
    var font: NSFont
    var color: NSColor
    var displayName: String { "\(font.displayName ?? font.fontName) · \(Int(font.pointSize.rounded())) pt" }
}

/// Finds the font, size and colour a page uses, so new or edited text blends in.
enum FontMatcher {
    static let fallback = TextStyle(font: NSFont.systemFont(ofSize: 12), color: .black)

    static func style(of selection: PDFSelection) -> TextStyle? {
        guard let attributed = selection.attributedString, attributed.length > 0 else { return nil }
        // Pick the run covering the most characters (the body face, not a stray first glyph).
        var best: (len: Int, font: NSFont, color: NSColor?)?
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attrs, range, _ in
            guard let f = attrs[.font] as? NSFont else { return }
            if best == nil || range.length > best!.len {
                best = (range.length, f, attrs[.foregroundColor] as? NSColor)
            }
        }
        guard let best else { return nil }
        return TextStyle(font: resolve(best.font), color: best.color ?? .black)
    }

    /// Style of the text line at (or nearest to) a page point.
    static func style(near point: CGPoint, on page: PDFPage, maxDistance: CGFloat = 80) -> TextStyle? {
        if let sel = page.selectionForLine(at: point), let s = style(of: sel) { return s }
        var best: (d: CGFloat, style: TextStyle)?
        for dy in stride(from: CGFloat(-maxDistance), through: maxDistance, by: 8) {
            for dx in [CGFloat(0), -40, 40, -120, 120] {
                let p = CGPoint(x: point.x + dx, y: point.y + dy)
                guard let sel = page.selectionForLine(at: p), let s = style(of: sel) else { continue }
                let d = hypot(dx, dy)
                if best == nil || d < best!.d { best = (d, s) }
            }
        }
        return best?.style
    }

    /// Map PDF/subset names to an installed font, keeping weight and slant.
    static func resolve(_ font: NSFont) -> NSFont {
        var name = font.fontName
        if name.count > 7, name[name.index(name.startIndex, offsetBy: 6)] == "+" { name = String(name.dropFirst(7)) }
        if let f = NSFont(name: name, size: font.pointSize) { return f }
        let lower = name.lowercased()
        var traits: NSFontTraitMask = []
        if lower.contains("bold") || lower.contains("black") || lower.contains("heavy") { traits.insert(.boldFontMask) }
        if lower.contains("italic") || lower.contains("oblique") { traits.insert(.italicFontMask) }
        let family = name.split(separator: "-").first.map(String.init) ?? name
        let manager = NSFontManager.shared
        for candidate in [family, font.familyName ?? family] {
            if let f = manager.font(withFamily: candidate, traits: traits, weight: 5, size: font.pointSize) { return f }
        }
        return font
    }
}
