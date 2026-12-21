import AppKit
import PDFKit

/// Pages of every orientation: landscape, /Rotate 90/180/270, other paper sizes, offset crop boxes. Each fixture shows the
/// same upright text to the reader, whatever its page space looks like, so every mark has one right place on screen.
@MainActor
enum SelfTestGeometry {
    struct Paper { var name: String; var size: CGSize; var rotation: Int; var crop: CGPoint = .zero }

    static let papers: [Paper] = [
        .init(name: "A4", size: CGSize(width: 595, height: 842), rotation: 0),
        .init(name: "A4 landscape", size: CGSize(width: 842, height: 595), rotation: 0),
        .init(name: "A4 landscape /Rotate 90", size: CGSize(width: 842, height: 595), rotation: 90),
        .init(name: "A4 landscape /Rotate 270", size: CGSize(width: 842, height: 595), rotation: 270),
        .init(name: "A4 /Rotate 180", size: CGSize(width: 595, height: 842), rotation: 180),
        .init(name: "A5 landscape /Rotate 90 crop", size: CGSize(width: 595, height: 420), rotation: 90, crop: CGPoint(x: 30, y: 50)),
        .init(name: "Letter crop", size: CGSize(width: 612, height: 792), rotation: 0, crop: CGPoint(x: 20, y: 40)),
        .init(name: "A3 landscape", size: CGSize(width: 1191, height: 842), rotation: 0),
        .init(name: "square /Rotate 270 crop", size: CGSize(width: 500, height: 500), rotation: 270, crop: CGPoint(x: 15, y: 25)),
    ]

    static let lines = ["Alpha pipeline judges quickly", "Second paragraph target word", "Gypsy fjord text below here"]
    /// Baselines (display space, from the top) are 16 pt apart at 12 pt text: tight enough that a sloppy mark hits the next line.
    static func baseline(_ i: Int, _ size: CGSize) -> CGFloat { size.height - 100 - CGFloat(i) * 16 }

