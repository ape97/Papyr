import AppKit
import PDFKit

/// Header/footer, page numbers and watermarks, burned into the page content as vector text (see PageTools).
extension PageTools {
    enum Position: String, CaseIterable {
        case topLeft, topCenter, topRight, bottomLeft, bottomCenter, bottomRight
        var isTop: Bool { self == .topLeft || self == .topCenter || self == .topRight }
        /// Left and right swapped (odd/even mirroring).
        var mirrored: Position {
            switch self {
            case .topLeft: .topRight
            case .topRight: .topLeft
            case .bottomLeft: .bottomRight
            case .bottomRight: .bottomLeft
            default: self
            }
        }
    }

    struct StampOptions {
        struct Entry {
            var position: Position
            /// Text with tokens {page} {pages} {date} {file} {title}.
            var text: String
        }
        var entries: [Entry] = [Entry(position: .bottomCenter, text: "{page} / {pages}")]
        var fontName = "Helvetica"
        var fontSize: CGFloat = 10
        var color: NSColor = .black
        /// Distance of the text from the page edges, points.
        var margin: CGFloat = 28
        /// Number shown on the first stamped page.
        var firstNumber = 1
        /// 0-based pages; nil = all.
        var pages: [Int]?
        /// Leave the document's first page (cover) out.
        var skipFirst = false
        /// Swap left and right on even page numbers (facing pages).
        var mirror = false
        /// For {file}; {title} falls back to it.
        var fileName = ""
        var date = Date()

        init(entries: [Entry] = [Entry(position: .bottomCenter, text: "{page} / {pages}")], fontName: String = "Helvetica",
             fontSize: CGFloat = 10, color: NSColor = .black, margin: CGFloat = 28, firstNumber: Int = 1, pages: [Int]? = nil,
             skipFirst: Bool = false, mirror: Bool = false, fileName: String = "", date: Date = Date()) {
            self.entries = entries; self.fontName = fontName; self.fontSize = fontSize; self.color = color; self.margin = margin
            self.firstNumber = firstNumber; self.pages = pages; self.skipFirst = skipFirst; self.mirror = mirror
            self.fileName = fileName; self.date = date
        }

        /// Page numbers only, e.g. pageNumbers("Page {page} of {pages}", at: .bottomRight).
        static func pageNumbers(_ format: String = "{page} / {pages}", at position: Position = .bottomCenter) -> StampOptions {
            StampOptions(entries: [Entry(position: position, text: format)])
        }
    }

