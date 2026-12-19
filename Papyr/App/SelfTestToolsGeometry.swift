import AppKit
import PDFKit

/// Page tools: annotation geometry on rotated and scaled pages, JPEG metadata stripping, long split names, undo of
/// N-up links.
@MainActor
extension SelfTestTools {
    static func geometry(_ check: Check) {
        let letter = PageTools.Paper.letter.size
        let land = CGSize(width: a4.height, height: a4.width)
        let s90 = min(land.width / letter.height, land.height / letter.width)
        let ox = (land.width - letter.height * s90) / 2, oy = (land.height - letter.width * s90) / 2
        // Expected maps derived by hand: /Rotate 90 shows (x, y) at (y, W - x); /Rotate 270 at (H - y, x); then fit.
        let rot90 = { (p: CGPoint) in CGPoint(x: ox + s90 * p.y, y: oy + s90 * (letter.width - p.x)) }
        let rot270 = { (p: CGPoint) in CGPoint(x: ox + s90 * (letter.height - p.y), y: oy + s90 * p.x) }
        let s0 = min(a4.width / letter.width, a4.height / letter.height)
        let up = { (p: CGPoint) in CGPoint(x: (a4.width - letter.width * s0) / 2 + s0 * p.x, y: (a4.height - letter.height * s0) / 2 + s0 * p.y) }
        for (rotation, map) in [(90, rot90), (270, rot270), (0, up)] {
            guard let page = annotatedLetter(rotation: rotation), let out = try? PageTools.resize(page, .init(target: .paper(.a4))),
                  let new = out.page(at: 0) else { check(false, "geometry fixture \(rotation)"); continue }
            let tag = rotation == 0 ? "scaled Letter -> A4" : "/Rotate \(rotation) + scale"
            let saved = SelfTest.roundTrip(out)
            for (label, p) in [("as rebuilt", new), ("after save", saved.page(at: 0)!)] {
                let ink = p.annotations.first { $0.type == "Ink" }, line = p.annotations.first { $0.type == "Line" }
                let mark = p.annotations.first { $0.type == "Highlight" }
                let inkBox = ink?.paths?.first.map { $0.bounds.offsetBy(dx: ink!.bounds.minX, dy: ink!.bounds.minY) }
                let wantInk = box([map(CGPoint(x: 100, y: 100)), map(CGPoint(x: 100, y: 300))])
                check(inkBox.map { abs($0.midX - wantInk.midX) < 2 && abs($0.midY - wantInk.midY) < 2 && abs($0.width - wantInk.width) < 3 && abs($0.height - wantInk.height) < 3 } == true,
                      "\(tag): ink path mapped (\(label))")
                let o = line?.bounds.origin ?? .zero
                let a = line.map { CGPoint(x: $0.startPoint.x + o.x, y: $0.startPoint.y + o.y) }, b = line.map { CGPoint(x: $0.endPoint.x + o.x, y: $0.endPoint.y + o.y) }
                check(a.map { dist($0, map(CGPoint(x: 400, y: 100))) < 1 } == true && b.map { dist($0, map(CGPoint(x: 400, y: 500))) < 1 } == true,
                      "\(tag): line end points mapped (\(label))")
                let quads = (mark?.quadrilateralPoints ?? []).map { CGPoint(x: $0.pointValue.x + mark!.bounds.minX, y: $0.pointValue.y + mark!.bounds.minY) }
                let want = [(200, 620), (350, 620), (200, 600), (350, 600)].map { map(CGPoint(x: $0.0, y: $0.1)) }
                check(quads.count == 4 && want.allSatisfy { w in quads.contains { dist($0, w) < 1 } }, "\(tag): highlight quad points mapped (\(label))")
            }
            if rotation == 90 {
                let i = colorNear(new, rot90(CGPoint(x: 100, y: 200)), isRed)
                check(i != nil, "/Rotate 90: ink drawn where the content went (offset \(String(describing: i)))")
                let l = colorNear(new, rot90(CGPoint(x: 400, y: 300)), isBlue)
                check(l != nil, "/Rotate 90: line drawn where the content went (offset \(String(describing: l)))")
                let h = rgb(new, rot90(CGPoint(x: 275, y: 610)).x, rot90(CGPoint(x: 275, y: 610)).y)
                check(h.r > 200 && h.g > 200 && h.b < 150, "/Rotate 90: highlight drawn where the content went (\(h))")
            }
        }
        jpegMetadata(check)
        longSplitNames(check)
        nupUndoLinks(check)
    }

