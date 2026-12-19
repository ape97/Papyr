import AppKit
import PDFKit

/// Page toolbox (Core/PageTools): resize with real pixel and geometry checks, header/footer, watermark, N-up, booklet,
/// halve, blank pages, split, embedded images, pending redactions and protected files.
@MainActor
enum SelfTestTools {
    typealias Check = (Bool, String) -> Void
    static let a4 = PageTools.Paper.a4.size
    static let blue = CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1)
    static let red = CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)

    static func run(_ check: Check) {
        let t0 = Date()
        resize(check)
        modes(check)
        stamp(check)
        watermark(check)
        layouts(check)
        blank(check)
        split(check)
        images(check)
        safety(check)
        geometry(check)
        print("info page tools took \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    // MARK: Fixtures

    /// Pages from (media box, drawing) pairs, saved and re-read like a real file.
    static func make(_ pages: [(CGSize, (CGContext, CGSize) -> Void)]) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: pages.first?.0 ?? a4)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for (size, draw) in pages {
            var media = CGRect(origin: .zero, size: size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            draw(ctx, size)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }

    static func text(_ s: String, _ p: CGPoint, size: CGFloat = 14, in ctx: CGContext) {
        SelfTestText.draw(s, font: NSFont(name: "Helvetica", size: size)!, at: p, angle: 0, scale: 1, in: ctx)
    }

    /// Blue page with a label; `crop` paints red outside it.
    static func bluePage(_ label: String, crop: CGRect? = nil, corner: Bool = false) -> (CGContext, CGSize) -> Void {
        { ctx, size in
            let area = crop ?? CGRect(origin: .zero, size: size)
            if crop != nil { ctx.setFillColor(red); ctx.fill(CGRect(origin: .zero, size: size)) }
            ctx.setFillColor(blue); ctx.fill(area)
            if corner { ctx.setFillColor(red); ctx.fill(CGRect(x: 0, y: 0, width: 60, height: 60)) }
            text(label, CGPoint(x: area.minX + 40, y: area.maxY - 80), in: ctx)
        }
    }

    /// A4, Letter, A3, A4 rotated 90 (red corner square), crop box offset (red outside) — plus a link, a square, a form
    /// field and two outline entries.
    static func mixed() -> PDFDocument {
        let crop = CGRect(x: 50, y: 60, width: 500, height: 700)
        let doc = make([(a4, bluePage("Page 1 marker")), (PageTools.Paper.letter.size, bluePage("Page 2 marker")),
                        (PageTools.Paper.a3.size, bluePage("Page 3 marker")), (a4, bluePage("Page 4 marker", corner: true)),
                        (CGSize(width: 700, height: 900), bluePage("Page 5 marker", crop: crop))])
        doc.page(at: 3)!.rotation = 90
        doc.page(at: 4)!.setBounds(crop, for: .cropBox)
        let back = SelfTest.roundTrip(doc)
        let link = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 200, height: 50), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: back.page(at: 2)!, at: CGPoint(x: 0, y: 1190))
        back.page(at: 1)!.addAnnotation(link)
        back.page(at: 1)!.addAnnotation(PDFAnnotation(bounds: CGRect(x: 300, y: 400, width: 100, height: 100), forType: .square, withProperties: nil))
        let field = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 200, height: 40), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        back.page(at: 2)!.addAnnotation(field)
        let root = PDFOutline()
        for (label, i) in [("Letter", 1), ("Crop", 4)] {
            let o = PDFOutline()
            o.label = label
            o.destination = PDFDestination(page: back.page(at: i)!, at: .zero)
            root.insertChild(o, at: root.numberOfChildren)
        }
        back.outlineRoot = root
        return back
    }

    static func rgb(_ page: PDFPage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
        let c = SelfTest.pixel(page, at: CGPoint(x: x, y: y)).usingColorSpace(.sRGB) ?? .black
        return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
    static func isBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 170 && c.r < 90 }
    static func isRed(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 170 && c.g < 90 && c.b < 90 }
    static func isWhite(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 240 && c.g > 240 && c.b > 240 }
    static func near(_ a: CGRect, _ b: CGRect, _ tol: CGFloat = 0.6) -> Bool {
        abs(a.minX - b.minX) < tol && abs(a.minY - b.minY) < tol && abs(a.width - b.width) < tol && abs(a.height - b.height) < tol
    }
    static func size(_ p: PDFPage?) -> CGSize { p.map(PageGeometry.displaySize) ?? .zero }
    static func found(_ doc: PDFDocument, _ s: String) -> (page: Int, rect: CGRect)? {
        guard let sel = doc.findString(s, withOptions: []).first, let p = sel.pages.first else { return nil }
        return (doc.index(for: p), sel.bounds(for: p))
    }
    static func target(_ a: PDFAnnotation) -> PDFPage? { ((a.action as? PDFActionGoTo)?.destination ?? a.destination)?.page }

    // MARK: Resize

    static func resize(_ check: Check) {
        let src = mixed()
        let summary = PageTools.summary(of: src)
        check(summary.contains("1 × A4,") && summary.contains("1 × A4 landscape") && summary.contains("1 × Letter") && summary.contains("1 × A3") && summary.contains("1 × 176 × 247 mm"),
              "page sizes summary (\(summary))")
        check(PageTools.suggestTarget(for: src) == .paper(.a4), "suggested target is the most common preset")
        guard let doc = try? PageTools.resize(src, .init(target: .paper(.a4))) else { check(false, "resize mixed -> A4"); return }
        check(src.page(at: 1).map(PageGeometry.displaySize) == PageTools.Paper.letter.size, "resize leaves the input untouched")
        let land = CGSize(width: a4.height, height: a4.width)
        let ok = (0..<5).allSatisfy { i in PageTools.same(size(doc.page(at: i)), i == 3 ? land : a4, tolerance: 0.5) }
        check(ok && doc.pageCount == 5, "resize: every page A4 (rotated page landscape) within 0.5 pt")
        // Letter -> A4 fit: scale 595.28/612, centred vertically (35.7 pt bands)
        let p1 = doc.page(at: 1)!
        check(isWhite(rgb(p1, 297, 30)) && isBlue(rgb(p1, 297, 41)) && isBlue(rgb(p1, 2, 421)) && isWhite(rgb(p1, 297, 812)),
              "resize fit: Letter content scaled and centred (white bands top and bottom)")
        let p2 = doc.page(at: 2)!
        check(isBlue(rgb(p2, 2, 2)) && isBlue(rgb(p2, 593, 839)), "resize fit: A3 scaled down to fill A4")
        let p3 = doc.page(at: 3)!
        check(isRed(rgb(p3, 30, 560)) && isBlue(rgb(p3, 30, 30)) && isBlue(rgb(p3, 800, 560)), "resize honours /Rotate (corner mark stays top left)")
        let p4 = doc.page(at: 4)!
        check(isBlue(rgb(p4, 3, 421)) && isBlue(rgb(p4, 592, 421)) && isWhite(rgb(p4, 297, 2)) && !isRed(rgb(p4, 297, 8)),
              "resize honours the crop box offset (nothing outside the crop box)")
        check((1...5).allSatisfy { found(doc, "Page \($0) marker")?.page == $0 - 1 }, "resize: text still searchable on every page")
        let s = 595.28 / 612.0, dy = (a4.height - 792 * s) / 2
        let link = p1.annotations.first { $0.type == "Link" }
        check(link.map { near($0.bounds, CGRect(x: 100 * s, y: 100 * s + dy, width: 200 * s, height: 50 * s)) } == true,
              "resize: link moved and scaled with the content")
        check(link.flatMap(target) === p2, "resize: link points at the new page")
        let square = p1.annotations.first { $0.type == "Square" }
        check(square.map { near($0.bounds, CGRect(x: 300 * s, y: 400 * s + dy, width: 100 * s, height: 100 * s)) } == true, "resize: annotation moved")
        let k = a4.width / PageTools.Paper.a3.size.width
        let field = p2.annotations.first { $0.type == "Widget" }
        check(field?.fieldName == "name" && field.map { near($0.bounds, CGRect(x: 100 * k, y: 100 * k, width: 200 * k, height: 40 * k), 0.8) } == true,
              "resize: form field kept and scaled")
        check(doc.outlineRoot?.child(at: 0)?.destination?.page === p1 && doc.outlineRoot?.child(at: 1)?.destination?.page === p4,
              "resize: outline points at the new pages")
        let saved = SelfTest.roundTrip(doc)
        check(saved.pageCount == 5 && found(saved, "Page 3 marker")?.page == 2 && saved.outlineRoot?.numberOfChildren == 2, "resize: result saves and reloads")
    }

    static func modes(_ check: Check) {
        let src = mixed()
        let letter = { (s: PageTools.ResizeOptions.Scaling) in (try? PageTools.resize(src, .init(target: .paper(.a4), scaling: s, pages: [1])))?.page(at: 1) }
        if let p = letter(.fill) {
            check(isBlue(rgb(p, 2, 2)) && isBlue(rgb(p, 593, 839)) && PageTools.same(size(p), a4, tolerance: 0.5), "resize fill: covers the page, overflow cropped")
        } else { check(false, "resize fill") }
        if let p = letter(.none) {
            check(isWhite(rgb(p, 297, 20)) && isBlue(rgb(p, 297, 30)) && isBlue(rgb(p, 2, 421)), "resize none: content keeps its size, centred")
        } else { check(false, "resize none") }
        if let p = letter(.stretch) { check(isBlue(rgb(p, 297, 2)) && isBlue(rgb(p, 2, 421)), "resize stretch: fills both directions") }
        else { check(false, "resize stretch") }
        let portrait = try? PageTools.resize(src, .init(target: .paper(.a4), orientation: .portrait, pages: [3]))
        check(PageTools.same(size(portrait?.page(at: 3)), a4, tolerance: 0.5), "orientation portrait turns the landscape page portrait")
        let landscape = try? PageTools.resize(src, .init(target: .paper(.a4), orientation: .landscape, pages: [0]))
        check(PageTools.same(size(landscape?.page(at: 0)), CGSize(width: a4.height, height: a4.width), tolerance: 0.5), "orientation landscape")
        let custom = try? PageTools.resize(src, .init(target: .size(CGSize(width: 200 * PageTools.mm, height: 100 * PageTools.mm)), orientation: .asTarget, pages: [0]))
        check(PageTools.same(size(custom?.page(at: 0)), CGSize(width: 566.93, height: 283.46), tolerance: 0.5), "custom size as given (200 × 100 mm)")
        let like = try? PageTools.resize(src, .init(target: .pageOf(2), orientation: .asTarget))
        check(like.map { d in (0..<5).allSatisfy { PageTools.same(size(d.page(at: $0)), PageTools.Paper.a3.size, tolerance: 0.5) } } == true, "target: size of page 3")
        // Only differing pages, in the app: one undo step
        let file = PDFFile(document: src)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let first = file.pdf.page(at: 0), rotated = file.pdf.page(at: 3), letterPage = file.pdf.page(at: 1)
        um.beginUndoGrouping()
        let n = (try? file.applyResize(.init(target: .paper(.a4), onlyDiffering: true))) ?? -1
        um.endUndoGrouping()
        check(n == 3 && file.pdf.page(at: 0) === first && file.pdf.page(at: 3) === rotated, "only differing pages are rebuilt (\(n))")
        check(PageTools.sizes(of: file.pdf).count == 2 && file.isDirty, "after resize: A4 portrait and landscape only")
        um.undo()
        check(file.pdf.page(at: 1) === letterPage && file.pdf.outlineRoot?.child(at: 0)?.destination?.page === letterPage
              && size(file.pdf.page(at: 1)) == PageTools.Paper.letter.size, "resize undo is one step (pages and outline back)")
        um.redo()
        check(PageTools.same(size(file.pdf.page(at: 1)), a4, tolerance: 0.5) && file.pdf.outlineRoot?.child(at: 0)?.destination?.page === file.pdf.page(at: 1),
              "resize redo")
        check(PageTools.previewResize(src, page: 1, .init()) != nil, "resize preview")
        let big = make(Array(repeating: (PageTools.Paper.letter.size, bluePage("x")), count: 200))
        let t = Date()
        let resized = try? PageTools.resize(big, .init())
        check(resized?.pageCount == 200 && Date().timeIntervalSince(t) < 15, "resize 200 pages (\(String(format: "%.1f", Date().timeIntervalSince(t))) s)")
    }

    // MARK: Header, footer, watermark

    static func stamp(_ check: Check) {
        let src = make((1...4).map { _ in (a4, { (_: CGContext, _: CGSize) in }) })
        src.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Quarterly"]
        var o = PageTools.StampOptions(entries: [.init(position: .bottomCenter, text: "Page {page} of {pages}"),
                                                 .init(position: .topLeft, text: "{file} {title}"),
                                                 .init(position: .topRight, text: "R{page}")], skipFirst: true, mirror: true)
        o.fileName = "report"
        guard let doc = try? PageTools.stamp(src, o) else { check(false, "stamp"); return }
        check(found(doc, "Page")?.page == 1 && !(doc.page(at: 0)?.string ?? "").contains("Page"), "stamp: skip first page")
        let footer = found(doc, "Page 1 of 3")
        check(footer?.page == 1 && footer.map { abs($0.rect.midX - a4.width / 2) < 3 && $0.rect.minY < 40 } == true, "stamp: {page} {pages} bottom centre")
        let head = found(doc, "report Quarterly")
        check(head.map { abs($0.rect.minX - 28) < 3 && $0.rect.maxY > a4.height - 40 } == true, "stamp: {file} {title} top left")
        let r1 = found(doc, "R1"), r2 = found(doc, "R2")
        check(r1.map { $0.rect.maxX > a4.width - 40 } == true && r2.map { $0.rect.maxX < 100 } == true, "stamp: mirrored on even numbers")
        let ranged = try? PageTools.stamp(src, .init(entries: [.init(position: .bottomRight, text: "N{page}")], firstNumber: 7, pages: [2, 3]))
        check(found(ranged ?? src, "N7")?.page == 2 && found(ranged ?? src, "N8")?.page == 3 && (ranged?.page(at: 1)?.string ?? "").isEmpty,
              "stamp: page range and first number")
        check(PageTools.previewStamp(src, page: 1, o) != nil, "stamp preview")
    }

    static func watermark(_ check: Check) {
        let white = make([(a4, { (_: CGContext, _: CGSize) in })])
        let c = CGPoint(x: a4.width / 2, y: a4.height / 2)
        // A small square watermark glyph block in the centre: sample where the text is drawn
        let o = PageTools.WatermarkOptions(content: .text("DRAFT"), fontSize: 120, angle: 0, opacity: 0.3)
        guard let doc = try? PageTools.watermark(white, o), let p = doc.page(at: 0) else { check(false, "watermark"); return }
        let hit = found(doc, "DRAFT")
        let pt = hit.map { CGPoint(x: $0.rect.minX + 12, y: $0.rect.midY) } ?? c
        let samples = stride(from: hit?.rect.minX ?? 0, to: hit?.rect.maxX ?? 1, by: 1).map { rgb(p, $0, pt.y) }
        let tinted = samples.filter { $0.r > 200 && $0.g > 120 && $0.g < 225 }
        check(hit != nil && tinted.count > 20 && !samples.contains(where: isRed), "watermark: translucent red text, searchable (\(tinted.count) px)")
        let solid = try? PageTools.watermark(white, .init(content: .text("DRAFT"), fontSize: 120, angle: 0, opacity: 1))
        let solidHits = stride(from: hit?.rect.minX ?? 0, to: hit?.rect.maxX ?? 1, by: 1).filter { isRed(rgb(solid!.page(at: 0)!, $0, pt.y)) }.count
        check(solidHits > 20, "watermark: opacity 1 is solid")
        let filled = make([(a4, { (ctx: CGContext, s: CGSize) in ctx.setFillColor(blue); ctx.fill(CGRect(origin: .zero, size: s)) })])
        let under = try? PageTools.watermark(filled, .init(content: .text("DRAFT"), fontSize: 120, angle: 0, opacity: 1, behind: true))
        let over = try? PageTools.watermark(filled, .init(content: .text("DRAFT"), fontSize: 120, angle: 0, opacity: 1))
        func reds(_ d: PDFDocument?) -> Int { stride(from: hit?.rect.minX ?? 0, to: hit?.rect.maxX ?? 1, by: 1).filter { isRed(rgb(d!.page(at: 0)!, $0, pt.y)) }.count }
        check(reds(under) == 0 && reds(over) > 20, "watermark behind an opaque page is hidden, over it shows")
        let tiled = try? PageTools.watermark(white, .init(content: .text("COPY"), fontSize: 30, placement: .tile))
        check((tiled?.findString("COPY", withOptions: []).count ?? 0) > 10, "watermark tile repeats")
        let img = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        img.setFillColor(red); img.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let pic = try? PageTools.watermark(white, .init(content: .image(img.makeImage()!), imageScale: 0.3, angle: 0, opacity: 1))
        check(pic.map { isRed(rgb($0.page(at: 0)!, c.x, c.y)) && isWhite(rgb($0.page(at: 0)!, 20, 20)) } == true, "image watermark in the centre")
    }

    // MARK: Layouts

    static func numbered(_ n: Int, size: CGSize = PageTools.Paper.a4.size) -> PDFDocument {
        make((1...n).map { i in (size, { (ctx: CGContext, s: CGSize) in text("Marker \(i)", CGPoint(x: s.width / 2 - 60, y: s.height / 2), size: 40, in: ctx) }) })
    }

    static func layouts(_ check: Check) {
        let src = numbered(8)
        guard let up = try? PageTools.nup(src, .init(perSheet: 4)) else { check(false, "n-up"); return }
        check(up.document.pageCount == 2 && up.sheets == [[0, 1, 2, 3], [4, 5, 6, 7]], "4-up: 8 pages on 2 sheets")
        func quad(_ d: PDFDocument, _ i: Int) -> String {
            guard let f = found(d, "Marker \(i)"), let p = d.page(at: f.page) else { return "?" }
            let s = PageGeometry.displaySize(p)
            return "\(f.page)\(f.rect.midY > s.height / 2 ? "T" : "B")\(f.rect.midX < s.width / 2 ? "L" : "R")"
        }
        check((1...8).map { quad(up.document, $0) } == ["0TL", "0TR", "0BL", "0BR", "1TL", "1TR", "1BL", "1BR"], "4-up order across (text positions)")
        let down = try? PageTools.nup(src, .init(perSheet: 4, order: .down))
        check(down.map { d in (1...4).map { quad(d.document, $0) } } == ["0TL", "0BL", "0TR", "0BR"], "4-up order down")
        let two = try? PageTools.nup(src, .init(perSheet: 2))
        check(two.map { size($0.document.page(at: 0)).width > size($0.document.page(at: 0)).height && $0.document.pageCount == 4 } == true
              && two.map { quad($0.document, 2) } == "0TR", "2-up: landscape sheet, side by side")
        check([6, 9, 16].map { (try? PageTools.nup(src, .init(perSheet: $0)))?.document.pageCount } == [2, 1, 1], "6/9/16-up sheet counts for 8 pages")
        check((try? PageTools.nup(src, .init(perSheet: 5))) == nil, "n-up refuses 5 per sheet")
        guard let book = try? PageTools.booklet(src, .init()) else { check(false, "booklet"); return }
        check(book.sheets == [[7, 0], [1, 6], [5, 2], [3, 4]], "booklet order for 8 pages")
        check([8, 1, 2, 7, 6, 3, 4, 5].enumerated().allSatisfy { k, m in quad(book.document, m).hasPrefix("\(k / 2)") && quad(book.document, m).hasSuffix(k % 2 == 0 ? "L" : "R") },
              "booklet: pages sit left/right as imposed")
        check(PageTools.bookletOrder(6) == [[nil, 0], [1, nil], [5, 2], [3, 4]], "booklet pads to a multiple of 4 with blanks")
        check(PageTools.bookletOrder(4, rightToLeft: true) == [[0, 3], [2, 1]], "booklet right-to-left")
        // Halve: blue left half, red right half
        let spread = make([(CGSize(width: 842, height: 595), { (ctx: CGContext, s: CGSize) in
            ctx.setFillColor(blue); ctx.fill(CGRect(x: 0, y: 0, width: s.width / 2, height: s.height))
            ctx.setFillColor(red); ctx.fill(CGRect(x: s.width / 2, y: 0, width: s.width / 2, height: s.height))
            text("LeftSide", CGPoint(x: 100, y: 300), in: ctx)
        })])
        spread.page(at: 0)!.addAnnotation(PDFAnnotation(bounds: CGRect(x: 600, y: 100, width: 50, height: 50), forType: .square, withProperties: nil))
        let halves = try? PageTools.halve(spread, .init())
        let h0 = halves?.page(at: 0), h1 = halves?.page(at: 1)
        check(halves?.pageCount == 2 && PageTools.same(size(h0), CGSize(width: 421, height: 595), tolerance: 0.5)
              && isBlue(rgb(h0!, 410, 300)) && isRed(rgb(h1!, 10, 300)) && found(halves!, "LeftSide")?.page == 0, "halve: left and right half")
        check(h0?.annotations.isEmpty == true && h1?.annotations.first.map { near($0.bounds, CGRect(x: 179, y: 100, width: 50, height: 50)) } == true,
              "halve: annotation goes with its half")
        let rev = try? PageTools.halve(spread, .init(reverse: true))
        check(rev.map { isRed(rgb($0.page(at: 0)!, 10, 300)) } == true, "halve reverse: right half first")
        let horiz = try? PageTools.halve(spread, .init(cut: .horizontal))
        check(PageTools.same(size(horiz?.page(at: 0)), CGSize(width: 842, height: 297.5), tolerance: 0.5), "halve horizontal")
        // In the app: one undo step
        let file = PDFFile(document: numbered(8))
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        um.beginUndoGrouping(); let sheets = try? file.applyNUp(.init(perSheet: 4)); um.endUndoGrouping()
        check(sheets == 2 && file.pdf.pageCount == 2, "n-up in the app")
        um.undo()
        check(file.pdf.pageCount == 8 && found(file.pdf, "Marker 5")?.page == 4, "n-up undo restores the pages")
    }

    // MARK: Blank pages

    static func blank(_ check: Check) {
        let doc = make([
            (a4, { (_: CGContext, _: CGSize) in }),
            (a4, { (ctx: CGContext, s: CGSize) in   // scanner noise: light grey paper and scattered specks
                ctx.setFillColor(gray: 0.95, alpha: 1); ctx.fill(CGRect(origin: .zero, size: s))
                ctx.setFillColor(gray: 0.1, alpha: 1)
                for k in 0..<120 { ctx.fill(CGRect(x: CGFloat((k * 97) % 560) + 10, y: CGFloat((k * 61) % 800) + 10, width: 1.2, height: 1.2)) }
            }),
            (a4, { (ctx: CGContext, s: CGSize) in   // one light line
                ctx.setStrokeColor(gray: 0.7, alpha: 1); ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: 60, y: 400)); ctx.addLine(to: CGPoint(x: s.width - 60, y: 400)); ctx.strokePath()
            }),
            (a4, { (ctx: CGContext, _: CGSize) in text("Some real content here", CGPoint(x: 72, y: 700), in: ctx) }),
        ])
        let found = (try? PageTools.blankPages(in: doc)) ?? [-1]
        check(found == [0, 1], "blank pages: empty and scanner noise yes, light line and text no (\(found))")
        doc.page(at: 0)!.addAnnotation(PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 40, height: 40), forType: .square, withProperties: nil))
        check((try? PageTools.blankPages(in: doc)) == [1] && (try? PageTools.blankPages(in: doc, keepAnnotated: false)) == [0, 1],
              "blank pages: keep pages that only carry annotations (option)")
        let file = PDFFile(document: doc)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        um.beginUndoGrouping(); let n = try? file.removeBlankPages(); um.endUndoGrouping()
        check(n == 1 && file.pdf.pageCount == 3, "remove blank pages in the app")
        um.undo()
        check(file.pdf.pageCount == 4, "remove blank pages: one undo step")
    }

    // MARK: Split and images

    static func split(_ check: Check) {
        let doc = numbered(6)
        let root = PDFOutline()
        for (label, i) in [("Intro", 0), ("Part: Two/Three", 3)] {
            let o = PDFOutline(); o.label = label; o.destination = PDFDestination(page: doc.page(at: i)!, at: .zero)
            root.insertChild(o, at: root.numberOfChildren)
        }
        doc.outlineRoot = root
        func parts(_ m: PageTools.SplitMode) -> [String] { ((try? PageTools.splitParts(doc, m, baseName: "book")) ?? []).map { "\($0.name)=\(PageTools.rangeLabel($0.pages))" } }
        check(parts(.every(4)) == ["book (part 1)=1-4", "book (part 2)=5-6"], "split every 4")
        check(parts(.ranges([[0, 1, 2], [4]])) == ["book (pages 1-3)=1-3", "book (pages 5)=5"], "split by ranges")
        check(parts(.oddEven) == ["book (odd pages)=1,3,5", "book (even pages)=2,4,6"], "split odd/even")
        check(parts(.bookmarks) == ["book (01 Intro)=1-3", "book (02 Part- Two-Three)=4-6"], "split by top-level bookmarks (safe names)")
        let bySize = parts(.maxBytes(10_000))
        check(bySize.count >= 2 && bySize.first?.hasPrefix("book (part 1)=") == true, "split by size limit (\(bySize.count) parts)")
        let docs = (try? PageTools.split(doc, .every(4), baseName: "book")) ?? []
        check(docs.map { $0.document.pageCount } == [4, 2] && found(docs[1].document, "Marker 5")?.page == 0, "split documents hold the right pages")
        // Bytes from the app: pending redaction burned in, nothing of the marked word left
        let secret = SelfTest.makeSamplePDF()
        secret.insert(numbered(1).page(at: 0)!.copy() as! PDFPage, at: 1)
        let file = PDFFile(document: secret)
        if let hit = found(secret, "SECRET123") { secret.page(at: 0)!.addAnnotation(Annotate.redactionMark(hit.rect.insetBy(dx: -1, dy: -1))) }
        let out = (try? file.exportSplit(.every(1), baseName: "s")) ?? []
        let first = out.first.flatMap { PDFDocument(data: $0.data) }
        check(out.count == 2 && out[0].name == "s (part 1)" && first?.string?.contains("SECRET123") == false && Redactor.pending(in: first!).isEmpty,
              "split export burns pending redactions")
        check((try? PageTools.split(secret, .every(1), baseName: "s")) == nil, "pure split refuses pending redactions")
    }

    static func images(_ check: Check) {
        let pic = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        pic.setFillColor(red); pic.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let jpeg = PageGeometry.jpegBacked(pic.makeImage()!)
        let raw = CGContext(data: nil, width: 50, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        raw.setFillColor(gray: 0.3, alpha: 1); raw.fill(CGRect(x: 0, y: 0, width: 25, height: 30))
        let doc = make([
            (a4, { (ctx: CGContext, _: CGSize) in ctx.draw(jpeg, in: CGRect(x: 50, y: 500, width: 240, height: 160)); ctx.draw(raw.makeImage()!, in: CGRect(x: 50, y: 100, width: 100, height: 60)) }),
            (a4, { (ctx: CGContext, _: CGSize) in text("No pictures", CGPoint(x: 72, y: 700), in: ctx) }),
        ])
        guard let r = try? PageTools.extractImages(doc) else { check(false, "extract images"); return }
        let j = r.images.first { $0.isJPEG }, p = r.images.first { !$0.isJPEG }
        let decoded = p.flatMap { NSBitmapImageRep(data: $0.data) }
        check(r.images.count == 2 && j?.pixelWidth == 120 && j?.pixelHeight == 80 && NSBitmapImageRep(data: j?.data ?? Data())?.pixelsWide == 120,
              "extract images: JPEG passed through (\(r.images.count) found, \(r.skipped) skipped)")
        check(decoded?.pixelsWide == 50 && decoded?.pixelsHigh == 30 && ["page-1-1.png", "page-1-2.png"].contains(p?.fileName ?? "") && j?.fileName != nil && j?.fileName.hasSuffix(".jpg") == true, "extract images: raw samples as PNG with page-index name")
        check((try? PageTools.extractImages(doc, pages: [1]))?.images.isEmpty == true, "extract images: page selection")
    }

    // MARK: Safety

    static func safety(_ check: Check) {
        let doc = SelfTest.makeSamplePDF()
        guard let hit = found(doc, "SECRET123") else { check(false, "safety fixture"); return }
        doc.page(at: 0)!.addAnnotation(Annotate.redactionMark(hit.rect.insetBy(dx: -1, dy: -1)))
        for (name, f) in [("n-up", { _ = try PageTools.nup(doc, .init()) }), ("booklet", { _ = try PageTools.booklet(doc, .init()) }),
                          ("halve", { _ = try PageTools.halve(doc, .init()) }), ("images", { _ = try PageTools.extractImages(doc) })] as [(String, () throws -> Void)] {
            var refused = false
            do { try f() } catch { refused = (error as? PageTools.Failure) == .pendingRedactions }
            check(refused, "\(name) refuses pages with pending redactions")
        }
        // Resize keeps the mark over the moved text; the export then burns it in
        let file = PDFFile(document: doc)
        _ = try? file.applyResize(.init(target: .paper(.letter)))
        let mark = Redactor.marks(on: file.pdf.page(at: 0)!).first
        let moved = found(file.pdf, "SECRET123")
        check(mark != nil && moved.map { mark!.bounds.contains(CGRect(x: $0.rect.midX, y: $0.rect.midY, width: 1, height: 1)) } == true,
              "resize: pending redaction mark moves with its text")
        let bytes = try? file.exportData()
        check(bytes.flatMap { PDFDocument(data: $0)?.string?.contains("SECRET123") } == false, "resized document exports redacted")
        // Locked file refused; owner-restricted file works on a copy
        let plain = SelfTest.makeSamplePDF()
        let locked = (try? PDFEncryptor.encrypt(plain, userPassword: "user pass 1", ownerPassword: "owner pass 9", permissions: .all)).flatMap { PDFDocument(data: $0) }
        var refused = false
        do { _ = try PageTools.resize(locked!, .init()) } catch { refused = (error as? PageTools.Failure) == .locked }
        check(locked?.isLocked == true && refused && (try? PageTools.blankPages(in: locked!)) == nil && (try? PageTools.splitParts(locked!, .oddEven, baseName: "x")) == nil,
              "locked PDF refused with a clear error")
        let restricted = (try? PDFEncryptor.encrypt(plain, userPassword: "", ownerPassword: "owner pass 9",
                                                     permissions: .init(printing: true, copying: false, modifying: false, annotating: false))).flatMap { PDFDocument(data: $0) }
        let stamped = restricted.flatMap { try? PageTools.stamp($0, .pageNumbers("Folio {page}")) }
        check(restricted?.isLocked == false && stamped?.isEncrypted == false && found(stamped!, "Folio 1") != nil, "owner-restricted PDF is stamped on an unrestricted copy")
    }
}