    /// Page whose reader view has `size`; the stored page is turned by `rotation` and its crop box starts at `crop`.
    static func document(_ p: Paper) -> PDFDocument {
        let turned = p.rotation % 180 != 0
        let w = turned ? p.size.height : p.size.width, h = turned ? p.size.width : p.size.height
        var media = CGRect(x: 0, y: 0, width: w + 2 * p.crop.x, height: h + 2 * p.crop.y)
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
        ctx.beginPDFPage(nil)
        ctx.translateBy(x: p.crop.x, y: p.crop.y)
        switch p.rotation {                                         // display space -> stored page space
        case 90: ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0))
        case 180: ctx.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h))
        case 270: ctx.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h))
        default: break
        }
        for (i, s) in lines.enumerated() {
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont(name: "Helvetica", size: 12)!]))
            ctx.textPosition = CGPoint(x: 60, y: baseline(i, p.size)); CTLineDraw(l, ctx)
        }
        ctx.endPDFPage(); ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        let page = doc.page(at: 0)!
        page.setBounds(CGRect(x: p.crop.x, y: p.crop.y, width: w, height: h), for: .cropBox)
        page.rotation = p.rotation
        return SelfTest.roundTrip(doc)
    }

    static func image(_ page: PDFPage, scale: CGFloat = 2) -> CGImage {
        let s = PageGeometry.displaySize(page)
        let ctx = CGContext(data: nil, width: Int(s.width * scale), height: Int(s.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()!
    }

    static func save(_ img: CGImage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PAPYR_SHOTS"] else { return }
        let file = name.replacingOccurrences(of: "/", with: "") + ".png"
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + file))
    }

    /// A scan cropped (and turned) in this session keeps its crop when text is recognised, and the words sit on the picture.
    private static func cropped(_ check: (Bool, String) -> Void) {
        for turn in [0, 90] {
            let paper = papers[0], flat = image(document(paper).page(at: 0)!, scale: 3)
            guard let scan = OCR.rasterPage(image: flat, size: paper.size, lines: []) else { check(false, "crop then OCR: scan"); continue }
            let holder = PDFDocument(); holder.insert(scan, at: 0)
            let page = holder.page(at: 0)!, crop = CGRect(x: 30, y: paper.size.height - 260, width: paper.size.width - 60, height: 230)
            page.setBounds(crop, for: .cropBox); page.rotation = turn
            let shown = PageGeometry.displaySize(page)
            guard let picture = OCR.render(page, dpi: 200), let new = OCR.searchablePage(from: page, lines: OCR.recognize(picture, pageSize: shown)) else { check(false, "crop then OCR \(turn): page"); continue }
            let out = PDFDocument(); out.insert(new, at: 0)
            check(new.bounds(for: .cropBox).equalTo(crop) && new.rotation == turn, "crop then OCR \(turn): the crop stays")
            guard turn == 0 else { continue }                         // sideways text is not read on purpose
            let hit = out.findString("paragraph", withOptions: .caseInsensitive).first?.bounds(for: new) ?? .null
            let font = NSFont(name: "Helvetica", size: 12)!, x = 60 + ("Second " as NSString).size(withAttributes: [.font: font]).width
            let want = CGRect(x: x, y: baseline(1, paper.size), width: ("paragraph" as NSString).size(withAttributes: [.font: font]).width, height: 8)
            check(!hit.isNull && abs(hit.minX - want.minX) < 4 && abs(hit.maxX - want.maxX) < 4 && hit.intersects(want), "crop then OCR: the words sit on the picture (\(hit), \(want))")
        }
    }

    static func run(_ check: @escaping (Bool, String) -> Void) async {
        cropped(check)
        for p in papers {
            let doc = document(p)
            let rig = SelfTestMouse.Rig(doc)
            let page = rig.page
            let inv = page.transform(for: .cropBox).inverted()
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(inv) }
            rig.window.setFrameOrigin(NSPoint(x: -6000, y: -6000)); rig.window.orderFrontRegardless()
            defer { rig.window.orderOut(nil) }
            for (i, kind) in [PDFAnnotationSubtype.underline, .strikeOut, .highlight].enumerated() {
                guard let line = page.selectionForLine(at: at(80, baseline(i, p.size) + 3)) else { check(false, "geometry \(p.name): line \(i)"); continue }
                rig.gesture { rig.file.add(Annotate.markup(kind, selection: line, color: i == 2 ? .systemYellow : .red), name: "m") }
            }
            rig.ws.tool = .text
            rig.gesture { rig.mouse(at: at(60, p.size.height - 200)) }
            if let ed = rig.editor { ed.insertText("New text here", replacementRange: ed.selectedRange()); rig.gesture { rig.canvas.commitEditor() } }
            rig.ws.color = .blue
            rig.ws.tool = .shape; rig.ws.shape = .arrow
            func drag(_ a: CGPoint, _ b: CGPoint) { rig.gesture { rig.mouse(at: a, drag: CGVector(dx: b.x - a.x, dy: b.y - a.y)) } }
            drag(at(60, p.size.height - 260), at(200, p.size.height - 230))
            rig.ws.shape = .rectangle
            drag(at(220, p.size.height - 260), at(320, p.size.height - 230))
            rig.ws.searchText = "target"; rig.ws.runSearch()
            let shown = image(page), saved = image(SelfTest.roundTrip(rig.file.pdf).page(at: 0)!)
            save(shown, "page " + p.name); save(saved, "saved " + p.name)
            for (img, kind) in [(shown, "shown"), (saved, "saved")] { verify(Ink(img, p.size), "geometry \(p.name) \(kind)", check) }
            let hit = rig.canvas.highlightedSelections?.first ?? rig.canvas.currentSelection
            let box = hit.map { $0.bounds(for: page).applying(page.transform(for: .cropBox)) } ?? .null
            let want = targetBox(p.size)
            check(box.contains(CGPoint(x: want.midX, y: want.midY)) && abs(box.minX - want.minX) < 3 && abs(box.maxX - want.maxX) < 3,
                  "geometry \(p.name): search hit on the word (\(box) for \(want))")
        }
        await scans(check)
    }

    /// Text recognised on a scan must lie on its own picture, also at the end of a line and on turned scans; marks made
    /// before the page is rebuilt stay where they are.
    static func scans(_ check: @escaping (Bool, String) -> Void) async {
        let font = NSFont(name: "Times-Roman", size: 16)!, words = ["Illinois", "will", "fill", "MMMM", "WWWW", "little", "target", "zones"]
        let text = words.joined(separator: " "), size = CGSize(width: 595, height: 842)
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        for rotation in [0, 90, 270] {
            let ctx = CGContext(data: nil, width: 1654, height: 2340, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: 1654, height: 2340)); ctx.scaleBy(x: 1654 / 595, y: 2340 / 842)
            for i in 0..<4 {
                ctx.textPosition = CGPoint(x: 60, y: 700 - CGFloat(i) * 20)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), ctx)
            }
            // stored turned by `rotation`, like many scanners do
            let turned = rotation % 180 != 0
            var box = turned ? CGRect(x: 0, y: 0, width: 842, height: 595) : CGRect(origin: .zero, size: size)
            let data = NSMutableData(), pdf = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
            pdf.beginPDFPage(nil)
            if rotation == 90 { pdf.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 842, ty: 0)) }
            if rotation == 270 { pdf.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 595)) }
            pdf.draw(ctx.makeImage()!, in: CGRect(origin: .zero, size: size))
            pdf.endPDFPage(); pdf.closePDF()
            let doc = PDFDocument(data: data as Data)!
            doc.page(at: 0)!.rotation = rotation
            let file = PDFFile(document: SelfTest.roundTrip(doc)), before = file.pdf.page(at: 0)!
            let mark = Annotate.shape(.line, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 160), color: .red, width: 2, fill: nil)
            before.addAnnotation(mark)
            let auto = AutoOCR(file: file)
            await auto.drain()
            let page = file.pdf.page(at: 0)!, t = page.transform(for: .cropBox), name = "scan /Rotate \(rotation)"
            check(page !== before && page.rotation == rotation && page.annotations.first?.bounds == mark.bounds, "\(name): page space and marks kept")
            var worst: CGFloat = 0, found = 0
            for w in words {
                let want = 60 + width(String(text[..<text.range(of: w)!.lowerBound]))
                let hits = file.pdf.findString(w, withOptions: [])
                found += hits.count
                for h in hits { let b = h.bounds(for: page).applying(t); worst = max(worst, abs(b.minX - want), abs(b.maxX - want - width(w)))
                    if abs(b.minX - want) > 2.5 || abs(b.maxX - want - width(w)) > 2.5 { print("     \(w): \(b.minX - want) \(b.maxX - want - width(w)) y \(b.midY)") } }
            }
            check(found == 32 && worst < 2.5, "\(name): search hits on their words (\(found) of 32, off by \(String(format: "%.1f", worst)) pt)")
            // a mark over the last word: right below its own letters
            if let hit = file.pdf.findString("zones", withOptions: []).first, let line = LineInk.bands(of: hit).first?.band, line.angle == page.rotation {
                let base = CGPoint(x: line.rect.minX, y: line.baseline).applying(LineFitter.rotation(line.angle)).applying(t)
                check((0..<4).contains { abs(base.y - (700 - CGFloat($0) * 20)) < 1 }, "\(name): baseline measured on the letters (\(base.y))")
            } else { check(false, "\(name): line direction") }
        }
    }

    /// Where "target" stands in the second line (display space).
    static func targetBox(_ size: CGSize) -> CGRect {
        let font = NSFont(name: "Helvetica", size: 12)!
        func width(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        let x = 60 + width("Second paragraph ")
        return CGRect(x: x, y: baseline(1, size), width: width("target"), height: 7)
    }

    /// Everything the reader sees must sit at the same place on every kind of page.
    private static func verify(_ ink: Ink, _ name: String, _ check: (Bool, String) -> Void) {
        let h = ink.size.height, b = (0..<3).map { baseline($0, ink.size) }
        // underline: right below the baseline, clear of the next line's letters
        let under = ink.rows(.red, x: 70...150, y: (b[1] + 9)...(b[0] + 9))
        check(under.map { $0.lowerBound > b[0] - 5 && $0.upperBound < b[0] } ?? false, "\(name): underline below the letters (\(under.map { "\($0.lowerBound - b[0])…\($0.upperBound - b[0])" } ?? "missing"))")
        let strike = ink.rows(.red, x: 70...150, y: (b[2] + 9)...(b[1] + 8.5))
        check(strike.map { $0.lowerBound > b[1] + 1 && $0.upperBound < b[1] + 6 } ?? false, "\(name): strike through the letters (\(strike.map { "\($0.lowerBound - b[1])…\($0.upperBound - b[1])" } ?? "missing"))")
        let mark = ink.rows(.yellow, x: 70...150, y: (b[2] - 12)...(b[2] + 16))
        check(mark.map { $0.lowerBound > b[2] - 6 && $0.lowerBound < b[2] - 1 && $0.upperBound > b[2] + 6 && $0.upperBound < b[2] + 13 } ?? false,
              "\(name): highlight around the letters (\(mark.map { "\($0.lowerBound - b[2])…\($0.upperBound - b[2])" } ?? "missing"))")
        // new text: one horizontal line that starts at the click
        let rows = ink.rows(.black, x: 55...200, y: (h - 225)...(h - 180)), cols = ink.columns(.black, x: 40...250, y: (h - 225)...(h - 180))
        check(rows.map { $0.upperBound - $0.lowerBound < 16 } ?? false, "\(name): new text is horizontal")
        check(cols.map { $0.lowerBound > 58 && $0.lowerBound < 66 && $0.upperBound - $0.lowerBound > 50 } ?? false, "\(name): new text starts at the click")
        let box = ink.columns(.blue, x: 212...330, y: (h - 268)...(h - 222))
        check(box.map { abs($0.lowerBound - 220) < 2 && abs($0.upperBound - 320) < 2 } ?? false, "\(name): rectangle where it was drawn")
    }

    /// Coloured pixels of a page picture, addressed in display points.
    struct Ink {
        enum Tone { case red, yellow, blue, black }
        let size: CGSize, w: Int, h: Int, scale: CGFloat
        private let px: [UInt8]

        init(_ img: CGImage, _ size: CGSize) {
            self.size = size; w = img.width; h = img.height; scale = CGFloat(img.width) / size.width
            var data = [UInt8](repeating: 255, count: img.width * img.height * 4)
            data.withUnsafeMutableBytes { p in
                CGContext(data: p.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    .draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            }
            px = data
        }

        private func hit(_ x: Int, _ row: Int, _ t: Tone) -> Bool {
            guard (0..<w).contains(x), (0..<h).contains(row) else { return false }
            let i = (row * w + x) * 4, r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            switch t {
            case .red: return r > 150 && g < 140 && b < 140
            case .yellow: return r > 200 && g > 150 && b < 120
            case .blue: return b > 150 && r < 110 && g < 110
            case .black: return r < 110 && g < 110 && b < 110
            }
        }

        private func span(_ t: Tone, _ x: ClosedRange<CGFloat>, _ y: ClosedRange<CGFloat>) -> CGRect? {
            var box = CGRect.null
            for row in Int((size.height - y.upperBound) * scale)..<Int((size.height - y.lowerBound) * scale) {
                for col in Int(x.lowerBound * scale)..<Int(x.upperBound * scale) where hit(col, row, t) {
                    box = box.union(CGRect(x: CGFloat(col) / scale, y: size.height - CGFloat(row + 1) / scale, width: 1 / scale, height: 1 / scale))
                }
            }
            return box.isNull ? nil : box
        }
        func rows(_ t: Tone, x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> ClosedRange<CGFloat>? { span(t, x, y).map { $0.minY...$0.maxY } }
        func columns(_ t: Tone, x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> ClosedRange<CGFloat>? { span(t, x, y).map { $0.minX...$0.maxX } }
    }
}
