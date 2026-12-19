import AppKit
import PDFKit

/// Editing existing page text on hard cases, with generated fixtures: rotated and cropped/scaled pages, umlauts and
/// ligatures, bold/italic, non-embedded fonts, columns, right-to-left. Each case retypes a line (must look the same),
/// replaces it (old glyphs must be gone) and moves it (must look the same elsewhere).
@MainActor
enum SelfTestText {
    struct Case {
        var name: String
        var text: String
        var font: String
        var size: CGFloat
        var at: CGPoint                 // baseline start, page space
        var angle: CGFloat = 0          // text direction in page space (degrees)
        var rotation = 0                // page /Rotate
        var scale: CGFloat = 1          // CTM scale around the text (font size seen by PDFKit differs)
        var crop: CGRect?
        var tolerance = 0.035
    }

    static func run(_ check: (Bool, String) -> Void) {
        let cases = [
            Case(name: "plain", text: "Invoice number 2024-117 due", font: "Helvetica", size: 12, at: CGPoint(x: 72, y: 700)),
            Case(name: "rotated 90", text: "Rotated page ninety", font: "Helvetica", size: 14, at: CGPoint(x: 300, y: 200), angle: 90, rotation: 90),
            Case(name: "rotated 270", text: "Rotated page two seventy", font: "Times New Roman", size: 14, at: CGPoint(x: 300, y: 600), angle: 270, rotation: 270),
            Case(name: "cropped+scaled", text: "Scaled and cropped text", font: "Georgia", size: 10, at: CGPoint(x: 90, y: 420), scale: 1.6,
                 crop: CGRect(x: 50, y: 60, width: 420, height: 640)),
            Case(name: "umlauts+ligatures", text: "Grüße, Öfen & Äpfel: office final", font: "Times New Roman", size: 13, at: CGPoint(x: 72, y: 500)),
            Case(name: "bold", text: "Bold heading line", font: "Helvetica-Bold", size: 18, at: CGPoint(x: 72, y: 640)),
            Case(name: "italic", text: "An italic remark here", font: "Georgia-Italic", size: 12, at: CGPoint(x: 72, y: 600)),
            Case(name: "right-to-left", text: "שלום עולם יפה", font: "Arial Hebrew", size: 16, at: CGPoint(x: 300, y: 300), tolerance: 0.06),
        ]
        for c in cases { exercise(c, doc: fixture(c), check: check) }
        columns(check)
        nonEmbedded(check)
    }

    // MARK: Fixtures

