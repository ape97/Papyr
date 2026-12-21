import AppKit
import PDFKit
import SwiftUI

/// Dragging objects must follow the pointer: time per drag event with a live window over a heavy scanned page.
@MainActor
enum SelfTestSpeed {
    /// A scan-like page: a noisy 300 dpi picture with real text on top.
    static func scan() -> PDFDocument {
        let w = 2480, h = 3508
        var seed: UInt32 = 7
        var px = [UInt8](repeating: 0, count: w * h)
        for i in px.indices { seed = seed &* 1_664_525 &+ 1_013_904_223; px[i] = UInt8(225 + (seed >> 28)) }
        let img = px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()! }
        var media = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
        for _ in 0..<3 {
            ctx.beginPDFPage(nil)
            ctx.draw(img, in: media)
            for i in 0..<45 {
                let l = CTLineCreateWithAttributedString(NSAttributedString(string: "Line \(i) with ordinary text across the page to select and move", attributes: [.font: NSFont(name: "Helvetica", size: 11)!]))
                ctx.textPosition = CGPoint(x: 60, y: 780 - CGFloat(i) * 16); CTLineDraw(l, ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }

    static func cpu() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000 + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1000
    }

    static func run(_ check: (Bool, String) -> Void) async {
        let rig = SelfTestMouse.Rig(scan())
        let live = ProcessInfo.processInfo.environment["PAPYR_ONSCREEN"] != nil      // PDFKit only redraws page tiles of a visible window
        rig.window.setFrameOrigin(live ? NSPoint(x: 100, y: 30) : NSPoint(x: -6000, y: -6000)); rig.window.orderFrontRegardless()
        defer { rig.window.orderOut(nil) }
        let page = rig.page
        let note = Annotate.note(at: CGPoint(x: 300, y: 700), text: "note")
        let line = Annotate.shape(.arrow, from: CGPoint(x: 100, y: 600), to: CGPoint(x: 260, y: 640), color: .red, width: 3, fill: nil)
        let rect = Annotate.shape(.rectangle, from: CGPoint(x: 100, y: 480), to: CGPoint(x: 260, y: 560), color: .blue, width: 2, fill: nil)
        let shot = RegionMove.make(page: page, rect: CGRect(x: 60, y: 200, width: 300, height: 120))
        var items: [(String, PDFAnnotation)] = [("note", note), ("arrow", line), ("rectangle", rect)]
        if case .ready(_, let stamp) = shot { items.append(("area", stamp)) }
        rig.gesture { rig.file.add(items.map { (page, $0.1) }, name: "add") }
        try? await Task.sleep(for: .milliseconds(1200))
        for (name, a) in items {
            let from = CGPoint(x: a.bounds.midX, y: a.bounds.midY), before = a.bounds
            let n = 40
            let c0 = cpu()
            var worst = 0.0, total = 0.0
            rig.gesture {
                rig.press(at: from)
                for i in 1...n {
                    let t0 = CACurrentMediaTime()
                    rig.dragTo(CGPoint(x: from.x + CGFloat(i) * 3, y: from.y - CGFloat(i) * 2))
                    CATransaction.flush()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
                    let ms = (CACurrentMediaTime() - t0) * 1000
                    worst = max(worst, ms); total += ms
                }
                let end = CGPoint(x: from.x + CGFloat(n) * 3, y: from.y - CGFloat(n) * 2)
                rig.dragTo(end, flags: .command)                    // exact place, without the alignment guides
                rig.release(at: end)
            }
            try? await Task.sleep(for: .milliseconds(400))
            let per = (cpu() - c0) / Double(n)
            print(String(format: "     speed %@: %.1f ms per drag event (worst %.1f), %.1f ms CPU per event", name, total / Double(n), worst, per))
            check(abs(a.bounds.minX - before.minX - CGFloat(n) * 3) < 0.5 && abs(a.bounds.minY - before.minY + CGFloat(n) * 2) < 0.5, "speed \(name): lands where it was dropped")
            check(total / Double(n) < 8 && per < 20, "speed \(name): dragging keeps up with the pointer")
        }
        await changes(check)
    }

    /// What one small change costs in a window with sidebar: long documents and heavy scans must not stall.
    private static func changes(_ check: (Bool, String) -> Void) async {
        let one = scan(), doc = PDFDocument()
        for i in 0..<400 { if let p = one.page(at: i % 3)?.copy() as? PDFPage { doc.insert(p, at: i) } }
        let data = doc.dataRepresentation()!
        let rig = SelfTestMouse.Rig(PDFDocument(data: data)!)
        let host = NSHostingView(rootView: SidebarView(ws: rig.ws))
        host.frame = NSRect(x: 0, y: 0, width: 180, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -7000, y: -6000)); window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(1500))
        var worst = 0.0, total = 0.0
        for i in 0..<12 {
            let a = Annotate.shape(.rectangle, from: CGPoint(x: 100, y: 100 + i * 20), to: CGPoint(x: 160, y: 110 + i * 20), color: .blue, width: 2, fill: nil)
            let t0 = CACurrentMediaTime()
            rig.gesture { rig.file.add(a, to: rig.page) }
            window.layoutIfNeeded(); CATransaction.flush()
            let ms = (CACurrentMediaTime() - t0) * 1000
            worst = max(worst, ms); total += ms
            try? await Task.sleep(for: .milliseconds(30))
        }
        let c0 = CACurrentMediaTime(); rig.ws.refreshRedactionCount(); let count = (CACurrentMediaTime() - c0) * 1000
        let t1 = CACurrentMediaTime(); _ = rig.page.thumbnail(of: CGSize(width: 240, height: 340), for: .cropBox); let thumb = (CACurrentMediaTime() - t1) * 1000
        print(String(format: "     speed change: %.1f ms (worst %.1f) in 400 scanned pages; redaction count %.1f ms, one thumbnail %.1f ms", total / 12, worst, count, thumb))
        check(!ThumbnailCache.isCurrent(rig.page), "speed: the picture of a changed page waits while things change")
        try? await Task.sleep(for: .milliseconds(900))
        check(ThumbnailCache.isCurrent(rig.page), "speed: then it is redrawn")
        check(total / 12 < 16, "speed: a change in a long scan shows within a frame")
    }
}
