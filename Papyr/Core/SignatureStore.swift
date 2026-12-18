import AppKit
import SwiftUI

struct SavedSignature: Identifiable, Codable, Equatable {
    var id = UUID()
    var label: String
    var added = Date()
    var fileName: String { "\(id.uuidString).png" }
}

/// Saved signatures, initials and stamps: transparent PNGs in Application Support.
@Observable
final class SignatureStore {
    static let shared = SignatureStore()

    private(set) var items: [SavedSignature] = []
    private let folder: URL
    private var cache: [UUID: CGImage] = [:]

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Papyr/Signatures", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL), let list = try? JSONDecoder().decode([SavedSignature].self, from: data) {
            items = list
        }
    }

    private var indexURL: URL { folder.appendingPathComponent("index.json") }

    func image(for item: SavedSignature) -> CGImage? {
        if let c = cache[item.id] { return c }
        guard let src = CGImageSourceCreateWithURL(folder.appendingPathComponent(item.fileName) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        cache[item.id] = img
        return img
    }

    @discardableResult
    func add(_ image: CGImage, label: String) -> SavedSignature? {
        let item = SavedSignature(label: label)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        do { try png.write(to: folder.appendingPathComponent(item.fileName), options: .atomic) } catch { return nil }
        items.append(item)
        cache[item.id] = image
        save()
        return item
    }

    func remove(_ item: SavedSignature) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.fileName))
        items.removeAll { $0 == item }
        cache[item.id] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: indexURL, options: .atomic) }
    }

    // MARK: Creating signature images

    static let ink = NSColor(srgbRed: 0.06, green: 0.12, blue: 0.45, alpha: 1)

    static var scriptFonts: [String] {
        ["Snell Roundhand", "Bradley Hand", "Noteworthy", "Zapfino", "Savoye LET", "Apple Chancery", "Brush Script MT", "Segoe Script"]
            .filter { NSFont(name: $0, size: 12) != nil }
    }

    /// Strokes drawn in a pad (points in view space, y up) → tight transparent bitmap.
    static func image(strokes: [[CGPoint]], color: NSColor = ink, width: CGFloat = 3) -> CGImage? {
        let pts = strokes.flatMap { $0 }
        guard pts.count > 1 else { return nil }
        let minX = pts.map(\.x).min()!, maxX = pts.map(\.x).max()!, minY = pts.map(\.y).min()!, maxY = pts.map(\.y).max()!
        let pad = width + 2, scale: CGFloat = 3
        let w = Int(((maxX - minX) + 2 * pad) * scale), h = Int(((maxY - minY) + 2 * pad) * scale)
        guard w > 2, h > 2, let ctx = bitmap(w, h) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -minX + pad, y: -minY + pad)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        for s in strokes where s.count > 1 {
            ctx.addPath(Annotate.smoothPath(s).cgPath)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    static func image(text: String, fontName: String, color: NSColor = ink) -> CGImage? {
        guard !text.isEmpty, let font = NSFont(name: fontName, size: 96) else { return nil }
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attr)
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let pad: CGFloat = 8
        guard let ctx = bitmap(Int(b.width + 2 * pad), Int(b.height + 2 * pad)) else { return nil }
        ctx.textPosition = CGPoint(x: pad - b.minX, y: pad - b.minY)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    /// Photo or scan of a handwritten signature: paper becomes transparent, strokes take the ink colour.
    static func image(photo: NSImage, color: NSColor = ink) -> CGImage? {
        guard var cg = photo.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        if max(cg.width, cg.height) > 1400 {
            let k = 1400 / CGFloat(max(cg.width, cg.height))
            guard let c = bitmap(Int(CGFloat(cg.width) * k), Int(CGFloat(cg.height) * k)) else { return nil }
            c.interpolationQuality = .high
            c.draw(cg, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
            guard let small = c.makeImage() else { return nil }
            cg = small
        }
        let w = cg.width, h = cg.height
        guard let ctx = bitmap(w, h), let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lums = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            let a = Double(data[o + 3]) / 255
            lums[i] = a == 0 ? 255 : UInt8(min(255, (0.299 * Double(data[o]) + 0.587 * Double(data[o + 1]) + 0.114 * Double(data[o + 2])) / max(a, 0.01)))
        }
        let paper = Double(lums.sorted()[lums.count * 9 / 10])      // brightest tenth = paper level
        let cr = UInt8(color.redComponent * 255), cgc = UInt8(color.greenComponent * 255), cb = UInt8(color.blueComponent * 255)
        for i in 0..<(w * h) {
            let darkness = max(0, min(1, (paper - Double(lums[i])) / max(paper * 0.55, 1)))
            let alpha = UInt8(darkness * 255)
            let o = i * 4
            data[o] = UInt8(Double(cr) * darkness); data[o + 1] = UInt8(Double(cgc) * darkness)
            data[o + 2] = UInt8(Double(cb) * darkness); data[o + 3] = alpha
        }
        return cropToContent(ctx.makeImage())
    }

    private static func bitmap(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: max(w, 1), height: max(h, 1), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func cropToContent(_ image: CGImage?) -> CGImage? {
        guard let image, let ctx = bitmap(image.width, image.height), let d = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var minX = image.width, maxX = -1, minY = image.height, maxY = -1
        for y in 0..<image.height {
            for x in 0..<image.width where d[(y * ctx.bytesPerRow) + x * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let rect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1).insetBy(dx: -4, dy: -4)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return image.cropping(to: rect)
    }
}