    static func fixture(_ c: Case) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        draw(c.text, font: NSFont(name: c.font, size: c.size) ?? .systemFont(ofSize: c.size), at: c.at, angle: c.angle, scale: c.scale, in: ctx)
        // a neighbour line that must survive every edit
        draw("Neighbour line stays", font: NSFont(name: "Helvetica", size: 11)!, at: CGPoint(x: c.at.x, y: c.at.y), angle: c.angle, scale: 1, in: ctx, offset: -26)
        ctx.endPDFPage(); ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        page.rotation = c.rotation
        if let crop = c.crop { page.setBounds(crop, for: .cropBox) }
        return doc
    }

    /// Draws a line; `offset` moves it perpendicular to its direction (the next line below).
    static func draw(_ text: String, font: NSFont, at p: CGPoint, angle: CGFloat, scale: CGFloat, in ctx: CGContext, offset: CGFloat = 0) {
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: angle * .pi / 180)
        ctx.scaleBy(x: scale, y: scale)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 0, y: offset / scale)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), ctx)
        ctx.restoreGState()
    }

    // MARK: Checks

    static func gray(_ page: PDFPage, _ rect: CGRect) -> [Int] {
        guard let r = PageSampler.raster(page: page, rect: rect, scale: 2) else { return [] }
        return (0..<(r.w * r.h)).map { (Int(r.data[$0 * 4]) * 299 + Int(r.data[$0 * 4 + 1]) * 587 + Int(r.data[$0 * 4 + 2]) * 114) / 1000 }
    }

    static func diff(_ a: [Int], _ b: [Int]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return Double(zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) }) / Double(a.count) / 255
    }

    /// Point on the line, a little into the text; and the neighbour line's area (both page space).
    static func probe(_ c: Case) -> CGPoint {
        let v = CGPoint(x: 20, y: c.size * c.scale * 0.3).applying(LineFitter.rotation(Int(c.angle)))
        return CGPoint(x: c.at.x + v.x, y: c.at.y + v.y)
    }

    static func neighbour(_ c: Case) -> CGRect {
        CGRect(x: 0, y: -30, width: 110, height: 12).applying(LineFitter.rotation(Int(c.angle))).offsetBy(dx: c.at.x, dy: c.at.y)
    }

    static func exercise(_ c: Case, doc: PDFDocument, check: (Bool, String) -> Void) {
        let page = doc.page(at: 0)!
        let p = probe(c)
        guard let whole = page.selectionForLine(at: p) else { check(false, "text \(c.name): line found"); return }
        let sel = LineFitter.segment(whole, on: page, near: p)
        guard let fit = LineFitter.fit(sel, on: page) else { check(false, "text \(c.name): line measured"); return }
        // same region as the measurement (glyph rasterising snaps to the pixel grid, so the grid must match)
        let region = sel.bounds(for: page).insetBy(dx: -4, dy: -4)
        let before = gray(page, region)

        // 1. retype unchanged: same look
        var e = Annotate.lineEdit(fit, text: fit.text)
        page.addAnnotation(e.cover); page.addAnnotation(e.box)
        let same = diff(before, gray(page, region))
        check(same < c.tolerance, String(format: "text %@: retyped line matches (diff %.3f, %@ %.1f pt)", c.name, same, fit.style.font.fontName, fit.style.font.pointSize))

        // 2. survives save + reopen
        if c.name == "plain" || c.name.hasPrefix("rotated"), let data = doc.dataRepresentation(), let back = PDFDocument(data: data)?.page(at: 0) {
            let reopened = diff(before, gray(back, region))
            check(reopened < c.tolerance * 1.5, String(format: "text %@: edit survives save (diff %.3f)", c.name, reopened))
        }
        page.removeAnnotation(e.box)

        // 3. cover alone: old glyphs gone, neighbour line untouched
        let coverOnly = gray(page, region)
        let bgLevel = LineFitter.luminance(fit.background)
        let leftovers = coverOnly.indices.filter { i in
            let (x, y) = (i % max(Int((region.width * 2).rounded(.up)), 4), i / max(Int((region.width * 2).rounded(.up)), 4))
            let pt = CGPoint(x: region.minX + CGFloat(x) / 2, y: region.maxY - CGFloat(y) / 2)
            return fit.cover.insetBy(dx: 0.5, dy: 0.5).contains(pt) && abs(coverOnly[i] - bgLevel) > 40
        }.count
        check(leftovers == 0, "text \(c.name): old glyphs hidden (\(leftovers) px left)")
        page.removeAnnotation(e.cover)
        let nbBefore = gray(page, neighbour(c))
        page.addAnnotation(e.cover)
        let nbDiff = diff(nbBefore, gray(page, neighbour(c)))
        check(nbDiff < 0.002, String(format: "text %@: neighbour line untouched (diff %.4f)", c.name, nbDiff))
        page.removeAnnotation(e.cover)

        // 4. replace with other text: different from before, starts at the same place
        e = Annotate.lineEdit(fit, text: "Edited")
        page.addAnnotation(e.cover); page.addAnnotation(e.box)
        check(diff(before, gray(page, region)) > same + 0.01 && abs(e.box.baseline.x - fit.origin.x) + abs(e.box.baseline.y - fit.origin.y) < 0.01,
              "text \(c.name): replacement drawn at the original baseline")
        page.removeAnnotation(e.box); page.removeAnnotation(e.cover)

        // 5. move: the line looks the same 40 pt away (in page space)
        let dp = CGPoint(x: 0, y: -60).applying(LineFitter.rotation(Int(c.angle))), d = CGVector(dx: dp.x, dy: dp.y)
        e = Annotate.lineEdit(fit, text: fit.text)
        e.box.bounds = e.box.bounds.offsetBy(dx: d.dx, dy: d.dy)
        let target = region.offsetBy(dx: d.dx, dy: d.dy)
        let empty = gray(page, target)
        page.addAnnotation(e.box)
        let moved = gray(page, target)
        page.removeAnnotation(e.box)
        // compare ink only: the moved copy over blank paper vs the original over its own paper
        let inkDiff = diff(zip(before, empty).map { 255 - ($1 - $0) }, zip(moved, empty).map { 255 - ($1 - $0) })
        check(inkDiff < c.tolerance * 1.5, String(format: "text %@: moved line keeps its look (diff %.3f)", c.name, inkDiff))
    }

    /// Two columns on one baseline: picking the right one must leave the left one alone.
    static func columns(_ check: (Bool, String) -> Void) {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let f = NSFont(name: "Helvetica", size: 11)!
        draw("Left column words here", font: f, at: CGPoint(x: 72, y: 700), angle: 0, scale: 1, in: ctx)
        draw("Right column text", font: f, at: CGPoint(x: 330, y: 700), angle: 0, scale: 1, in: ctx)
        ctx.endPDFPage(); ctx.closePDF()
        let page = PDFDocument(data: data as Data)!.page(at: 0)!
        guard let whole = page.selectionForLine(at: CGPoint(x: 360, y: 704)) else { check(false, "text columns: line found"); return }
        let sel = LineFitter.segment(whole, on: page, near: CGPoint(x: 360, y: 704))
        let picked = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        check(picked == "Right column text", "text columns: picks only the clicked column (\(picked))")
        guard let fit = LineFitter.fit(sel, on: page) else { check(false, "text columns: measured"); return }
        let left = CGRect(x: 60, y: 690, width: 200, height: 25)
        let before = gray(page, left)
        let e = Annotate.lineEdit(fit, text: "Changed")
        page.addAnnotation(e.cover); page.addAnnotation(e.box)
        check(diff(before, gray(page, left)) < 0.001 && fit.cover.minX > 300, "text columns: left column untouched")
    }

    /// Standard fonts that are not embedded (Courier, and Menlo by name): matched to the installed face.
    static func nonEmbedded(_ check: (Bool, String) -> Void) {
        let content = "BT /F1 14 Tf 72 700 Td (Courier is not embedded) Tj ET BT /F2 12 Tf 72 600 Td (Menlo by name only) Tj ET"
        var objs = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>",
            "<< /Type /Font /Subtype /TrueType /BaseFont /Menlo-Regular /FirstChar 32 /LastChar 126 /Widths [\(Array(repeating: "602", count: 95).joined(separator: " "))] >>",
        ]
        var pdf = "%PDF-1.4\n", offsets: [Int] = []
        for (i, o) in objs.enumerated() { offsets.append(pdf.utf8.count); pdf += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        pdf += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        objs.removeAll()
        guard let doc = PDFDocument(data: Data(pdf.utf8)), let page = doc.page(at: 0) else { check(false, "text non-embedded: fixture"); return }
        for (y, want) in [(CGFloat(704), "Courier"), (604, "Menlo")] {
            guard let sel = page.selectionForLine(at: CGPoint(x: 100, y: y)), let fit = LineFitter.fit(sel, on: page) else {
                check(false, "text non-embedded \(want): measured"); continue
            }
            let region = sel.bounds(for: page).insetBy(dx: -4, dy: -4)
            let before = gray(page, region)
            let e = Annotate.lineEdit(fit, text: fit.text)
            page.addAnnotation(e.cover); page.addAnnotation(e.box)
            let d = diff(before, gray(page, region))
            page.removeAnnotation(e.box); page.removeAnnotation(e.cover)
            check(fit.style.font.fontName.contains(want) && d < 0.035,
                  String(format: "text non-embedded %@: matched %@ (diff %.3f)", want, fit.style.font.fontName, d))
        }
    }
}
