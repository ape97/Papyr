import AppKit
import PDFKit

/// True redaction: affected pages are rebuilt as flat images with black boxes burned in, so the covered
/// text, vectors and images no longer exist anywhere in the file. Untouched pages are left alone.
enum Redactor {
    /// Whether a mark goes through a recognised line. The text is read from the blackened picture, so a line that the
    /// mark only grazes (closely set lines) holds nothing hidden and stays searchable. Lines set 12.2 pt apart at 12 pt
    /// overlap a neighbour's mark by up to 40 %, so the limit cannot be lower.
    static func cuts(_ mark: CGRect, _ line: CGRect) -> Bool {
        let both = mark.intersection(line)
        return !both.isNull && both.height > min(mark.height, line.height) * 0.4
    }

    static func marks(on page: PDFPage) -> [PDFAnnotation] {
        page.annotations.filter(Annotate.isRedactionMark)
    }

    /// A text selection touches a pending mark (its text must not reach the pasteboard).
    static func covers(_ sel: PDFSelection) -> Bool {
        // Mark rects per page, read once per call (page.annotations is slow on big documents).
        var cache: [ObjectIdentifier: [CGRect]] = [:]
        for line in sel.selectionsByLine() {
            for page in line.pages {
                let key = ObjectIdentifier(page)
                if cache[key] == nil { cache[key] = marks(on: page).map(\.bounds) }
                if let rects = cache[key], !rects.isEmpty, rects.contains(where: { $0.intersects(line.bounds(for: page)) }) { return true }
            }
        }
        return false
    }

    /// A page region (page space) touches a pending mark.
    static func covers(_ rect: CGRect, on page: PDFPage) -> Bool {
        marks(on: page).contains { $0.bounds.intersects(rect) }
    }

    /// Pages that carry at least one mark, with their marks.
    static func pending(in doc: PDFDocument) -> [(index: Int, page: PDFPage, marks: [PDFAnnotation])] {
        (0..<doc.pageCount).compactMap { i in
            guard let p = doc.page(at: i) else { return nil }
            let m = marks(on: p)
            return m.isEmpty ? nil : (i, p, m)
        }
    }

    /// Marks for every hit of `text` in the document.
    static func marksForSearch(_ text: String, in doc: PDFDocument) -> [(PDFPage, PDFAnnotation)] {
        guard !text.isEmpty else { return [] }
        return doc.findString(text, withOptions: [.caseInsensitive, .diacriticInsensitive]).flatMap(Annotate.redactionMarks)
    }

    /// Renders the page (annotations included, marks hidden) at `dpi` with black boxes burned in.
    static func render(_ page: PDFPage, rects: [CGRect], hiding marks: [PDFAnnotation], dpi: CGFloat) -> (CGImage, CGSize)? {
        let size = PageGeometry.displaySize(page)
        var scale = dpi / 72
        let maxPixels: CGFloat = 60_000_000
        if size.width * size.height * scale * scale > maxPixels { scale = sqrt(maxPixels / (size.width * size.height)) }
        let w = max(Int(size.width * scale), 1), h = max(Int(size.height * scale), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        let shown = marks.map { ($0, $0.shouldDisplay) }
        marks.forEach { $0.shouldDisplay = false }
        // PDFPage.draw lays the (possibly rotated) crop box out with its origin at the context origin.
        page.draw(with: .cropBox, to: ctx)
        shown.forEach { $0.0.shouldDisplay = $0.1 }
        ctx.setFillColor(NSColor.black.cgColor)
        for r in rects { ctx.fill(PageGeometry.toDisplay(r, on: page).insetBy(dx: -0.5, dy: -0.5)) }
        guard let image = ctx.makeImage() else { return nil }
        return (image, size)
    }
}
