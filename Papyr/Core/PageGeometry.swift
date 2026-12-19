import AppKit
import PDFKit

/// Page-space helpers that respect /Rotate and a non-zero crop box origin.
enum PageGeometry {
    /// Size of the page as the reader sees it (rotation applied).
    static func displaySize(_ page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
    }

    /// Maps a rect from page space into the upright, origin-zero space of the rotated page.
    static func toDisplay(_ r: CGRect, on page: PDFPage) -> CGRect {
        let b = page.bounds(for: .cropBox)
        let x0 = r.minX - b.minX, y0 = r.minY - b.minY, x1 = r.maxX - b.minX, y1 = r.maxY - b.minY
        let W = b.width, H = b.height
        func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            switch ((page.rotation % 360) + 360) % 360 {
            case 90: return CGPoint(x: y, y: W - x)
            case 180: return CGPoint(x: W - x, y: H - y)
            case 270: return CGPoint(x: H - y, y: x)
            default: return CGPoint(x: x, y: y)
            }
        }
        let p = map(x0, y0), q = map(x1, y1)
        return CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
    }

    /// A size or count from file or caller data as Int, clamped to `lo...hi` (NaN -> `lo`); never traps like Int(_:).
    static func pixels(_ v: CGFloat, lo: Int = 1, hi: Int = 1 << 20) -> Int {
        guard v.isFinite else { return v == .infinity ? hi : lo }
        return Int(min(max(v, CGFloat(lo)), CGFloat(hi)))
    }

    /// Re-encodes as JPEG so the PDF context embeds compressed data instead of raw pixels.
    static func jpegBacked(_ image: CGImage, quality: CGFloat = 0.85) -> CGImage {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), let src = CGImageSourceCreateWithData(data, nil),
              let out = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return image }
        return out
    }
}
