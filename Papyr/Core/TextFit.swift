import AppKit
import PDFKit
import CoreText

/// Fonts a page really uses, read from its resources. Embedded faces load as they are (subsets included),
/// so retyped text uses the document's own glyphs; non-embedded ones resolve to an installed font by name.
/// PDFKit's attributed strings report Helvetica for every font that is not installed, which is why this exists.
enum PageFonts {
    struct Face { var name: String; var descriptor: CTFontDescriptor; var embedded: Bool }
    private final class Box { let faces: [Face]; init(_ f: [Face]) { faces = f } }
    private static let cache = NSMapTable<PDFPage, Box>.weakToStrongObjects()

    static func faces(on page: PDFPage) -> [Face] {
        if let hit = cache.object(forKey: page) { return hit.faces }
        var dicts: [CGPDFDictionaryRef] = []
        if let dict = page.pageRef?.dictionary { collect(resources(of: dict), into: &dicts, depth: 0) }
        var seen = Set<String>(), out: [Face] = []
        for d in dicts {
            for f in faces(d) where seen.insert(f.name + (f.embedded ? "*" : "")).inserted { out.append(f) }
        }
        cache.setObject(Box(out), forKey: page)
        return out
    }

    private static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page
        for _ in 0..<16 {                                   // Resources may be inherited from the page tree
            guard let cur = node else { return nil }
            var r: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(cur, "Resources", &r) { return r }
            var p: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(cur, "Parent", &p) ? p : nil
        }
        return nil
    }

    private static func collect(_ res: CGPDFDictionaryRef?, into list: inout [CGPDFDictionaryRef], depth: Int) {
        guard let res, depth < 3 else { return }
        var found: [CGPDFDictionaryRef] = [], forms: [CGPDFDictionaryRef] = []
        var fd: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "Font", &fd), let fonts = fd {
            CGPDFDictionaryApplyBlock(fonts, { _, obj, _ in
                var d: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(obj, .dictionary, &d), let d { found.append(d) }
                return true
            }, nil)
        }
        var xd: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(res, "XObject", &xd), let xs = xd {       // text inside form XObjects
            CGPDFDictionaryApplyBlock(xs, { _, obj, _ in
                var s: CGPDFStreamRef?, sub: UnsafePointer<CChar>?, r: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(obj, .stream, &s), let s, let sd = CGPDFStreamGetDictionary(s),
                   CGPDFDictionaryGetName(sd, "Subtype", &sub), let sub, String(cString: sub) == "Form",
                   CGPDFDictionaryGetDictionary(sd, "Resources", &r), let r { forms.append(r) }
                return true
            }, nil)
        }
        list += found
        for f in forms { collect(f, into: &list, depth: depth + 1) }
    }

    /// The embedded face (if any) plus the installed font of the same name (full glyph coverage).
    private static func faces(_ font: CGPDFDictionaryRef) -> [Face] {
        var raw: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &raw), let raw else { return [] }
        let base = FontMatcher.stripSubset(String(cString: raw))
        var out: [Face] = []
        var target = font
        var arr: CGPDFArrayRef?, dd: CGPDFDictionaryRef?
        if CGPDFDictionaryGetArray(font, "DescendantFonts", &arr), let arr, CGPDFArrayGetDictionary(arr, 0, &dd), let dd { target = dd }
        var desc: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(target, "FontDescriptor", &desc), let desc {
            for key in ["FontFile2", "FontFile3", "FontFile"] {
                var st: CGPDFStreamRef?
                guard CGPDFDictionaryGetStream(desc, key, &st), let st else { continue }
                var fmt = CGPDFDataFormat.raw
                if let data = CGPDFStreamCopyData(st, &fmt), let d = CTFontManagerCreateFontDescriptorFromData(data) {
                    out.append(Face(name: base, descriptor: d, embedded: true)); break
                }
            }
        }
        if let f = FontMatcher.installed(base, size: 12) { out.append(Face(name: base, descriptor: f.fontDescriptor as CTFontDescriptor, embedded: false)) }
        return out
    }
}

/// The measured look of one line of page text: face, size, tracking, baseline and ink colour, found by rendering
/// candidates over the covered original and keeping the closest one.
struct LineFit {
    var text: String
    var style: TextStyle
    var kern: CGFloat               // extra advance after each character, pt
    var origin: CGPoint             // start of the baseline, page space
    var cover: CGRect               // patch that hides the original glyphs
    var background: NSColor
    var score: Double               // mean grey difference retyped vs. original, 0 = identical
    var angle = 0                   // baseline direction in page space: 0, 90, 180, 270 (rotated pages)

