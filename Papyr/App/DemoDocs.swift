import AppKit
import PDFKit

/// Invented sample documents for the demo scenes and the benchmark (no real names, no user data).
enum DemoDocs {
    static let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
    static let ink = NSColor(srgbRed: 0.13, green: 0.14, blue: 0.17, alpha: 1)
    static let accent = NSColor(srgbRed: 0.16, green: 0.36, blue: 0.75, alpha: 1)

    static func font(_ name: String, _ size: CGFloat) -> NSFont { NSFont(name: name, size: size) ?? .systemFont(ofSize: size) }

    /// One line of text with its baseline at y.
    static func line(_ ctx: CGContext, _ s: String, _ f: NSFont, x: CGFloat, y: CGFloat, color: NSColor = ink) {
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color]))
        ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(l, ctx)
    }

    /// Wrapped paragraph inside rect (PDF coordinates, top of rect = first line).
    static func paragraph(_ ctx: CGContext, _ s: String, _ f: NSFont, in rect: CGRect) {
        let style = NSMutableParagraphStyle(); style.lineSpacing = 3
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: ink, .paragraphStyle: style])
        let fs = CTFramesetterCreateWithAttributedString(a)
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, ctx)
    }

    static func pdf(pages: Int, title: String = "Acme Annual Report 2026", draw: (CGContext, Int) -> Void) -> Data {
        let data = NSMutableData()
        var box = a4
        let info = [kCGPDFContextTitle: title, kCGPDFContextAuthor: "Acme Corporation", kCGPDFContextSubject: "Sample document",
                    kCGPDFContextCreator: "Acme Office"] as CFDictionary
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, info)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            draw(ctx, i)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    static let sentences = [
        "Acme shipped more anvils this quarter than in any quarter before.",
        "Orders from the western region grew steadily while returns stayed low.",
        "The new warehouse cut delivery times to two days for most customers.",
        "Our rocket skates passed every safety test on the first attempt.",
        "Spring catalogues reached forty thousand households in March.",
        "Customer support answered nine out of ten questions within an hour.",
        "Packaging now uses recycled paper and no plastic film.",
        "The board approved a second assembly line for portable holes.",
    ]

    static func text(_ seed: Int, _ count: Int) -> String {
        (0..<count).map { sentences[($0 * 3 + seed) % sentences.count] }.joined(separator: " ")
    }

    private static let sections = ["Overview", "Sales by Region", "Operations", "Product Safety", "Outlook"]

    /// Letter with an invoice on page 1, then report pages with coloured headers so page moves are visible.
    static func report() -> Data {
        let pages = 1 + sections.count
        return pdf(pages: pages) { ctx, i in
            let head = font("AvenirNext-DemiBold", 20), body = font("Georgia", 11), small = font("AvenirNext-Regular", 9)
            if i == 0 {
                accent.setFill(); ctx.setFillColor(accent.cgColor); ctx.fill(CGRect(x: 0, y: 800, width: 595, height: 42))
                line(ctx, "ACME CORPORATION", font("AvenirNext-Bold", 15), x: 56, y: 814, color: .white)
                line(ctx, "100 Market Street · Springfield", small, x: 380, y: 815, color: .white)
                line(ctx, "Globex Industries", body, x: 56, y: 740)
                line(ctx, "Attn. Purchasing Department", body, x: 56, y: 725)
                line(ctx, "42 Harbor Road, Shelbyville", body, x: 56, y: 710)
                line(ctx, "Springfield, 12 March 2026", body, x: 400, y: 740)
                line(ctx, "Invoice No. 2026-0412", head, x: 56, y: 660)
                line(ctx, "Dear Purchasing Team,", body, x: 56, y: 628)
                paragraph(ctx, "Thank you for your order. Please find the delivered items below. Payment is due within 30 days. "
                          + "Our account details are printed at the bottom of this page.", body, in: CGRect(x: 56, y: 570, width: 483, height: 50))
                let rows = [("Anvil, cast iron, 50 kg", "4", "$ 1,200.00"), ("Rocket skates, size 9", "2", "$ 640.00"),
                            ("Portable hole, deluxe", "1", "$ 1,450.00"), ("Giant magnet", "3", "$ 285.00")]
                ctx.setFillColor(NSColor(white: 0.93, alpha: 1).cgColor); ctx.fill(CGRect(x: 56, y: 532, width: 483, height: 22))
                line(ctx, "Item", font("AvenirNext-DemiBold", 10), x: 64, y: 539)
                line(ctx, "Qty", font("AvenirNext-DemiBold", 10), x: 370, y: 539)
                line(ctx, "Amount", font("AvenirNext-DemiBold", 10), x: 460, y: 539)
                for (n, r) in rows.enumerated() {
                    let y = 512 - CGFloat(n) * 22
                    line(ctx, r.0, body, x: 64, y: y); line(ctx, r.1, body, x: 374, y: y); line(ctx, r.2, body, x: 460, y: y)
                }
                ctx.setStrokeColor(NSColor(white: 0.7, alpha: 1).cgColor); ctx.setLineWidth(0.6)
                ctx.stroke(CGRect(x: 56, y: 420, width: 483, height: 0.1))
                line(ctx, "Total", font("AvenirNext-DemiBold", 12), x: 370, y: 400)
                line(ctx, "$ 3,575.00", font("AvenirNext-DemiBold", 12), x: 460, y: 400)
                line(ctx, "Kind regards,", body, x: 56, y: 340)
                line(ctx, "Accounts Department", body, x: 56, y: 270)
                line(ctx, "Account 0012 3456 7890 · Acme Savings Bank · Reference 2026-0412", small, x: 56, y: 60)
            } else {
                let colors: [NSColor] = [.systemTeal, .systemOrange, .systemPurple, .systemGreen, .systemPink]
                let c = colors[(i - 1) % colors.count].usingColorSpace(.sRGB) ?? accent
                ctx.setFillColor(c.cgColor); ctx.fill(CGRect(x: 0, y: 742, width: 595, height: 100))
                line(ctx, "\(i)", font("AvenirNext-Bold", 54), x: 56, y: 768, color: .white)
                line(ctx, sections[i - 1], font("AvenirNext-DemiBold", 22), x: 120, y: 776, color: .white)
                paragraph(ctx, text(i, 7), body, in: CGRect(x: 56, y: 520, width: 483, height: 190))
                // bar chart
                for b in 0..<6 {
                    let h = CGFloat(40 + ((b * 37 + i * 23) % 120))
                    ctx.setFillColor(c.withAlphaComponent(0.35 + 0.1 * CGFloat(b % 3)).cgColor)
                    ctx.fill(CGRect(x: 76 + CGFloat(b) * 74, y: 300, width: 48, height: h))
                }
                paragraph(ctx, text(i + 3, 5), body, in: CGRect(x: 56, y: 110, width: 483, height: 170))
                line(ctx, "Acme Annual Report 2026 · Page \(i + 1) of \(pages)", small, x: 56, y: 40)
            }
        }
    }

    /// A photographed-looking page: JPEG image only, no text layer (auto OCR has work to do).
    static func scan() -> Data {
        let w = 1240, h = 1754, k = CGFloat(w) / 595
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.94, blue: 0.9, alpha: 1).cgColor); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); ctx.rotate(by: 0.006); ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        ctx.scaleBy(x: k, y: k)
        let mono = font("Courier", 12), bold = font("Courier-Bold", 16)
        line(ctx, "ACME HARDWARE STORE", bold, x: 70, y: 770)
        line(ctx, "Receipt 88-1937   Springfield", mono, x: 70, y: 745)
        let items = [("Hammer, claw", "12.50"), ("Nails, 500 pcs", "6.20"), ("Rope, 20 m", "18.00"), ("Paint, sky blue", "24.90"),
                     ("Brush set", "9.40"), ("Ladder, folding", "79.00")]
        for (n, it) in items.enumerated() {
            let y = 700 - CGFloat(n) * 24
            line(ctx, it.0, mono, x: 70, y: y); line(ctx, it.1, mono, x: 420, y: y)
        }
        line(ctx, "TOTAL", bold, x: 70, y: 530); line(ctx, "150.00", bold, x: 410, y: 530)
        paragraph(ctx, "Thank you for shopping at Acme. Returns are accepted within thirty days with this receipt. "
                  + "Keep tools dry and out of reach of coyotes.", mono, in: CGRect(x: 70, y: 380, width: 420, height: 110))
        // speckles
        var seed: UInt64 = 7
        ctx.setFillColor(NSColor(white: 0.35, alpha: 0.5).cgColor)
        for _ in 0..<900 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            ctx.fill(CGRect(x: CGFloat((seed >> 33) % 595), y: CGFloat((seed >> 13) % 842), width: 0.6, height: 0.6))
        }
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.55])!
        let src = CGImageSourceCreateWithData(jpeg as CFData, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        return pdf(pages: 1) { c, _ in c.draw(img, in: a4) }
    }

    /// Order form with real form fields.
    static func form() -> Data {
        let base = pdf(pages: 1) { ctx, _ in
            ctx.setFillColor(accent.cgColor); ctx.fill(CGRect(x: 0, y: 790, width: 595, height: 52))
            line(ctx, "Acme Order Form", font("AvenirNext-Bold", 22), x: 56, y: 806, color: .white)
            let label = font("AvenirNext-Medium", 11)
            for (n, t) in ["Name", "Company", "Street", "City", "Quantity"].enumerated() { line(ctx, t, label, x: 56, y: 720 - CGFloat(n) * 44) }
            line(ctx, "Express delivery", label, x: 84, y: 486)
            line(ctx, "Gift wrapping", label, x: 84, y: 458)
            paragraph(ctx, text(2, 3), font("Georgia", 10), in: CGRect(x: 56, y: 300, width: 483, height: 120))
        }
        let doc = PDFDocument(data: base)!
        let page = doc.page(at: 0)!
        for (n, t) in ["name", "company", "street", "city", "quantity"].enumerated() {
            let a = PDFAnnotation(bounds: CGRect(x: 160, y: 714 - CGFloat(n) * 44, width: 300, height: 22), forType: .widget, withProperties: nil)
            a.widgetFieldType = .text; a.fieldName = t; a.font = font("Helvetica", 11)
            a.backgroundColor = NSColor(srgbRed: 0.9, green: 0.94, blue: 1, alpha: 1)
            page.addAnnotation(a)
        }
        for (n, t) in ["express", "gift"].enumerated() {
            let a = PDFAnnotation(bounds: CGRect(x: 58, y: 482 - CGFloat(n) * 28, width: 16, height: 16), forType: .widget, withProperties: nil)
            a.widgetFieldType = .button; a.widgetControlType = .checkBoxControl; a.fieldName = t
            a.backgroundColor = NSColor(srgbRed: 0.9, green: 0.94, blue: 1, alpha: 1)
            page.addAnnotation(a)
        }
        return doc.dataRepresentation()!
    }

    /// Short generic document for library entries.
    static func sample(title: String, pages: Int) -> Data {
        pdf(pages: pages, title: title) { ctx, i in
            ctx.setFillColor(accent.withAlphaComponent(0.12 + 0.08 * CGFloat(title.count % 5)).cgColor)
            ctx.fill(CGRect(x: 0, y: 760, width: 595, height: 82))
            line(ctx, title, font("AvenirNext-DemiBold", 24), x: 56, y: 790)
            paragraph(ctx, text(i + title.count, 10), font("Georgia", 11), in: CGRect(x: 56, y: 360, width: 483, height: 370))
        }
    }

    /// Seven pages of two paper sizes (A4 and US Letter, mixed) for the page tools scenes.
    static func mixed() -> Data {
        let data = NSMutableData()
        let info = [kCGPDFContextTitle: "Acme Order Binder", kCGPDFContextAuthor: "Acme Corporation"] as CFDictionary
        var first = a4
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &first, info)!
        let letter = CGRect(x: 0, y: 0, width: 612, height: 792)
        let plan = [false, true, false, true, false, true, false]
        for (i, isLetter) in plan.enumerated() {
            var box = isLetter ? letter : a4
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.setFillColor(accent.withAlphaComponent(0.14).cgColor)
            ctx.fill(CGRect(x: 0, y: box.height - 70, width: box.width, height: 70))
            line(ctx, "Order Binder · Page \(i + 1)", font("AvenirNext-DemiBold", 22), x: 48, y: box.height - 44)
            paragraph(ctx, text(i, 12), font("Georgia", 11), in: CGRect(x: 48, y: box.height - 420, width: box.width - 96, height: 320))
            ctx.setFillColor(NSColor(white: 0.88, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 48, y: 90, width: box.width - 96, height: 120))
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    /// Plain multi-page document for the benchmark (text on every page so search and OCR skip work like real files).
    static func big(pages: Int) -> Data {
        let body = font("Georgia", 10), head = font("AvenirNext-DemiBold", 16)
        return pdf(pages: pages) { ctx, i in
            line(ctx, "Section \(i / 10 + 1) · Page \(i + 1)", head, x: 56, y: 780)
            paragraph(ctx, text(i, 14), body, in: CGRect(x: 56, y: 360, width: 483, height: 400))
            ctx.setFillColor(NSColor(white: 0.85, alpha: 1).cgColor); ctx.fill(CGRect(x: 56, y: 140, width: CGFloat(80 + i % 300), height: 180))
            paragraph(ctx, text(i + 1, 4), body, in: CGRect(x: 56, y: 60, width: 483, height: 70))
        }
    }

    /// Writes all sample files into folder and returns their URLs by key.
    static func write(to folder: URL) throws -> [String: URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files: [(String, String, () -> Data)] = [
            ("report", "Acme Annual Report.pdf", report), ("scan", "Scanned Receipt.pdf", scan), ("form", "Acme Order Form.pdf", form),
            ("mixed", "Acme Order Binder.pdf", mixed),
        ]
        var out: [String: URL] = [:]
        for (key, name, make) in files {
            let url = folder.appendingPathComponent(name)
            try make().write(to: url)
            out[key] = url
        }
        return out
    }
}
