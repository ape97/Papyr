import AppKit
import PDFKit

/// Live-view sharpness: PDFKit draws annotations into their own layers at 1 pixel per point and scales them up, so
/// a moved/retyped line looked blurry next to page text on Retina. Renders those layers as composited (their backing
/// bitmaps) and compares edge softness with the same line drawn as page text. The window has to be ordered in
/// (far off screen, not activated): PDFKit builds no annotation layers otherwise.
@MainActor
enum SelfTestSharp {
    private static let text = "Second line of text"

    static func run(_ check: (Bool, String) -> Void) async {
        let doc = SelfTestText.fixture(.init(name: "sharp", text: text, font: "Helvetica", size: 14, at: CGPoint(x: 72, y: 700)))
        let canvas = CanvasView()
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 700, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        canvas.document = doc
        canvas.configure()
        canvas.autoScales = false
        canvas.scaleFactor = 1.5
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let page = doc.page(at: 0)!
        let box = TextLineAnnotation(text: text, font: NSFont(name: "Helvetica", size: 14)!, color: .black, kern: 0, baseline: CGPoint(x: 72, y: 600))
        page.addAnnotation(box)
        canvas.go(to: box.bounds.insetBy(dx: -40, dy: -140), on: page)

        let backing = window.backingScaleFactor
        var k = backing * canvas.scaleFactor
        guard let layer = await effectLayer(in: canvas, scale: k) else { return check(false, "annotation layer appears in the live view") }
        let ref = { soft(reference(page, rect: box.bounds.offsetBy(dx: 0, dy: 100), scale: k)) }
        var s = soft(render(layer, scale: k)), r = ref()
        print("     sharpness: annotation \(s) vs page text \(r) soft edge px at \(k)x (layer scale \(layer.contentsScale))")
        check(r > 0 && Double(s) <= Double(r) * 1.4, "moved text renders as sharp as page text in the live view (\(backing)x screen, zoom 1.5)")

        // the metric must see the 1x bitmap PDFKit makes on its own
        layer.contentsScale = 1; layer.setNeedsDisplay(); layer.displayIfNeeded()
        let blurred = soft(render(layer, scale: k))
        check(Double(blurred) > Double(r) * 2, "sharpness check detects a 1x annotation layer (\(blurred) vs \(r))")

        // zooming in re-renders at the new density; moving keeps it
        canvas.scaleFactor = 2.5
        k = backing * canvas.scaleFactor
        box.bounds = box.bounds.offsetBy(dx: 10, dy: 0)
        canvas.go(to: box.bounds.insetBy(dx: -40, dy: -140), on: page)
        if let l = await effectLayer(in: canvas, scale: k) {
            s = soft(render(l, scale: k)); r = ref()
            check(Double(s) <= Double(r) * 1.4, "moved text stays sharp after zooming in (\(s) vs \(r))")
        } else { check(false, "annotation layer follows the zoom") }

        // saved and reopened: PDFKit's own FreeText class with the stored appearance
        canvas.document = SelfTest.roundTrip(doc)
        canvas.scaleFactor = 1.5
        k = backing * canvas.scaleFactor
        let reopened = canvas.document!.page(at: 0)!
        canvas.go(to: box.bounds.insetBy(dx: -40, dy: -140), on: reopened)
        if let l = await effectLayer(in: canvas, scale: k) {
            s = soft(render(l, scale: k)); r = soft(reference(reopened, rect: box.bounds.offsetBy(dx: 0, dy: 100), scale: k))
            check(Double(s) <= Double(r) * 1.4, "reopened text annotation renders sharp (\(s) vs \(r))")
        } else { check(false, "reopened annotation layer appears") }
    }

    /// The annotation's layer once PDFKit has built it and the canvas has raised it to `scale` (≤ 3 s).
    private static func effectLayer(in view: NSView, scale: CGFloat) async -> CALayer? {
        func find(_ l: CALayer) -> CALayer? {
            if NSStringFromClass(type(of: l)).hasSuffix("AnnotationEffect") { return l }
            for s in l.sublayers ?? [] { if let f = find(s) { return f } }
            return nil
        }
        for _ in 0..<60 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if let l = view.layer.flatMap(find), l.contentsScale >= scale - 0.01 {
                l.displayIfNeeded()
                return l
            }
        }
        return view.layer.flatMap(find)
    }

    private static func context(_ size: CGSize, scale: CGFloat) -> CGContext {
        let ctx = CGContext(data: nil, width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        return ctx
    }

    /// The layer as composited: its backing bitmap, scaled to `scale` pixels per point.
    private static func render(_ layer: CALayer, scale: CGFloat) -> CGContext {
        let ctx = context(layer.bounds.size, scale: scale)
        layer.render(in: ctx)
        return ctx
    }

    private static func reference(_ page: PDFPage, rect: CGRect, scale: CGFloat) -> CGContext {
        let ctx = context(rect.size, scale: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        page.draw(with: .mediaBox, to: ctx)
        return ctx
    }

    /// Pixels between ink and paper: few on crisp edges, many on an upscaled bitmap.
    private static func soft(_ ctx: CGContext) -> Int {
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var n = 0
        for y in 0..<ctx.height {
            let row = data + y * ctx.bytesPerRow
            for x in 0..<ctx.width {
                let l = (Int(row[x * 4]) + Int(row[x * 4 + 1]) + Int(row[x * 4 + 2])) / 3
                if l > 50, l < 205 { n += 1 }
            }
        }
        return n
    }
}