    /// Font for new text: the measured face if it has all glyphs, otherwise an installed look-alike.
    func font(for text: String) -> NSFont {
        if GlyphRun.covers(style.font, text) { return style.font }
        return FontMatcher.installedLookalike(style.font)
    }
}

enum LineFitter {
    private static let scale: CGFloat = 2

    static func fit(_ sel: PDFSelection, on page: PDFPage) -> LineFit? {
        guard let text = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let pageRect = sel.bounds(for: page)
        guard pageRect.width > 0.5, pageRect.height > 0.5 else { return nil }
        let attr = FontMatcher.style(of: sel) ?? FontMatcher.fallback
        let bg = PageSampler.backgroundColor(page: page, rect: pageRect)
        // Work in "line space", where the baseline runs left to right
        let angle = direction(sel, on: page), toPage = rotation(angle)
        let rect = pageRect.applying(toPage.inverted())
        let region = rect.insetBy(dx: -4, dy: -4)
        guard let raster = PageSampler.raster(page: page, rect: region, scale: scale, transform: toPage) else { return nil }
        let w = raster.w, h = raster.h
        let bgL = luminance(bg)
        var orig = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            orig[i] = UInt8(min(255, (Int(raster.data[o]) * 299 + Int(raster.data[o + 1]) * 587 + Int(raster.data[o + 2]) * 114) / 1000))
        }

        // Ink box and colour of the original line
        func px(_ p: CGPoint) -> (Int, Int) { (Int((p.x - region.minX) * scale), Int((region.maxY - p.y) * scale)) }
        let (cx0, cy1) = px(CGPoint(x: rect.minX - 1, y: rect.minY - rect.height * 0.12))
        let (cx1, cy0) = px(CGPoint(x: rect.maxX + 1, y: rect.maxY + 1))
        var ix0 = Int.max, ix1 = -1, iy0 = Int.max, iy1 = -1, maxD = 0
        let ys = max(cy0, 0)..<min(cy1, h), xs = max(cx0, 0)..<min(cx1, w)
        for y in ys {
            var row = 0, first = Int.max, last = -1
            for x in xs {
                let d = abs(Int(orig[y * w + x]) - bgL)
                maxD = max(maxD, d)
                if d > 90 { row += 1; first = min(first, x); last = max(last, x) }
            }
            // rows inked across nearly the whole line are rules/underlines, not glyphs
            guard row > 0, row < xs.count * 85 / 100 else { continue }
            ix0 = min(ix0, first); ix1 = max(ix1, last); iy0 = min(iy0, y); iy1 = max(iy1, y)
        }
        guard ix1 >= ix0, iy1 >= iy0 else { return nil }
        let ink = CGRect(x: region.minX + CGFloat(ix0) / scale, y: region.maxY - CGFloat(iy1 + 1) / scale,
                         width: CGFloat(ix1 - ix0 + 1) / scale, height: CGFloat(iy1 - iy0 + 1) / scale)
        var color = attr.color
        var sum = (0, 0, 0, 0)
        for y in iy0...iy1 {
            for x in ix0...ix1 where abs(Int(orig[y * w + x]) - bgL) >= maxD * 85 / 100 {
                let o = (y * w + x) * 4
                sum = (sum.0 + Int(raster.data[o]), sum.1 + Int(raster.data[o + 1]), sum.2 + Int(raster.data[o + 2]), sum.3 + 1)
            }
        }
        if sum.3 > 0 { color = NSColor(srgbRed: CGFloat(sum.0 / sum.3) / 255, green: CGFloat(sum.1 / sum.3) / 255, blue: CGFloat(sum.2 / sum.3) / 255, alpha: 1) }

        let cover = ink.insetBy(dx: -1.2, dy: -1.2)

        // Original with the cover patch applied: every candidate is drawn on top of this
        var base = orig
        let (bx0, by1) = px(CGPoint(x: cover.minX, y: cover.minY)), (bx1, by0) = px(CGPoint(x: cover.maxX, y: cover.maxY))
        for y in max(by0, 0)..<min(by1, h) { for x in max(bx0, 0)..<min(bx1, w) { base[y * w + x] = UInt8(bgL) } }

