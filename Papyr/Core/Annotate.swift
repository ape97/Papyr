import AppKit
import PDFKit

/// Marker strings stored in an annotation's contents so Papyr can recognise its own helper annotations after a reload.
enum Role {
    static let cover = "papyr:cover"
    static let redact = "papyr:redact"
}

/// A bitmap stamp (signature, picture). PDFKit renders `draw` into a persistent appearance stream when saving,
/// so the image survives a reload and can still be moved/resized afterwards.
final class ImageStampAnnotation: PDFAnnotation {
    var image: CGImage?

    convenience init(image: CGImage, bounds: CGRect) {
        self.init(bounds: bounds, forType: .stamp, withProperties: nil)
        self.image = image
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let image else { return super.draw(with: box, in: context) }
        context.saveGState()
        context.interpolationQuality = .high
        // drawing happens in display space (crop offset, rotation): place the image there, upright for the reader
        context.draw(image, in: page.map { bounds.applying($0.transform(for: box)) } ?? bounds)
        context.restoreGState()
    }
}

extension PDFAnnotation {
    var isMarkup: Bool { ["Highlight", "Underline", "StrikeOut"].contains(type ?? "") }
    private static let wrapKey = PDFAnnotationKey(rawValue: "/PapyrWrap")
    /// A picture placed in a new document: written text flows around it.
    var wrapsText: Bool {
        get { value(forAnnotationKey: Self.wrapKey) != nil }
        set { if newValue { setValue("1", forAnnotationKey: Self.wrapKey) } else { removeValue(forAnnotationKey: Self.wrapKey) } }
    }
}

/// Free text drawn with CoreText at an exact baseline and tracking, so a retyped or moved line of page text matches the
/// original. Still a normal FreeText annotation: movable, resizable, editable; PDFKit stores `draw` as its appearance.
final class TextLineAnnotation: PDFAnnotation {
    static let pad: CGFloat = 1
    var kern: CGFloat = 0
    var angle = 0                                   // baseline direction on rotated pages
    private var toPage: CGAffineTransform { LineFitter.rotation(angle) }
    /// The exact face and size. PDFKit rounds `font` sizes to whole points and maps unregistered (embedded) fonts by
    /// name to a fallback, so drawing uses this; a later size change through `font` still scales it.
    var face: NSFont?
    private var storedSize: CGFloat = 0
    var drawFont: NSFont {
        let f = font ?? FontMatcher.fallback.font
        guard let face else { return f }
        if abs(f.pointSize - storedSize) < 0.01 { return face }
        return CTFontCreateCopyWithAttributes(face as CTFont, f.pointSize, nil, nil) as NSFont
    }

    func setFace(_ f: NSFont) {
        face = f
        font = f
        storedSize = font?.pointSize ?? f.pointSize
    }

    convenience init(text: String, font: NSFont, color: NSColor, kern: CGFloat, baseline origin: CGPoint, angle: Int = 0) {
        self.init(bounds: .zero, forType: .freeText, withProperties: nil)
        self.kern = kern
        self.angle = angle
        Annotate.style(self, text: text, font: font, color: color)
        setFace(font)
        bounds = frame(for: text, baseline: origin)
    }

    private func lines(_ text: String) -> [GlyphRun] {
        let f = drawFont as CTFont, c = fontColor ?? .black
        return text.components(separatedBy: "\n").map {
            GlyphRun($0, font: f, color: c, kern: kern) ?? GlyphRun($0, font: FontMatcher.installedLookalike(drawFont) as CTFont, color: c, kern: kern)
                ?? GlyphRun($0, substituting: f, color: c, kern: kern)
        }
    }

    private var lineHeight: CGFloat { let f = drawFont; return ceil((f.ascender - f.descender + f.leading) * 100) / 100 }

    /// Bounds (page space) that put the first baseline at `origin` (page space).
    func frame(for text: String, baseline origin: CGPoint) -> CGRect {
        let f = drawFont
        let ls = lines(text)
        let o = origin.applying(toPage.inverted())
        let width = ls.map(\.advance).max() ?? 0
        let height = -f.descender + f.ascender + CGFloat(ls.count - 1) * lineHeight
        let r = CGRect(x: o.x - Self.pad, y: o.y + f.descender - CGFloat(ls.count - 1) * lineHeight - Self.pad,
                       width: max(width, 4) + 2 * Self.pad, height: height + 2 * Self.pad)
        return r.applying(toPage)
    }