    static func font(_ name: String, size: CGFloat) -> NSFont {
        NSFont(name: name, size: size) ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) ?? .systemFont(ofSize: size)
    }

    /// Text with the tokens filled in.
    static func expand(_ text: String, page: Int, pages: Int, o: StampOptions, title: String?) -> String {
        let date = DateFormatter.localizedString(from: o.date, dateStyle: .medium, timeStyle: .none)
        let t = (title?.isEmpty == false ? title : nil) ?? o.fileName
        return text.replacingOccurrences(of: "{page}", with: "\(page)").replacingOccurrences(of: "{pages}", with: "\(pages)")
            .replacingOccurrences(of: "{date}", with: date).replacingOccurrences(of: "{file}", with: o.fileName)
            .replacingOccurrences(of: "{title}", with: t)
    }

    static func line(_ text: String, font: NSFont, color: NSColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
    }

    /// Draws `text` at `position` of a page of `size` as real (extractable) text.
    static func draw(_ text: String, at position: Position, size: CGSize, font: NSFont, color: NSColor, margin: CGFloat, in ctx: CGContext) {
        guard !text.isEmpty else { return }
        let ln = line(text, font: font, color: color)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(ln, &ascent, &descent, &leading))
        let x: CGFloat
        switch position {
        case .topLeft, .bottomLeft: x = margin
        case .topCenter, .bottomCenter: x = (size.width - w) / 2
        case .topRight, .bottomRight: x = size.width - margin - w
        }
        let y = position.isTop ? size.height - margin - ascent : margin + descent
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(ln, ctx)
        ctx.restoreGState()
    }

    /// `only`: build just this page (previews); numbering stays as for the whole run.
    static func stampPlan(_ doc: PDFDocument, _ o: StampOptions, only: Int? = nil) throws -> Plan {
        try checkReadable(doc)
        guard o.fontSize >= 4, o.fontSize <= 200 else { throw Failure.invalid(String(localized: "Font size must be 4–200 pt.")) }
        guard o.entries.contains(where: { !$0.text.isEmpty }) else { throw Failure.nothingToDo }
        var list = try indices(o.pages, in: doc)
        if o.skipFirst { list.removeAll { $0 == 0 } }
        guard let first = list.first, let last = list.last else { return Plan(order: pages(of: doc), moves: [], changed: 0) }
        let total = o.firstNumber + (last - first)
        let f = font(o.fontName, size: o.fontSize)
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        let items: [Rebuild] = list.compactMap { i in
            guard only == nil || only == i, let page = doc.page(at: i) else { return nil }
            let size = PageGeometry.displaySize(page)
            let number = o.firstNumber + (i - first)
            let texts = o.entries.map { e in
                (o.mirror && number % 2 == 0 ? e.position.mirrored : e.position, expand(e.text, page: number, pages: total, o: o, title: title))
            }
            return Rebuild(source: i, size: size, over: { ctx in
                for (pos, text) in texts { draw(text, at: pos, size: size, font: f, color: o.color, margin: o.margin, in: ctx) }
            })
        }
        return try plan(doc, items)
    }

    static func stamp(_ doc: PDFDocument, _ o: StampOptions) throws -> PDFDocument {
        try applied(doc) { try stampPlan($0, o) }
    }

    static func previewStamp(_ doc: PDFDocument, page: Int, _ o: StampOptions, maxSide: CGFloat = 320) -> NSImage? {
        preview(try? stampPlan(doc, o, only: page), page: page, maxSide: maxSide)
    }

    // MARK: Watermark

    struct WatermarkOptions {
        enum Content { case text(String), image(CGImage) }
        enum Placement: String, CaseIterable { case center, tile }
        var content: Content = .text("DRAFT")
        var fontName = "Helvetica-Bold"
        var fontSize: CGFloat = 72
        var color: NSColor = NSColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        /// Image width as a fraction of the page width.
        var imageScale: CGFloat = 0.5
        /// Degrees, counter-clockwise.
        var angle: CGFloat = 45
        var opacity: CGFloat = 0.3
        var placement: Placement = .center
        /// Under the content (shows only where the page has no opaque background) instead of over it.
        var behind = false
        var pages: [Int]?

        init(content: Content = .text("DRAFT"), fontName: String = "Helvetica-Bold", fontSize: CGFloat = 72,
             color: NSColor = NSColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1), imageScale: CGFloat = 0.5, angle: CGFloat = 45,
             opacity: CGFloat = 0.3, placement: Placement = .center, behind: Bool = false, pages: [Int]? = nil) {
            self.content = content; self.fontName = fontName; self.fontSize = fontSize; self.color = color; self.imageScale = imageScale
            self.angle = angle; self.opacity = opacity; self.placement = placement; self.behind = behind; self.pages = pages
        }
    }

    static func drawWatermark(_ o: WatermarkOptions, size: CGSize, in ctx: CGContext) {
        let unit: (w: CGFloat, h: CGFloat, draw: (CGContext) -> Void)
        switch o.content {
        case .text(let s):
            let ln = line(s, font: font(o.fontName, size: o.fontSize), color: o.color)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(ln, &ascent, &descent, &leading))
            unit = (w, ascent + descent, { c in
                c.textMatrix = .identity
                c.textPosition = CGPoint(x: -w / 2, y: -(ascent - descent) / 2)
                CTLineDraw(ln, c)
            })
        case .image(let img):
            let w = size.width * min(max(o.imageScale, 0.02), 4)
            let h = w * CGFloat(img.height) / CGFloat(max(img.width, 1))
            unit = (w, h, { c in c.interpolationQuality = .high; c.draw(img, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)) })
        }
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        ctx.setAlpha(min(max(o.opacity, 0), 1))
        ctx.translateBy(x: size.width / 2, y: size.height / 2)
        ctx.rotate(by: o.angle * .pi / 180)
        if o.placement == .center {
            unit.draw(ctx)
        } else {
            // Grid in the rotated frame, big enough to cover the page diagonal; capped for tiny units.
            let r = hypot(size.width, size.height) / 2
            let dx = max(unit.w + max(unit.h, 24) * 1.5, 24), dy = max(unit.h * 3, 24)
            let nx = PageGeometry.pixels(r / dx + 1, hi: 60), ny = PageGeometry.pixels(r / dy + 1, hi: 60)
            for j in -ny...ny {
                for i in -nx...nx {
                    ctx.saveGState()
                    ctx.translateBy(x: CGFloat(i) * dx + (j % 2 == 0 ? 0 : dx / 2), y: CGFloat(j) * dy)
                    unit.draw(ctx)
                    ctx.restoreGState()
                }
            }
        }
        ctx.restoreGState()
    }

    static func watermarkPlan(_ doc: PDFDocument, _ o: WatermarkOptions) throws -> Plan {
        try checkReadable(doc)
        if case .text(let s) = o.content, s.trimmingCharacters(in: .whitespaces).isEmpty { throw Failure.nothingToDo }
        guard o.fontSize >= 4, o.fontSize <= 1000 else { throw Failure.invalid(String(localized: "Font size must be 4–1000 pt.")) }
        let items: [Rebuild] = try indices(o.pages, in: doc).compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            let size = PageGeometry.displaySize(page)
            let mark: (CGContext) -> Void = { drawWatermark(o, size: size, in: $0) }
            return Rebuild(source: i, size: size, under: o.behind ? mark : nil, over: o.behind ? nil : mark)
        }
        return try plan(doc, items)
    }

    static func watermark(_ doc: PDFDocument, _ o: WatermarkOptions) throws -> PDFDocument {
        try applied(doc) { try watermarkPlan($0, o) }
    }

    static func previewWatermark(_ doc: PDFDocument, page: Int, _ o: WatermarkOptions, maxSide: CGFloat = 320) -> NSImage? {
        var one = o
        one.pages = [page]
        return preview(try? watermarkPlan(doc, one), page: page, maxSide: maxSide)
    }
}