        let n = CGFloat(max(text.count - 1, 1))
        let size0 = attr.font.pointSize
        var best: LineFit?
        for desc in candidates(page: page, attr: attr.font) {
            let f0 = CTFontCreateWithFontDescriptor(desc, size0, nil)
            guard let r0 = GlyphRun(text, font: f0, color: color, kern: 0) else { continue }
            let g0 = r0.bounds
            guard g0.width > 0, g0.height > 0 else { continue }
            var sizes = [size0]
            for r in [ink.height / g0.height, ink.width / g0.width] where abs(r - 1) > 0.06 && (0.4...2.5).contains(r) {
                if !sizes.contains(where: { abs($0 / (size0 * r) - 1) < 0.03 }) { sizes.append(size0 * r) }
            }
            for s in sizes {
                let k = s / size0
                let font = CTFontCreateWithFontDescriptor(desc, s, nil)
                let kern = text.count > 1 ? (ink.width - g0.width * k) / n : 0
                guard abs(kern) <= s * 0.25 else { continue }
                var o = CGPoint(x: ink.minX - g0.minX * k, y: ink.minY - g0.minY * k)
                guard let ln = GlyphRun(text, font: font, color: color, kern: kern) else { continue }
                func score(_ p: CGPoint) -> Double { render(ln, at: p, base: base, orig: orig, w: w, h: h, region: region) }
                var sc = score(o)
                for step in [s * 0.12, s * 0.06, s * 0.03, s * 0.015, 0.25] {   // hill-climb baseline, then x
                    var moved = true
                    while moved {
                        moved = false
                        for d in [-step, step] { let p = CGPoint(x: o.x, y: o.y + d); let v = score(p); if v < sc { sc = v; o = p; moved = true } }
                    }
                }
                for step in [CGFloat(0.5), 0.25, 0.12] {
                    var moved = true
                    while moved {
                        moved = false
                        for d in [-step, step] { let p = CGPoint(x: o.x + d, y: o.y); let v = score(p); if v < sc { sc = v; o = p; moved = true } }
                    }
                }
                if best == nil || sc < best!.score {
                    best = LineFit(text: text, style: TextStyle(font: font as NSFont, color: color), kern: kern, origin: o.applying(toPage),
                                   cover: cover.applying(toPage), background: bg, score: sc, angle: angle)
                }
            }
        }
        return best
    }

    /// Exact rotation for multiples of 90 degrees (line space -> page space).
    static func rotation(_ angle: Int) -> CGAffineTransform {
        switch (angle % 360 + 360) % 360 {
        case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        default: .identity
        }
    }

    /// Direction of the text in page space, from the first to the last character (rotated pages draw text sideways).
    static func direction(_ sel: PDFSelection, on page: PDFPage) -> Int {
        guard sel.numberOfTextRanges(on: page) > 0 else { return 0 }
        let r = sel.range(at: 0, on: page)
        var centers: [CGPoint] = []
        for i in r.location..<NSMaxRange(r) {
            guard let s = page.selection(for: NSRange(location: i, length: 1)), let t = s.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let b = s.bounds(for: page)
            centers.append(CGPoint(x: b.midX, y: b.midY))
            if centers.count > 1, i > r.location + 2 { break }
        }
        guard let a = centers.first, let b = centers.last, centers.count > 1 else { return 0 }
        let dx = b.x - a.x, dy = b.y - a.y
        // right-to-left scripts run backwards in logical order: that is not upside-down text
        let rtl = (sel.string ?? "").unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFF).contains($0.value) }
        if abs(dy) > abs(dx) * 1.5 { return (dy > 0) != rtl ? 90 : 270 }
        return (dx < 0) != rtl ? 180 : 0
    }

    /// PDFKit joins text at the same height across columns, cells and labels into one "line". Split it at wide gaps
    /// and baseline jumps and return the piece under `point` (the first piece without one).
    static func segment(_ sel: PDFSelection, on page: PDFPage, near point: CGPoint? = nil) -> PDFSelection {
        guard direction(sel, on: page) == 0 else { return sel }
        guard sel.numberOfTextRanges(on: page) > 0, let all = page.string as NSString? else { return sel }
        // Selection ranges may be offset against page.string: locate the selected text itself near the range.
        guard let text = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return sel }
        let r0 = sel.range(at: 0, on: page)
        let window = NSRange(location: max(r0.location - 4, 0), length: min(text.utf16.count + 8, all.length - max(r0.location - 4, 0)))
        let found = window.length > 0 ? all.range(of: text, options: [], range: window) : NSRange(location: NSNotFound, length: 0)
        guard found.location != NSNotFound else { return sel }
        var idx: [Int] = []
        for i in found.location..<NSMaxRange(found) where !(Character(UnicodeScalar(all.character(at: i)) ?? " ").isWhitespace) { idx.append(i) }
        guard idx.count > 1 else { return sel }
        // page.characterBounds(at:) can be offset against page.string; one-character selections index like it.
        func box(_ i: Int) -> CGRect { page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .zero }
        var pieces: [[Int]] = [[idx[0]]]
        var prev = box(idx[0]), tall = prev, maxH = max(prev.height, 1)
        for i in idx.dropFirst() {
            let b = box(i)
            let h = max(prev.height, b.height, maxH * 0.7, 1)
            let gap = b.minX - prev.maxX
            let isTall = b.height >= maxH * 0.6
            let jump = isTall && abs(b.minY - tall.minY) > max(tall.height, b.height) * 0.45
            if gap > h * 1.1 || gap < -h * 0.5 || jump {
                pieces.append([i]); maxH = max(b.height, 1); tall = b
            } else {
                pieces[pieces.count - 1].append(i)
                maxH = max(maxH, b.height)
                if isTall { tall = b }
            }
            prev = b
        }
        guard pieces.count > 1 else { return sel }
        let bounds = pieces.map { p in p.reduce(CGRect.null) { $0.union(box($1)) } }
        var pick = 0
        if let point {
            pick = bounds.indices.min { abs(bounds[$0].insetBy(dx: -2, dy: -2).contains(point) ? 0 : hypot(bounds[$0].midX - point.x, bounds[$0].midY - point.y))
                < abs(bounds[$1].insetBy(dx: -2, dy: -2).contains(point) ? 0 : hypot(bounds[$1].midX - point.x, bounds[$1].midY - point.y)) } ?? 0
        }
        let p = pieces[pick]
        let want = all.substring(with: NSRange(location: p.first!, length: p.last! - p.first! + 1))
        // selection(for: NSRange) does not index exactly like page.string on every page: verify the text
        for o in [0, 1, -1] where p.first! + o >= 0 {
            for extra in [0, 1, -1] {
                let len = p.last! - p.first! + 1 + extra
                if let s = page.selection(for: NSRange(location: p.first! + o, length: len)),
                   s.string?.trimmingCharacters(in: .whitespacesAndNewlines) == want { return s }
            }
        }
        return sel
    }

    private static func candidates(page: PDFPage, attr: NSFont) -> [CTFontDescriptor] {
        var list = PageFonts.faces(on: page).map(\.descriptor)
        list.append(FontMatcher.resolve(attr).fontDescriptor as CTFontDescriptor)
        if let bold = NSFontManager.shared.convert(FontMatcher.resolve(attr), toHaveTrait: .boldFontMask) as NSFont? { list.append(bold.fontDescriptor as CTFontDescriptor) }
        return list
    }

    private static func render(_ run: GlyphRun, at origin: CGPoint, base: [UInt8], orig: [UInt8], w: Int, h: Int, region: CGRect) -> Double {
        var buf = base
        let total: Int = buf.withUnsafeMutableBytes { ptr -> Int in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return Int.max }
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -region.minX, y: -region.minY)
            run.draw(in: ctx, at: origin)
            return 0
        }
        guard total == 0 else { return .infinity }
        var sum = 0
        for i in 0..<(w * h) { sum += abs(Int(buf[i]) - Int(orig[i])) }
        return Double(sum) / Double(w * h) / 255
    }

    static func luminance(_ c: NSColor) -> Int {
        guard let s = c.usingColorSpace(.sRGB) else { return 0 }
        return Int((s.redComponent * 0.299 + s.greenComponent * 0.587 + s.blueComponent * 0.114) * 255)
    }
}

