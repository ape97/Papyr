import AppKit
import PDFKit

/// "Move Area" tool through the real CanvasView (synthetic events, offscreen window): marquee, move, undo/redo, save,
/// rotated page, pending redaction inside the area, tiny and empty marquees.
@MainActor
enum SelfTestRegion {
    typealias Rig = SelfTestMouse.Rig
    private static let picture = CGRect(x: 300, y: 420, width: 120, height: 80)     // left half red, right half blue
    private static let area = CGRect(x: 290, y: 395, width: 140, height: 115)        // picture + caption
    private static let red = CGPoint(x: 330, y: 460), blue = CGPoint(x: 390, y: 460)
    private static let shift = CGVector(dx: 0, dy: -250)

    /// Page with a text line, a two-colour picture and a caption under it.
    static func doc(rotation: Int = 0) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        SelfTestText.draw("Invoice number 2024-117 due", font: NSFont(name: "Helvetica", size: 20)!, at: CGPoint(x: 72, y: 700), angle: 0, scale: 1, in: ctx)
        SelfTestText.draw("Figure 1", font: NSFont(name: "Helvetica", size: 10)!, at: CGPoint(x: 300, y: 405), angle: 0, scale: 1, in: ctx)
        let img = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        img.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)); img.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        img.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.9, alpha: 1)); img.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
        ctx.draw(img.makeImage()!, in: picture)
        ctx.endPDFPage(); ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        doc.page(at: 0)!.rotation = rotation
        return doc
    }

    /// Colour at a page-space point, rendered as the reader sees it (rotation-safe).
    private static func colour(_ page: PDFPage, _ p: CGPoint) -> (r: Int, g: Int, b: Int) {
        let d = PageGeometry.toDisplay(CGRect(origin: p, size: .zero), on: page).origin
        let c = SelfTest.pixel(page, at: d).usingColorSpace(.sRGB) ?? .black
        return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
    private static func isRed(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 170 && c.g < 90 && c.b < 90 }
    private static func isBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 170 && c.r < 90 }
    private static func isPaper(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 240 && c.g > 240 && c.b > 240 }
    private static func isBlack(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r < 40 && c.g < 40 && c.b < 40 }
    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.6 && abs(a.minY - b.minY) < 0.6 && abs(a.width - b.width) < 0.6 && abs(a.height - b.height) < 0.6
    }
    private static func stamps(_ r: Rig) -> [PDFAnnotation] { r.annotations.filter { $0.type == "Stamp" } }
    private static func moved(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + shift.dx, y: p.y + shift.dy) }

    static func run(_ check: (Bool, String) -> Void) {
        let t0 = Date()
        basic(check)
        rotated(check)
        redaction(check)
        extra(check)
        print("info region scenarios took \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    private static func basic(_ check: (Bool, String) -> Void) {
        let r = Rig(doc())
        r.ws.tool = .region
        check(isRed(colour(r.page, red)) && isBlue(colour(r.page, blue)), "region1: fixture shows the two-colour picture")
        // tiny and empty marquees create nothing
        r.gesture { r.mouse(at: CGPoint(x: 100, y: 300), drag: CGVector(dx: 4, dy: 4)) }
        check(r.annotations.isEmpty && r.ws.toast == nil, "region5: a 4x4 pt marquee is ignored")
        r.gesture { r.mouse(at: CGPoint(x: 100, y: 200), drag: CGVector(dx: 80, dy: 60)) }
        check(r.annotations.isEmpty && r.ws.toast == "Nothing to move here", "region5: a plain-paper marquee creates nothing and says so")
        check(r.file.changeCount == 0, "region5: no edit recorded for ignored marquees")
        // marquee -> cover + stamp, stamp selected
        r.gesture { r.mouse(at: area.origin, drag: CGVector(dx: area.width, dy: area.height)) }
        let st = stamps(r)
        check(st.count == 1 && near(st[0].bounds, area) && r.covers.count == 1 && r.covers[0].bounds.contains(area),
              "region1: marquee creates a stamp at the area over a paper patch (\(st.map(\.bounds)))")
        check(r.canvas.selected?.annotation === st.first, "region1: the new area is selected")
        check(isRed(colour(r.page, red)) && isBlue(colour(r.page, blue)), "region1: unmoved area looks unchanged")
        guard let stamp = st.first else { return }
        // a drag starting inside the selected area moves it (no second marquee)
        r.gesture { r.mouse(at: CGPoint(x: area.midX, y: area.midY), drag: shift) }
        check(stamps(r).count == 1 && near(stamp.bounds, area.offsetBy(dx: shift.dx, dy: shift.dy)), "region2: drag moves the area (\(stamp.bounds))")
        check(isPaper(colour(r.page, red)) && isPaper(colour(r.page, blue)), "region2: old place shows paper")
        check(isRed(colour(r.page, moved(red))) && isBlue(colour(r.page, moved(blue))), "region2: picture drawn at the new place")
        // undo / redo
        r.undo()
        check(near(stamp.bounds, area), "region3: undo puts the area back")
        r.undo()
        check(r.annotations.isEmpty && isRed(colour(r.page, red)), "region3: undo of Move Area restores the original page")
        r.redo(); r.redo()
        check(stamps(r).count == 1 && r.covers.count == 1 && near(stamp.bounds, area.offsetBy(dx: shift.dx, dy: shift.dy)), "region3: redo reapplies both steps")
        // nudge, Option-drag copy, delete
        r.mouse(at: moved(CGPoint(x: area.midX, y: area.midY)))
        check(r.canvas.selected?.annotation === stamp, "region6: click selects the moved area")
        let b0 = stamp.bounds
        r.gesture { r.key(124, "\u{F703}") }
        check(abs(stamp.bounds.minX - b0.minX - 1) < 0.01, "region6: arrow key nudges the area")
        r.gesture { r.mouse(at: moved(CGPoint(x: area.midX, y: area.midY)), drag: CGVector(dx: 0, dy: 150), flags: .option) }
        check(stamps(r).count == 2 && near(stamp.bounds, b0.offsetBy(dx: 1, dy: 0)), "region6: Option-drag duplicates the area")
        r.undo()
        check(stamps(r).count == 1, "region6: undo removes the copy")
        r.mouse(at: moved(CGPoint(x: area.midX, y: area.midY)))
        r.gesture { r.key(51, "\u{7f}") }
        check(stamps(r).isEmpty && r.covers.count == 1 && isPaper(colour(r.page, red)), "region7: Delete removes the area, the patch stays")
        r.undo()
        check(stamps(r).count == 1 && isRed(colour(r.page, CGPoint(x: red.x + 1, y: red.y - 250))), "region7: undo brings the area back")
        // saved and reopened: moved content at the new place, paper at the old, original text still in the file
        r.undo()                                                    // undo the nudge: back at exactly area + shift
        guard let data = try? r.file.exportData(), let back = PDFDocument(data: data), let bp = back.page(at: 0) else {
            check(false, "region4: export and reopen"); return
        }
        check(isRed(colour(bp, moved(red))) && isBlue(colour(bp, moved(blue))) && isPaper(colour(bp, red)) && isPaper(colour(bp, blue)),
              "region4: reopened PDF shows the area at the new place and paper at the old")
        check((bp.string ?? "").contains("Figure 1") && (bp.string ?? "").contains("Invoice"), "region4: the original text stays in the file under the patch")
        check(bp.annotations.contains { $0.type == "Stamp" }, "region4: the moved area is still a movable stamp after reopening")
    }

    private static func rotated(_ check: (Bool, String) -> Void) {
        for rot in [90, 270] {
            let r = Rig(doc(rotation: rot))
            r.ws.tool = .region
            r.gesture { r.mouse(at: area.origin, drag: CGVector(dx: area.width, dy: area.height)) }
            let st = stamps(r)
            check(st.count == 1 && near(st[0].bounds, area) && isRed(colour(r.page, red)) && isBlue(colour(r.page, blue)),
                  "region8: rotated \(rot)°: stamp in place and upright (red/blue where they were)")
            r.gesture { r.mouse(at: CGPoint(x: area.midX, y: area.midY), drag: shift) }
            check(isRed(colour(r.page, moved(red))) && isBlue(colour(r.page, moved(blue))) && isPaper(colour(r.page, red)),
                  "region8: rotated \(rot)°: drag moves it in page space")
        }
    }

    /// One-off pages: blank white (optionally with a filled rect) of any size.
    private static func plain(size: CGSize, fill: CGRect? = nil, grey: CGFloat = 0) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        if let fill { ctx.setFillColor(CGColor(srgbRed: grey, green: grey, blue: grey, alpha: 1)); ctx.fill(fill) }
        ctx.endPDFPage(); ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }

    private static func extra(_ check: (Bool, String) -> Void) {
        // one Cmd-Z right after marking removes patch and stamp together
        var r = Rig(doc())
        r.ws.tool = .region
        r.gesture { r.mouse(at: area.origin, drag: CGVector(dx: area.width, dy: area.height)) }
        let made = stamps(r).count == 1 && r.covers.count == 1
        r.undo()
        check(made && r.annotations.isEmpty && isRed(colour(r.page, red)), "region10: one undo after marking removes patch and stamp (no orphan)")

        // Option-drag of a signature/picture stamp outside the Move Area tool still moves it
        r = Rig(doc())
        let ink = CGContext(data: nil, width: 60, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ink.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.5, alpha: 1)); ink.fill(CGRect(x: 0, y: 0, width: 60, height: 20))
        let sig = ImageStampAnnotation(image: ink.makeImage()!, bounds: CGRect(x: 100, y: 200, width: 120, height: 40))
        r.gesture { r.file.add(sig, to: r.page) }
        r.ws.tool = .browse
        r.gesture { r.mouse(at: CGPoint(x: 160, y: 220), drag: CGVector(dx: 50, dy: 0), flags: .option) }
        check(stamps(r).count == 1 && abs(sig.bounds.minX - 150) < 0.6, "region11: Option-drag of a signature in Select moves it (no copy)")

        // non-zero crop box origin
        let cd = doc()
        cd.page(at: 0)!.setBounds(CGRect(x: 250, y: 350, width: 300, height: 400), for: .cropBox)
        r = Rig(cd)
        r.ws.tool = .region
        r.gesture { r.mouse(at: area.origin, drag: CGVector(dx: area.width, dy: area.height)) }
        let up = CGVector(dx: 0, dy: 200)
        r.gesture { r.mouse(at: CGPoint(x: area.midX, y: area.midY), drag: up) }
        let st = stamps(r)
        check(st.count == 1 && near(st[0].bounds, area.offsetBy(dx: 0, dy: 200)) && isPaper(colour(r.page, red))
              && isRed(colour(r.page, CGPoint(x: red.x, y: red.y + 200))) && isBlue(colour(r.page, CGPoint(x: blue.x, y: blue.y + 200))),
              "region12: crop box at (250,350): area captured and moved in place")

        // light grey content is not mistaken for paper
        let lg = plain(size: CGSize(width: 400, height: 400), fill: CGRect(x: 100, y: 100, width: 100, height: 80), grey: 0.96).page(at: 0)!
        if case .ready = RegionMove.make(page: lg, rect: CGRect(x: 90, y: 90, width: 120, height: 100)) {
            check(true, "region13: a light grey rectangle on white is moved, not dropped")
        } else { check(false, "region13: a light grey rectangle on white is moved, not dropped") }
        if case .empty = RegionMove.make(page: lg, rect: CGRect(x: 250, y: 250, width: 100, height: 100)) {
            check(true, "region13: pure paper is still empty")
        } else { check(false, "region13: pure paper is still empty") }

        // huge page: samplers stay capped
        let big = plain(size: CGSize(width: 14400, height: 14400), fill: CGRect(x: 7000, y: 7000, width: 400, height: 400)).page(at: 0)!
        let whole = CGRect(x: 0, y: 0, width: 14400, height: 14400)
        let t = Date()
        let shot = RegionMove.capture(page: big, rect: whole)
        let outcome = RegionMove.make(page: big, rect: whole)
        var ready = false
        if case .ready = outcome { ready = true }
        let secs = Date().timeIntervalSince(t)
        check(PageSampler.sampleScale(for: whole) * (whole.width + 6) <= PageSampler.maxSide + 0.5 && (shot.map { max($0.w, $0.h) } ?? 99_999) <= Int(RegionMove.maxSide)
              && ready && secs < 30, "region14: 14400 pt page: rasters capped (<= 2048 / 4096 px), done in \(String(format: "%.1f", secs)) s")
    }

    private static func redaction(_ check: (Bool, String) -> Void) {
        let r = Rig(doc())
        let mark = Annotate.redactionMark(CGRect(x: 296, y: 400, width: 66, height: 105))  // caption + red half
        r.page.addAnnotation(mark)
        r.ws.tool = .region
        r.gesture { r.mouse(at: area.origin, drag: CGVector(dx: area.width, dy: area.height)) }
        r.gesture { r.mouse(at: CGPoint(x: area.midX, y: area.midY), drag: shift) }
        check(stamps(r).count == 1 && isBlack(colour(r.page, moved(red))) && isBlue(colour(r.page, moved(blue))),
              "region9: a pending redaction mark is burned into the moved area (black, no red)")
        check(Redactor.marks(on: r.page).count == 1 && mark.shouldDisplay, "region9: the mark stays pending and visible")
        guard let data = try? r.file.exportData(), let back = PDFDocument(data: data), let bp = back.page(at: 0) else {
            check(false, "region9: export and reopen"); return
        }
        check(!(bp.string ?? "").contains("Figure") && isBlack(colour(bp, moved(red))) && isBlack(colour(bp, red)),
              "region9: export burns the mark; the marked caption reaches the file nowhere")
    }
}