    /// Baseline start of the first line inside the current bounds (page space).
    var baseline: CGPoint {
        let r = bounds.applying(toPage.inverted())
        return CGPoint(x: r.minX + Self.pad, y: r.maxY - Self.pad - drawFont.ascender).applying(toPage)
    }

    /// Same face at another size (keeps the exact embedded face; PDFKit's `font` would round and substitute it).
    func setSize(_ size: CGFloat) {
        setFace(CTFontCreateCopyWithAttributes(drawFont as CTFont, size, nil, nil) as NSFont)
    }

    func duplicate() -> TextLineAnnotation {
        let c = TextLineAnnotation(text: contents ?? "", font: drawFont, color: fontColor ?? .black, kern: kern, baseline: baseline, angle: angle)
        c.bounds = bounds
        c.color = color
        c.userName = userName
        return c
    }

    /// New text keeping the first baseline where it is.
    func setText(_ text: String) {
        let o = baseline
        contents = text
        bounds = frame(for: text, baseline: o)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard shouldDisplay, let text = contents else { return }
        context.saveGState()
        // PDFKit interprets annotation drawing in display space (crop offset, page rotation): map page space onto it
        if let page { context.concatenate(page.transform(for: box)) }
        if color.alphaComponent > 0 { context.setFillColor(color.cgColor); context.fill(bounds) }
        let b = baseline
        context.translateBy(x: b.x, y: b.y)
        context.concatenate(toPage)
        var y: CGFloat = 0
        for l in lines(text) {
            l.draw(in: context, at: CGPoint(x: 0, y: y))
            y -= lineHeight
        }
        context.restoreGState()
    }
}

enum Shape: String, CaseIterable {
    case rectangle, ellipse, line, arrow
}

enum Annotate {
    // MARK: Markup

    static func markup(_ kind: PDFAnnotationSubtype, selection: PDFSelection, color: NSColor) -> [(PDFPage, PDFAnnotation)] {
        LineInk.bands(of: selection).map { page, line in
            // The strike goes through the middle of the box, the underline along its bottom: both follow the letters.
            var line = line
            let below = max(line.body * 0.36, 1.2)
            switch kind {
            case .underline: line.rect = CGRect(x: line.rect.minX, y: line.baseline - below, width: line.rect.width, height: line.body + 2 * below)
            case .strikeOut: line.rect = CGRect(x: line.rect.minX, y: line.baseline - below, width: line.rect.width, height: line.body + 2 * below)
            default: line.rect = line.rect.insetBy(dx: 0, dy: -0.6)
            }
            // room around the quads: PDFKit clips the saved appearance to the bounds, a line on the edge would vanish
            let b = line.pageRect.insetBy(dx: -2, dy: -2)
            let a = PDFAnnotation(bounds: b, forType: kind, withProperties: nil)
            a.color = color
            a.quadrilateralPoints = line.corners.map { NSValue(point: CGPoint(x: $0.x - b.minX, y: $0.y - b.minY)) }
            return (page, a)
        }
    }

    /// Redaction marks over selected text. Never smaller than the line box: the measured band follows the common letter
    /// size, so a bigger word, an accent or slanted text could stick out of it.
    static func redactionMarks(_ selection: PDFSelection) -> [(PDFPage, PDFAnnotation)] {
        LineInk.lines(of: selection).map { page, band, box in
            var line = band
            line.rect = band.rect.union(box).insetBy(dx: -1, dy: -1)
            return (page, redactionMark(line.pageRect))
        }
    }

    // MARK: Ink / shapes

    static func ink(points: [CGPoint], color: NSColor, width: CGFloat) -> PDFAnnotation? {
        guard points.count > 1 else { return nil }
        let path = smoothPath(points)
        let b = path.bounds.insetBy(dx: -width - 1, dy: -width - 1)
        path.transform(using: AffineTransform(translationByX: -b.minX, byY: -b.minY))
        let a = PDFAnnotation(bounds: b, forType: .ink, withProperties: nil)
        a.color = color
        let border = PDFBorder(); border.lineWidth = width
        a.border = border
        a.add(path)
        return a
    }

