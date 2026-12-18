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
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

enum Shape: String, CaseIterable {
    case rectangle, ellipse, line, arrow
}

enum Annotate {
    // MARK: Markup

    static func markup(_ kind: PDFAnnotationSubtype, selection: PDFSelection, color: NSColor) -> [(PDFPage, PDFAnnotation)] {
        var result: [(PDFPage, PDFAnnotation)] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
                let a = PDFAnnotation(bounds: b, forType: kind, withProperties: nil)
                a.color = color
                a.quadrilateralPoints = [
                    NSValue(point: CGPoint(x: 0, y: b.height)), NSValue(point: CGPoint(x: b.width, y: b.height)),
                    NSValue(point: CGPoint(x: 0, y: 0)), NSValue(point: CGPoint(x: b.width, y: 0)),
                ]
                result.append((page, a))
            }
        }
        return result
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

    // MARK: Text

    static func textBox(_ text: String, origin: CGPoint, width: CGFloat? = nil, font: NSFont, color: NSColor) -> PDFAnnotation {
        let size = measure(text, font: font, width: width)
        let a = PDFAnnotation(bounds: CGRect(origin: origin, size: size), forType: .freeText, withProperties: nil)
        style(a, text: text, font: font, color: color)
        return a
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

    /// Replacement for one line of page text: a patch in the paper colour plus a text box in the same font.
    static func lineEdit(rect: CGRect, text: String, style: TextStyle, background: NSColor) -> (cover: PDFAnnotation, box: PDFAnnotation) {
        let size = measure(text, font: style.font, width: nil)
        let cover = cover(rect.insetBy(dx: -1.5, dy: -1), color: background)
        let w = max(size.width, rect.width + 2)
        let box = textBox(text, origin: CGPoint(x: rect.minX - 1, y: rect.midY - size.height / 2), width: w, font: style.font, color: style.color)
        return (cover, box)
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

    static func imageStamp(_ image: CGImage, center: CGPoint, width: CGFloat) -> ImageStampAnnotation {
        let h = width * CGFloat(image.height) / CGFloat(max(image.width, 1))
        let b = CGRect(x: center.x - width / 2, y: center.y - h / 2, width: width, height: h)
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
