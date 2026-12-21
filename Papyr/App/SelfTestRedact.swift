import AppKit
import PDFKit

/// Redacting by marking text: the marks catch exactly the chosen words on every page format, and the saved file keeps
/// neither their picture nor their text.
@MainActor
enum SelfTestRedact {
    static func run(_ check: @escaping (Bool, String) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-redact-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        mixedSizes(check)
        tightLines(check, dir)
        let line = CGRect(x: 50, y: 100, width: 200, height: 12)
        check(Redactor.cuts(CGRect(x: 60, y: 107, width: 40, height: 20), line) && !Redactor.cuts(CGRect(x: 60, y: 108, width: 40, height: 20), line),
              "redact: a line covered almost by half loses its text, a grazed one keeps it")
        for (n, p) in SelfTestGeometry.papers.enumerated() {
            let name = "redact \(p.name)"
            let rig = SelfTestMouse.Rig(SelfTestGeometry.document(p)), page = rig.page
            // from the end of line 1 into line 2, plus nothing of line 3
            let all = (page.string ?? "") as NSString
            let from = all.range(of: "quickly").location, to = NSMaxRange(all.range(of: "Second"))
            guard from != NSNotFound, to > from, let sel = page.selection(for: NSRange(location: from, length: to - from)) else { check(false, "\(name): selection"); continue }
            let clean = SelfTestGeometry.image(page)
            rig.ws.tool = .redact
            rig.canvas.setCurrentSelection(sel, animate: false)
            rig.gesture { rig.ws.redactSelection() }
            let marks = Redactor.marks(on: page)
            check(marks.count == 2 && rig.canvas.currentSelection == nil, "\(name): one mark per line (\(marks.count))")
            rig.undo(); check(Redactor.marks(on: page).isEmpty, "\(name): one undo step"); rig.redo()

            let target = dir.appendingPathComponent("\(n).pdf")
            rig.gesture { _ = try? SaveService.save(rig.file, choice: .copyElsewhere, askName: { target }) }
            guard let data = try? Data(contentsOf: target),
                  let back = PDFDocument(data: data), let out = back.page(at: 0) else { check(false, "\(name): saved"); continue }
            let text = back.string ?? ""
            check(!text.contains("quickly") && !text.contains("Second") && !text.contains("uickl"), "\(name): words are gone from the saved text")
            check(text.contains("Gypsy"), "\(name): the untouched line stays searchable")
            check(back.page(at: 0)!.annotations.isEmpty, "\(name): no mark objects left in the file")
            let after = SelfTestGeometry.image(out)
            SelfTestGeometry.save(after, name)
            func line(_ i: Int, _ words: String) -> CGRect {
                let s = SelfTestGeometry.lines[i], font = NSFont(name: "Helvetica", size: 12)!
                func w(_ t: Substring) -> CGFloat { (String(t) as NSString).size(withAttributes: [.font: font]).width }
                let r = s.range(of: words)!, x = 60 + w(s[..<r.lowerBound])
                return CGRect(x: x, y: SelfTestGeometry.baseline(i, p.size), width: w(s[r]), height: 8)
            }
            let a = Dark(clean, p.size), b = Dark(after, p.size)
            for (i, w) in [(0, "quickly"), (1, "Second")] {
                check(b.share(line(i, w).insetBy(dx: 0.5, dy: 0)) > 0.98, "\(name): \"\(w)\" is solid black")
            }
            for (i, w) in [(0, "Alpha pipeline judges"), (1, "paragraph target word"), (2, "Gypsy fjord text below here")] {
                let r = line(i, w).insetBy(dx: 0, dy: -1), was = a.share(r), now = b.share(r)
                check(abs(was - now) < 0.06, "\(name): \"\(w)\" stays readable (\(was) -> \(now))")
            }
        }
    }

