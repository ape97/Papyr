import AppKit
import PDFKit

/// Lays rich text out on PDF pages with TextKit (one text container per page), so attachments,
/// paragraph styles, lists and backgrounds render as in a text view.
enum TextPaginator {
    static func document(from text: NSAttributedString, pageSize: CGSize = CGSize(width: 595, height: 842), margin: CGFloat = 56) -> PDFDocument {
        let source = NSMutableAttributedString(attributedString: text)
        let full = NSRange(location: 0, length: source.length)
        source.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            if value == nil { source.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        if source.length > 0, source.attribute(.font, at: 0, effectiveRange: nil) == nil {
            source.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: full)
        }

        let storage = NSTextStorage(attributedString: source)
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let area = CGSize(width: max(pageSize.width - 2 * margin, 1), height: max(pageSize.height - 2 * margin, 1))
        // Containers are added in doubling batches: adding them one by one re-lays the whole tail each time (quadratic).
        let total = layout.numberOfGlyphs
        var batch = 8
        var lastLaidOut = -1
        func covered() -> Bool {
            total == 0 || layout.textContainer(forGlyphAt: total - 1, effectiveRange: nil, withoutAdditionalLayout: true) != nil
        }
        while true {
            for _ in 0..<batch {
                let container = NSTextContainer(size: area)
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
            }
            layout.ensureLayout(forGlyphRange: NSRange(location: 0, length: total))
            if covered() { break }
            // Zero progress (e.g. a glyph that fits no page) would loop forever: stop instead.
            let laidOut = layout.textContainers.reduce(0) { $0 + layout.glyphRange(for: $1).length }
            if laidOut == lastLaidOut { break }
            lastLaidOut = laidOut
            batch = layout.textContainers.count
        }
        var containers = layout.textContainers
        while containers.count > 1, let last = containers.last, layout.glyphRange(for: last).length == 0 { containers.removeLast() }

        return pages(of: layout, containers, pageSize: pageSize, margin: margin) ?? Importer.blankDocument()
    }

    /// Draws one page per container, exactly where a text view with the same margin shows the text.
    static func pages(of layout: NSLayoutManager, _ containers: [NSTextContainer], pageSize: CGSize, margin: CGFloat) -> PDFDocument? {
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData) else { return nil }
        var box = CGRect(origin: .zero, size: pageSize)
        guard let cg = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let appearance = NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()
        for container in containers {
            cg.beginPDFPage(nil)
            cg.saveGState()
            cg.translateBy(x: 0, y: pageSize.height)
            cg.scaleBy(x: 1, y: -1)
            let gc = NSGraphicsContext(cgContext: cg, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = gc
            appearance.performAsCurrentDrawingAppearance {
                let glyphs = layout.glyphRange(for: container)
                let origin = CGPoint(x: margin, y: margin)
                layout.drawBackground(forGlyphRange: glyphs, at: origin)
                layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
            }
            NSGraphicsContext.restoreGraphicsState()
            cg.restoreGState()
            cg.endPDFPage()
        }
        cg.closePDF()
        return PDFDocument(data: out as Data)
    }
}