    /// Catmull-Rom spline through the sampled points: smooth handwriting from a coarse trackpad stroke.
    static func smoothPath(_ p: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineCapStyle = .round; path.lineJoinStyle = .round
        path.move(to: p[0])
        guard p.count > 2 else { path.line(to: p[1]); return path }
        for i in 0..<(p.count - 1) {
            let p0 = p[max(i - 1, 0)], p1 = p[i], p2 = p[i + 1], p3 = p[min(i + 2, p.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.curve(to: p2, controlPoint1: c1, controlPoint2: c2)
        }
        return path
    }

    static func shape(_ kind: Shape, from a: CGPoint, to b: CGPoint, color: NSColor, width: CGFloat, fill: NSColor?) -> PDFAnnotation {
        let border = PDFBorder(); border.lineWidth = width
        switch kind {
        case .rectangle, .ellipse:
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            let s = PDFAnnotation(bounds: rect, forType: kind == .rectangle ? .square : .circle, withProperties: nil)
            s.color = color; s.border = border
            if let fill { s.interiorColor = fill }
            return s
        case .line, .arrow:
            let pad = width + 8
            let rect = CGRect(x: min(a.x, b.x) - pad, y: min(a.y, b.y) - pad,
                              width: abs(a.x - b.x) + 2 * pad, height: abs(a.y - b.y) + 2 * pad)
            let l = PDFAnnotation(bounds: rect, forType: .line, withProperties: nil)
            l.startPoint = CGPoint(x: a.x - rect.minX, y: a.y - rect.minY)
            l.endPoint = CGPoint(x: b.x - rect.minX, y: b.y - rect.minY)
            l.endLineStyle = kind == .arrow ? .closedArrow : .none
            l.color = color; l.border = border
            return l
        }
    }

    /// Outline of a shape while it is being drawn, where PDFKit will put it (page space).
    static func outline(_ kind: Shape, from a: CGPoint, to b: CGPoint, width: CGFloat) -> CGPath {
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let inner = r.width > width && r.height > width ? r.insetBy(dx: width / 2, dy: width / 2) : r
        switch kind {
        case .rectangle: return CGPath(rect: inner, transform: nil)
        case .ellipse: return CGPath(ellipseIn: inner, transform: nil)
        case .line, .arrow:
            let p = CGMutablePath()
            p.move(to: a); p.addLine(to: b)
            if kind == .arrow {
                let w = atan2(a.y - b.y, a.x - b.x), n = max(width * 4, 6)
                p.move(to: CGPoint(x: b.x + n * cos(w + 0.45), y: b.y + n * sin(w + 0.45)))
                p.addLine(to: b)
                p.addLine(to: CGPoint(x: b.x + n * cos(w - 0.45), y: b.y + n * sin(w - 0.45)))
                p.closeSubpath()
            }
            return p
        }
    }

    /// Independent copy. `copy()` alone loses what only our own classes know (picture, exact face, direction).
    static func clone(_ a: PDFAnnotation) -> PDFAnnotation? {
        let c: PDFAnnotation
        if let text = a as? TextLineAnnotation {
            c = text.duplicate()
        } else if let stamp = a as? ImageStampAnnotation, let image = stamp.image {
            c = ImageStampAnnotation(image: image, bounds: a.bounds)
            c.contents = a.contents; c.userName = a.userName; c.shouldPrint = a.shouldPrint
        } else {
            guard let copy = a.copy() as? PDFAnnotation else { return nil }
            c = copy
        }
        CheckboxRepair.carry(a, to: c)
        c.shouldDisplay = a.shouldDisplay
        if a.wrapsText { c.wrapsText = true }
        return c
    }

    /// Lines and pen strokes are picked on the stroke, not anywhere in their (often large) box.
    static func touches(_ a: PDFAnnotation, _ p: CGPoint, slack: CGFloat) -> Bool {
        let path = CGMutablePath()
        let o = a.bounds.origin
        switch a.type {
        case "Line": path.move(to: a.startPoint); path.addLine(to: a.endPoint)
        case "Ink":
            guard let strokes = a.paths, !strokes.isEmpty else { return true }
            strokes.forEach { path.addPath($0.cgPath) }
        default: return true
        }
        let width = (a.border?.lineWidth ?? 1) + 2 * slack
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(CGPoint(x: p.x - o.x, y: p.y - o.y))
    }

    // MARK: Text

    /// New text with its top left corner (as the reader sees it) at `corner`, upright on rotated pages.
    static func textBox(_ text: String, topLeft corner: CGPoint, on page: PDFPage, font: NSFont, color: NSColor, width: CGFloat? = nil) -> TextLineAnnotation {
        let text = width.map { wrap(text, font: font, width: $0) } ?? text
        let turn = LineFitter.rotation(page.rotation), c = corner.applying(turn.inverted())
        return TextLineAnnotation(text: text, font: font, color: color, kern: 0,
                                  baseline: CGPoint(x: c.x + TextLineAnnotation.pad, y: c.y - TextLineAnnotation.pad - font.ascender).applying(turn),
                                  angle: page.rotation)
    }

    /// Breaks text into lines no wider than `width`.
    static func wrap(_ text: String, font: NSFont, width: CGFloat) -> String {
        text.components(separatedBy: "\n").map { line in
            guard !line.isEmpty else { return line }
            let setter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font]))
            let ns = line as NSString
            var parts: [String] = [], at = 0
            while at < ns.length {
                let n = max(CTTypesetterSuggestLineBreak(setter, at, Double(max(width, 1))), 1)
                parts.append(ns.substring(with: NSRange(location: at, length: min(n, ns.length - at))).trimmingCharacters(in: .whitespaces))
                at += n
            }
            return parts.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    static func style(_ a: PDFAnnotation, text: String, font: NSFont, color: NSColor) {
        a.font = font
        a.fontColor = color
        a.color = .clear
        a.alignment = .left
        a.contents = text
        let border = PDFBorder(); border.lineWidth = 0
        a.border = border
    }

    static func measure(_ text: String, font: NSFont, width: CGFloat?) -> CGSize {
        let box = NSAttributedString(string: text.isEmpty ? " " : text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: width ?? 10_000, height: 10_000), options: [.usesLineFragmentOrigin])
        return CGSize(width: ceil(width ?? box.width + font.pointSize * 0.6), height: ceil(box.height + 4))
    }