    /// One line with small print, a big name and accents, and a slanted line: nothing of the chosen text may stick out.
    private static func mixedSizes(_ check: (Bool, String) -> Void) {
        let size = CGSize(width: 595, height: 842)
        func document(_ draw: (CGContext) -> Void) -> PDFDocument {
            var box = CGRect(origin: .zero, size: size)
            let data = NSMutableData()
            let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
            return PDFDocument(data: data as Data)!
        }
        func text(_ parts: [(String, CGFloat)]) -> CTLine {
            let s = NSMutableAttributedString()
            for p in parts { s.append(NSAttributedString(string: p.0, attributes: [.font: NSFont(name: "Helvetica", size: p.1)!])) }
            return CTLineCreateWithAttributedString(s)
        }
        let cases: [(String, PDFDocument)] = [
            ("small print with a big name", document { ctx in
                ctx.textPosition = CGPoint(x: 60, y: 600); CTLineDraw(text([("this contract is made between the tenant and ", 9), ("ÄGYPTEN Übelhör", 24), (" as agreed", 9)]), ctx) }),
            ("accents over capitals", document { ctx in ctx.textPosition = CGPoint(x: 60, y: 600); CTLineDraw(text([("ÄÖÜ ÉÈÊ Ů minimum", 18)]), ctx) }),
            ("slanted text", document { ctx in
                ctx.translateBy(x: 150, y: 300); ctx.rotate(by: .pi / 4); ctx.textPosition = .zero; CTLineDraw(text([("Confidential draft", 30)]), ctx) }),
        ]
        for (name, doc) in cases {
            let page = doc.page(at: 0)!
            guard let all = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)) else { check(false, "redact \(name): selection"); continue }
            let marks = Annotate.redactionMarks(all)
            guard let (img, _) = Redactor.render(page, rects: marks.map(\.1.bounds), hiding: [], dpi: 144) else { check(false, "redact \(name): picture"); continue }
            SelfTestGeometry.save(img, "redact \(name)")
            // whatever is dark and outside of the marks is text that was left over
            let rep = NSBitmapImageRep(cgImage: img), k = CGFloat(img.width) / size.width
            let boxes = marks.map { $0.1.bounds.insetBy(dx: -1, dy: -1) }
            var left = 0
            for y in 0..<img.height { for x in 0..<img.width {
                let p = CGPoint(x: (CGFloat(x) + 0.5) / k, y: size.height - (CGFloat(y) + 0.5) / k)
                if !boxes.contains(where: { $0.contains(p) }), let c = rep.colorAt(x: x, y: y), c.redComponent < 0.6 { left += 1 }
            } }
            check(!marks.isEmpty && left == 0, "redact \(name): nothing sticks out (\(marks.count) marks, \(left) dark pixels left)")
        }
    }

    /// Closely set lines: a word goes, the lines above and below stay readable and searchable.
    private static func tightLines(_ check: (Bool, String) -> Void, _ dir: URL) {
        let size = CGSize(width: 595, height: 842), font = NSFont(name: "Helvetica", size: 12)!
        let words = ["The jumping quality of every typography page", "Garden budgets SECRETNAME judging by gypsy", "Plenty of ordinary people living happily"]
        for leading: CGFloat in [12.2, 13.2, 14] {
            let name = "redact lines \(leading) apart"
            var box = CGRect(origin: .zero, size: size)
            let data = NSMutableData()
            let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
            ctx.beginPDFPage(nil)
            for (i, w) in words.enumerated() {
                ctx.textPosition = CGPoint(x: 60, y: 600 - CGFloat(i) * leading)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: w, attributes: [.font: font])), ctx)
            }
            ctx.endPDFPage(); ctx.closePDF()
            let rig = SelfTestMouse.Rig(PDFDocument(data: data as Data)!), page = rig.page
            let r = ((page.string ?? "") as NSString).range(of: "SECRETNAME")
            guard r.location != NSNotFound, let sel = page.selection(for: r) else { check(false, "\(name): selection"); continue }
            rig.ws.tool = .redact
            rig.canvas.setCurrentSelection(sel, animate: false)
            rig.gesture { rig.ws.redactSelection() }
            let mark = Redactor.marks(on: page).first?.bounds ?? .zero
            let target = dir.appendingPathComponent("tight\(leading).pdf")
            rig.gesture { _ = try? SaveService.save(rig.file, choice: .copyElsewhere, askName: { target }) }
            guard let back = PDFDocument(url: target), let out = back.page(at: 0) else { check(false, "\(name): saved"); continue }
            SelfTestGeometry.save(SelfTestGeometry.image(out), name)
            let text = back.string ?? ""
            check(!text.contains("SECRET"), "\(name): the word is gone")
            check(text.contains("typography") && text.contains("ordinary"), "\(name): the neighbours stay searchable (\(text.replacingOccurrences(of: "\n", with: "|")))")
            // the letters of the neighbours without their tails: from the baseline up to the small letters' height
            check(mark.maxY < 600 + 1 && mark.minY > 600 - 2 * leading + 6, "\(name): the mark leaves the neighbours alone (\(mark))")
        }
    }

    /// Share of dark pixels in a display-space box.
    private struct Dark {
        let rep: NSBitmapImageRep, scale: CGFloat, height: CGFloat
        init(_ img: CGImage, _ size: CGSize) { rep = NSBitmapImageRep(cgImage: img); scale = CGFloat(img.width) / size.width; height = size.height }
        func share(_ r: CGRect) -> CGFloat {
            var dark = 0, all = 0
            for x in Int(r.minX * scale)..<Int(r.maxX * scale) {
                for y in Int((height - r.maxY) * scale)..<Int((height - r.minY) * scale) {
                    all += 1
                    if let c = rep.colorAt(x: x, y: y), c.redComponent < 0.5 { dark += 1 }
                }
            }
            return all == 0 ? 0 : CGFloat(dark) / CGFloat(all)
        }
    }
}
