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