/// Text in one font as positioned glyphs: through CoreText when the font maps the characters, otherwise by glyph
/// name, because embedded subset fonts often carry no Unicode table. Nil when a glyph is missing.
struct GlyphRun {
    let font: CTFont
    let color: NSColor
    private var line: CTLine?
    private var glyphs: [CGGlyph] = []
    private var positions: [CGPoint] = []
    private(set) var advance: CGFloat = 0
    private(set) var bounds: CGRect = .zero          // glyph ink relative to the baseline start

    /// Characters the font lacks (symbols, emoji, other scripts) come from the system's fallback fonts.
    init(_ text: String, substituting font: CTFont, color: NSColor, kern: CGFloat) {
        self.font = font; self.color = color
        layOut(text, kern: kern)
    }

    init?(_ text: String, font: CTFont, color: NSColor, kern: CGFloat) {
        self.font = font; self.color = color
        if FontMatcher.covers(font as NSFont, text) {
            layOut(text, kern: kern)
            return
        }
        var gs: [CGGlyph] = []
        for c in text {
            let g = Self.glyph(for: c, in: font)
            if g == 0 { return nil }
            gs.append(g)
        }
        var adv = [CGSize](repeating: .zero, count: gs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, gs, &adv, gs.count)
        var rects = [CGRect](repeating: .zero, count: gs.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, gs, &rects, gs.count)
        var x: CGFloat = 0, ink = CGRect.null
        for i in gs.indices {
            positions.append(CGPoint(x: x, y: 0))
            if !rects[i].isEmpty { ink = ink.union(rects[i].offsetBy(dx: x, dy: 0)) }
            x += adv[i].width + kern
        }
        glyphs = gs; advance = x; bounds = ink.isNull ? .zero : ink
    }

