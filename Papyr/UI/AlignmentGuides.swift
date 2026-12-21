import PDFKit

/// Lines a moved or resized object catches on: middle of the page, margins of written text, edges and middles of the
/// other objects. Collected once per drag, in page space.
struct AlignmentGuides {
    private var xs: [CGFloat] = [], ys: [CGFloat] = []
    /// Where the object caught (nil: free).
    private(set) var x: CGFloat?, y: CGFloat?

    init() {}

    init(on page: PDFPage, without dragged: PDFAnnotation, margin: CGFloat?) {
        let box = page.bounds(for: .cropBox)
        func add(_ r: CGRect) { xs += [r.midX, r.minX, r.maxX]; ys += [r.midY, r.minY, r.maxY] }
        xs = [box.midX]; ys = [box.midY]
        if let margin { add(box.insetBy(dx: margin, dy: margin)) }
        for a in page.annotations where a !== dragged && a.shouldDisplay && Annotate.isEditable(a) && !a.isMarkup && a.contents != Role.cover { add(a.bounds) }
    }

    private static func nearest(_ lines: [CGFloat], to edges: [CGFloat], reach: CGFloat) -> (line: CGFloat, by: CGFloat)? {
        var best: (line: CGFloat, by: CGFloat)?
        for l in lines { for e in edges where abs(l - e) < min(reach, best.map { abs($0.by) } ?? .infinity) { best = (l, l - e) } }
        return best
    }

    mutating func free() { x = nil; y = nil }

    /// A moved object: each direction catches on its own.
    mutating func snap(_ r: CGRect, reach: CGFloat) -> CGRect {
        let h = Self.nearest(xs, to: [r.midX, r.minX, r.maxX], reach: reach), v = Self.nearest(ys, to: [r.midY, r.minY, r.maxY], reach: reach)
        x = h?.line; y = v?.line
        return r.offsetBy(dx: h?.by ?? 0, dy: v?.by ?? 0)
    }

    /// A dragged corner. With `anchor` the proportions stay, so only the nearer line counts and the corner slides along the diagonal.
    mutating func snap(corner c: CGPoint, keeping anchor: CGPoint?, reach: CGFloat) -> CGPoint {
        var h = Self.nearest(xs, to: [c.x], reach: reach), v = Self.nearest(ys, to: [c.y], reach: reach)
        if let a = anchor {
            if let dx = h?.by, let dy = v?.by { if abs(dx) <= abs(dy) { v = nil } else { h = nil } }
            x = h?.line; y = v?.line
            var k: CGFloat = 1
            if let line = h?.line { k = (line - a.x) / (c.x - a.x) } else if let line = v?.line { k = (line - a.y) / (c.y - a.y) }
            guard k.isFinite, k > 0 else { free(); return c }
            return CGPoint(x: a.x + (c.x - a.x) * k, y: a.y + (c.y - a.y) * k)
        }
        x = h?.line; y = v?.line
        return CGPoint(x: h?.line ?? c.x, y: v?.line ?? c.y)
    }
}
