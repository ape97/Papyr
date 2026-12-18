import AppKit
import PDFKit

/// Renders small page regions to read their colours.
enum PageSampler {
    /// Most common colour just outside `rect` – the paper colour behind a piece of text.
    static func backgroundColor(page: PDFPage, rect: CGRect) -> NSColor {
        let scale: CGFloat = 2
        let area = rect.insetBy(dx: -3, dy: -3)
        let w = max(Int(ceil(area.width * scale)), 4), h = max(Int(ceil(area.height * scale)), 4)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return .white }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let box = page.bounds(for: .cropBox)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -(area.minX - box.minX), y: -(area.minY - box.minY))
        page.draw(with: .cropBox, to: ctx)

        var buckets: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        let ring = 3
        for y in 0..<h {
            for x in 0..<w where x < ring || y < ring || x >= w - ring || y >= h - ring {
                let o = (y * w + x) * 4
                let r = Int(data[o]), g = Int(data[o + 1]), b = Int(data[o + 2])
                let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
                var e = buckets[key] ?? (0, 0, 0, 0)
                e.n += 1; e.r += r; e.g += g; e.b += b
                buckets[key] = e
            }
        }
        guard let top = buckets.values.max(by: { $0.n < $1.n }), top.n > 0 else { return .white }
        return NSColor(srgbRed: CGFloat(top.r / top.n) / 255, green: CGFloat(top.g / top.n) / 255,
                       blue: CGFloat(top.b / top.n) / 255, alpha: 1)
    }
}