    private mutating func layOut(_ text: String, kern: CGFloat) {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor]
        if kern != 0 { attrs[.kern] = kern }
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        line = l
        advance = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        bounds = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
    }

    func draw(in ctx: CGContext, at origin: CGPoint) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        if let line {
            ctx.textPosition = origin
            CTLineDraw(line, ctx)
        } else {
            ctx.setFillColor(color.cgColor)
            ctx.translateBy(x: origin.x, y: origin.y)
            CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, ctx)
        }
        ctx.restoreGState()
    }

    static func covers(_ font: NSFont, _ text: String) -> Bool {
        FontMatcher.covers(font, text) || text.allSatisfy { glyph(for: $0, in: font as CTFont) != 0 }
    }

    private static let names: [Character: String] = [
        " ": "space", ",": "comma", ".": "period", "-": "hyphen", ":": "colon", ";": "semicolon", "/": "slash",
        "(": "parenleft", ")": "parenright", "[": "bracketleft", "]": "bracketright", "&": "ampersand", "'": "quotesingle",
        "\"": "quotedbl", "!": "exclam", "?": "question", "@": "at", "%": "percent", "+": "plus", "=": "equal",
        "*": "asterisk", "#": "numbersign", "_": "underscore", "$": "dollar", "€": "Euro", "§": "section", "°": "degree",
        "–": "endash", "—": "emdash", "’": "quoteright", "‘": "quoteleft", "“": "quotedblleft", "”": "quotedblright",
        "„": "quotedblbase", "‚": "quotesinglbase", "«": "guillemotleft", "»": "guillemotright", "•": "bullet",
        "…": "ellipsis", "ß": "germandbls", "<": "less", ">": "greater", "|": "bar", "©": "copyright", "®": "registered",
        "0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six", "7": "seven", "8": "eight", "9": "nine",
    ]
    private static let accents: [Unicode.Scalar: String] = [
        "\u{0308}": "dieresis", "\u{0301}": "acute", "\u{0300}": "grave", "\u{0302}": "circumflex", "\u{0303}": "tilde",
        "\u{030A}": "ring", "\u{0327}": "cedilla", "\u{030C}": "caron",
    ]

    /// Glyph for a character via the font's Unicode table, else via standard PostScript glyph names.
    static func glyph(for c: Character, in font: CTFont) -> CGGlyph {
        let u = Array(String(c).utf16)
        var g = [CGGlyph](repeating: 0, count: u.count)
        if CTFontGetGlyphsForCharacters(font, u, &g, u.count), g.count == 1, g[0] != 0 { return g[0] }
        var candidates: [String] = []
        if let n = names[c] { candidates.append(n) }
        if c.isASCII, c.isLetter { candidates.append(String(c)) }
        let parts = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        if parts.count == 2, let accent = accents[parts[1]] { candidates.append(String(Character(parts[0])) + accent) }
        if let s = c.unicodeScalars.first { candidates.append(String(format: "uni%04X", s.value)) }
        for n in candidates {
            let glyph = CTFontGetGlyphWithName(font, n as CFString)
            if glyph != 0 { return glyph }
        }
        return 0
    }
}