    /// Opaque patch that hides the original text while an edited replacement is drawn on top.
    static func cover(_ rect: CGRect, color: NSColor) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        a.color = color
        a.interiorColor = color
        let border = PDFBorder(); border.lineWidth = 0
        a.border = border
        a.contents = Role.cover
        return a
    }

    /// Replacement for a measured line of page text: cover patch plus text in the measured face, size and tracking.
    static func lineEdit(_ fit: LineFit, text: String) -> (cover: PDFAnnotation, box: TextLineAnnotation) {
        let box = TextLineAnnotation(text: text, font: fit.font(for: text), color: fit.style.color, kern: fit.kern, baseline: fit.origin, angle: fit.angle)
        return (cover(fit.cover, color: fit.background), box)
    }

    static func note(at point: CGPoint, text: String) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: CGRect(x: point.x - 11, y: point.y - 11, width: 22, height: 22), forType: .text, withProperties: nil)
        a.iconType = .note
        a.color = NSColor(calibratedRed: 1, green: 0.8, blue: 0.1, alpha: 1)
        a.contents = text
        return a
    }

    static func redactionMark(_ rect: CGRect) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        a.color = NSColor.systemRed
        a.interiorColor = NSColor.systemRed.withAlphaComponent(0.18)
        let border = PDFBorder(); border.lineWidth = 1.5
        a.border = border
        a.contents = Role.redact
        return a
    }

    static func isRedactionMark(_ a: PDFAnnotation) -> Bool { a.contents == Role.redact }

    /// `width` as the reader sees it: on sideways pages the box is turned, so the picture keeps its proportions.
    static func imageStamp(_ image: CGImage, center: CGPoint, width: CGFloat, on page: PDFPage) -> ImageStampAnnotation {
        let h = width * CGFloat(image.height) / CGFloat(max(image.width, 1))
        let size = page.rotation % 180 == 0 ? CGSize(width: width, height: h) : CGSize(width: h, height: width)
        let b = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        return ImageStampAnnotation(image: image, bounds: b)
    }

    /// Only these annotation kinds can be picked, moved and deleted with the pointer.
    static func isEditable(_ a: PDFAnnotation) -> Bool {
        guard let t = a.type else { return false }
        return ["Stamp", "FreeText", "Ink", "Square", "Circle", "Line", "Text", "Highlight", "Underline", "StrikeOut"].contains(t)
    }

    static func isResizable(_ a: PDFAnnotation) -> Bool {
        ["Stamp", "FreeText", "Square", "Circle"].contains(a.type ?? "")
    }
}
