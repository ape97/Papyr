import AppKit
import PDFKit

/// Renders small page regions to read their colours.
enum PageSampler {
    /// Most common colour just outside `rect` – the paper colour behind a piece of text.
    static func backgroundColor(page: PDFPage, rect: CGRect) -> NSColor {
        let scale = sampleScale(for: rect)
        guard let r = raster(page: page, rect: rect.insetBy(dx: -3, dy: -3), scale: scale) else { return .white }
        let w = r.w, h = r.h, data = r.data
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

    /// 2 px/pt, lower for big areas so the raster's long side stays <= `maxSide` (huge crop boxes would need gigabytes).
    static let maxSide: CGFloat = 2048
    static func sampleScale(for rect: CGRect) -> CGFloat {
        min(2, maxSide / max(rect.width + 6, rect.height + 6, 1))
    }

    /// sRGB bytes (RGBA, row 0 = top) of a page region in page space, white underneath; rotation-safe.
    /// `transform` maps the raster's coordinate space to page space (to read sideways text upright).
    static func raster(page: PDFPage, rect: CGRect, scale: CGFloat, transform: CGAffineTransform = .identity) -> (data: [UInt8], w: Int, h: Int)? {
        let w = PageGeometry.pixels((rect.width * scale).rounded(.up), lo: 4, hi: 8192), h = PageGeometry.pixels((rect.height * scale).rounded(.up), lo: 4, hi: 8192)
        var data = [UInt8](repeating: 255, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            ctx.concatenate(transform.inverted())
            ctx.concatenate(page.transform(for: .cropBox).inverted())     // page.draw applies rotation and crop offset
            page.draw(with: .cropBox, to: ctx)
            return true
        }
        return ok ? (data, w, h) : nil
    }
}