    /// Offset (within 3 pt) of the nearest pixel around `p` that passes `test`; one render.
    static func colorNear(_ page: PDFPage, _ p: CGPoint, _ test: ((r: Int, g: Int, b: Int)) -> Bool) -> CGPoint? {
        let size = PageGeometry.displaySize(page)
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
        page.draw(with: .cropBox, to: ctx)
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        var best: CGPoint?
        for dy in -3...3 {
            for dx in -3...3 {
                guard let c = rep.colorAt(x: Int(p.x) + dx, y: Int(size.height - p.y) - dy)?.usingColorSpace(.sRGB),
                      test((Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))) else { continue }
                let o = CGPoint(x: dx, y: dy)
                if best.map({ hypot($0.x, $0.y) > hypot(o.x, o.y) }) ?? true { best = o }
            }
        }
        return best
    }

    static func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    static func box(_ p: [CGPoint]) -> CGRect {
        let xs = p.map(\.x), ys = p.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Letter page with /Rotate, an ink stroke (100,100)-(100,300), a line (400,100)-(400,500) and a highlight over
    /// (200,600)-(350,620), all in page space; saved and re-read.
    static func annotatedLetter(rotation: Int) -> PDFDocument? {
        let doc = make([(PageTools.Paper.letter.size, { (_: CGContext, _: CGSize) in })])
        guard let page = doc.page(at: 0), let ink = Annotate.ink(points: [CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 300)], color: NSColor(cgColor: red)!, width: 6) else { return nil }
        page.rotation = rotation
        page.addAnnotation(ink)
        page.addAnnotation(Annotate.shape(.line, from: CGPoint(x: 400, y: 100), to: CGPoint(x: 400, y: 500), color: NSColor(cgColor: blue)!, width: 4, fill: nil))
        let r = CGRect(x: 200, y: 600, width: 150, height: 20)
        let mark = PDFAnnotation(bounds: r, forType: .highlight, withProperties: nil)
        mark.color = .yellow
        mark.quadrilateralPoints = [NSValue(point: CGPoint(x: 0, y: r.height)), NSValue(point: CGPoint(x: r.width, y: r.height)),
                                    NSValue(point: .zero), NSValue(point: CGPoint(x: r.width, y: 0))]
        page.addAnnotation(mark)
        return SelfTest.roundTrip(doc)
    }

    static func jpegMetadata(_ check: Check) {
        let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(blue); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        let props: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.1, kCGImagePropertyGPSLatitudeRef: "N",
                                                                      kCGImagePropertyGPSLongitude: 11.5, kCGImagePropertyGPSLongitudeRef: "E"],
                                      kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret place"]]
        CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        let jpeg = data as Data
        let gps = { (d: Data) -> Bool in
            guard let src = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return false }
            return p[kCGImagePropertyGPSDictionary] != nil
        }
        let clean = PageTools.strippedJPEG(jpeg)
        let decoded = clean.flatMap { NSBitmapImageRep(data: $0) }
        check(gps(jpeg) && jpeg.range(of: Data("Exif".utf8)) != nil && clean.map { !gps($0) && $0.range(of: Data("Exif".utf8)) == nil } == true
              && decoded?.pixelsWide == 64 && decoded?.pixelsHigh == 48, "JPEG metadata stripped losslessly (EXIF/GPS gone, image decodes)")
        check(PageTools.strippedJPEG(Data([0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF])) == nil, "broken JPEG markers are refused, not read past the end")
    }

    static func longSplitNames(_ check: Check) {
        let doc = make((0..<200).map { _ in (CGSize(width: 100, height: 100), { (_: CGContext, _: CGSize) in }) })
        let odd = Array(stride(from: 0, to: 200, by: 2))
        let parts = (try? PageTools.splitParts(doc, .ranges([odd, odd.map { $0 + 1 }, [3]]), baseName: String(repeating: "Ä", count: 200))) ?? []
        let names = parts.map { $0.name + ".pdf" }
        check(PageTools.rangeLabel(odd).count > 255 && names.count == 3 && names.allSatisfy { $0.utf8.count <= 255 && !$0.contains("/") }
              && Set(names).count == 3 && names[0].contains("part 1") && names[2].hasSuffix("(pages 4).pdf"), "split: long range list names cut below 255 bytes (\(names.map(\.utf8.count)))")
    }

    static func nupUndoLinks(_ check: Check) {
        let doc = numbered(4)
        let root = PDFOutline(), item = PDFOutline()
        item.label = "Third"; item.destination = PDFDestination(page: doc.page(at: 2)!, at: .zero)
        root.insertChild(item, at: 0); doc.outlineRoot = root
        let first = doc.page(at: 0)!
        guard let r = try? PageTools.nupPlan(doc, .init(perSheet: 4)) else { check(false, "n-up undo fixture"); return }
        let undo = r.plan.inverse(of: doc)
        r.plan.apply(to: doc)
        let onSheet = doc.outlineRoot?.child(at: 0)?.destination?.page === doc.page(at: 0)
        undo.apply(to: doc)
        check(onSheet && doc.pageCount == 4 && doc.outlineRoot?.child(at: 0)?.destination?.page === first, "n-up undo: links to a sheet go to its first page")
    }
}
