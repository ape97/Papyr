import AppKit
import PDFKit

/// What is drawn above the page while objects are picked and dragged: selection frame, handles and a picture of the
/// dragged object. Plain layers, so following the pointer costs nothing; the page itself is not redrawn until the drop.
final class CanvasOverlay: NSView {
    private let cover = CALayer(), preview = CALayer()
    private let openFields = CAShapeLayer(), filledFields = CAShapeLayer()
    private let shape = CAShapeLayer(), guides = CAShapeLayer(), frameLine = CAShapeLayer(), handles = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
        for l in [openFields, filledFields, cover, preview, shape, guides, frameLine, handles] {
            l.isHidden = true
            l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "path": NSNull(), "hidden": NSNull(), "frame": NSNull(),
                         "backgroundColor": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(), "lineWidth": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(l)
        }
        preview.contentsGravity = .resize
        frameLine.fillColor = nil; frameLine.lineWidth = 1.5
        handles.fillColor = NSColor.white.cgColor; handles.lineWidth = 1.5
        guides.strokeColor = NSColor.systemPink.cgColor; guides.lineWidth = 1
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }          // clicks go to the page
    override var isFlipped: Bool { superview?.isFlipped ?? false }

    /// All changes of one update land in the same frame, without animations.
    func update(_ body: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    func setFrame(_ rect: CGRect?, handles points: [CGPoint] = []) {
        let accent = NSColor.controlAccentColor.cgColor
        frameLine.isHidden = rect == nil
        handles.isHidden = rect == nil || points.isEmpty
        guard let rect else { return }
        frameLine.strokeColor = accent
        frameLine.path = CGPath(rect: rect.insetBy(dx: -1, dy: -1), transform: nil)
        guard !points.isEmpty else { return }
        handles.strokeColor = accent
        let p = CGMutablePath()
        for c in points { p.addRect(CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)) }
        handles.path = p
    }

    /// Lines the dragged object has caught on, each from edge to edge of the page.
    func setGuides(_ lines: [(CGPoint, CGPoint)]) {
        guidesShown = lines.count
        guides.isHidden = lines.isEmpty
        guard !lines.isEmpty else { return }
        let p = CGMutablePath()
        for (a, b) in lines { p.move(to: a); p.addLine(to: b) }
        guides.path = p
    }

    private(set) var guidesShown = 0

    func setFields(open: [CGRect], filled: [CGRect]) {
        for (layer, rects, fill, line) in [(openFields, open, 0.13, 0.45), (filledFields, filled, 0.05, 0.2)] {
            layer.isHidden = rects.isEmpty
            guard !rects.isEmpty else { continue }
            let p = CGMutablePath()
            p.addRects(rects)
            layer.path = p
            layer.lineWidth = 1
            layer.fillColor = NSColor.controlAccentColor.withAlphaComponent(fill).cgColor
            layer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(line).cgColor
        }
    }

    /// Picture of the dragged object at `rect`; `image` nil keeps the current one.
    func setPreview(_ rect: CGRect?, image: CGImage? = nil) {
        preview.isHidden = rect == nil
        if let image { preview.contents = image }
        if let rect { preview.frame = rect } else { preview.contents = nil }
    }

    var previewFrame: CGRect? { preview.isHidden ? nil : preview.frame }

    func setCover(_ rect: CGRect?, color: NSColor = .white) {
        cover.isHidden = rect == nil
        guard let rect else { return }
        cover.backgroundColor = color.cgColor
        cover.frame = rect
    }

    func setShape(_ path: CGPath?, stroke: NSColor? = nil, width: CGFloat = 0, fill: NSColor? = nil, dash: [CGFloat] = [], evenOdd: Bool = false) {
        shape.isHidden = path == nil
        shape.path = path
        shape.strokeColor = stroke?.cgColor
        shape.fillColor = fill?.cgColor
        shape.lineWidth = width
        shape.lineDashPattern = dash.isEmpty ? nil : dash.map { NSNumber(value: Double($0)) }
        shape.lineCap = dash.isEmpty ? .round : .butt
        shape.lineJoin = .round
        shape.fillRule = evenOdd ? .evenOdd : .nonZero
    }
}

/// Pictures of single annotations for the drag preview.
enum AnnotationSnapshot {
    /// Space around the bounds that is part of the picture (line caps, arrow heads, borders).
    static let margin: CGFloat = 6

    /// The annotation as the reader sees it, `margin` points larger than its bounds on every side.
    static func image(_ a: PDFAnnotation, on page: PDFPage, scale: CGFloat) -> CGImage? {
        image(rect: a.bounds, on: page, scale: scale) { ctx in
            if a.page == nil { ctx.concatenate(page.transform(for: .cropBox)) }     // PDFKit only knows the page of attached ones
            a.draw(with: .cropBox, in: ctx)
        }
    }

    /// `draw` gets a context in display space (upright, crop box at the origin).
    static func image(rect: CGRect, on page: PDFPage, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let d = rect.applying(page.transform(for: .cropBox)).insetBy(dx: -margin, dy: -margin)
        let s = min(scale, 4096 / max(d.width, d.height, 1))
        guard let ctx = CGContext(data: nil, width: PageGeometry.pixels((d.width * s).rounded(.up)), height: PageGeometry.pixels((d.height * s).rounded(.up)),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(ctx.width) / d.width, y: CGFloat(ctx.height) / d.height)
        ctx.translateBy(x: -d.minX, y: -d.minY)
        draw(ctx)
        return ctx.makeImage()
    }
}
