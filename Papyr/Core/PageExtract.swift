import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Blank page detection, split and embedded image extraction (see PageTools).
extension PageTools {
    // MARK: Blank pages

    /// Share of the page covered by ink (0...1): page content (no annotations) rendered in grey at `dpi`; pixels
    /// darker than near-white count, but only in connected blobs of at least `minBlob` pixels, so scanner specks and
    /// dust are ignored while a thin line still counts.
    static func inkCoverage(_ page: PDFPage, dpi: CGFloat = 40, minBlob: Int = 6) -> Double {
        let size = PageGeometry.displaySize(page)
        var scale = dpi / 72
        let maxPixels: CGFloat = 2_000_000
        if size.width * size.height * scale * scale > maxPixels { scale = sqrt(maxPixels / (size.width * size.height)) }
        let w = max(Int(size.width * scale), 1), h = max(Int(size.height * scale), 1)
        var px = [UInt8](repeating: 255, count: w * h)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
            drawPage(page, in: ctx, annotations: false)
            return true
        }
        guard ok else { return 1 }
        var ink = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where px[i] < 230 { ink[i] = true }
        var seen = [Bool](repeating: false, count: w * h)
        var counted = 0
        var stack: [Int] = []
        for start in 0..<(w * h) where ink[start] && !seen[start] {
            var blob = 0
            stack.append(start); seen[start] = true
            while let i = stack.popLast() {
                blob += 1
                let x = i % w, y = i / w
                for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                        let j = ny * w + nx
                        if ink[j] && !seen[j] { seen[j] = true; stack.append(j) }
                    }
                }
            }
            if blob >= minBlob { counted += blob }
        }
        return Double(counted) / Double(w * h)
    }

    /// 0-based pages that look empty: ink coverage at most `threshold` (default 0.05 % of the page). With
    /// `keepAnnotated`, pages that carry visible annotations (notes, drawings, form fields) are kept.
    static func blankPages(in doc: PDFDocument, threshold: Double = 0.0005, keepAnnotated: Bool = true, pages: [Int]? = nil) throws -> [Int] {
        try checkReadable(doc)
        return try indices(pages, in: doc).filter { i in
            autoreleasepool {
                guard let p = doc.page(at: i) else { return false }
                if keepAnnotated && p.annotations.contains(where: { $0.type != "Link" && $0.shouldDisplay }) { return false }
                return inkCoverage(p) <= threshold
            }
        }
    }

    /// Copy of `doc` without `pages` (at least one page stays).
    static func removing(_ pages: [Int], from doc: PDFDocument) throws -> PDFDocument {
        let drop = Set(pages)
        guard drop.count < doc.pageCount else { throw Failure.invalid(String(localized: "Every page would be removed.")) }
        let work = try editableCopy(doc)
        for i in drop.sorted(by: >) where i < work.pageCount { work.removePage(at: i) }
        return work
    }

    // MARK: Split

    enum SplitMode {
        /// A new file every N pages.
        case every(Int)
        /// One file per list of 0-based pages.
        case ranges([[Int]])
        /// Odd pages and even pages (two files).
        case oddEven
        /// Parts of at most this many bytes (approximate; a single bigger page gets its own part).
        case maxBytes(Int)
        /// One file per top-level bookmark (pages before the first one join the first part).
        case bookmarks
    }

    struct SplitPart {
        /// File name without extension, e.g. "report (part 2)".
        let name: String
        /// 0-based pages.
        let pages: [Int]
    }

    /// "1-3,5".
    static func rangeLabel(_ pages: [Int]) -> String {
        let s = pages.map { $0 + 1 }.sorted()
        var parts: [String] = []
        var i = 0
        while i < s.count {
            var j = i
            while j + 1 < s.count, s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(i == j ? "\(s[i])" : "\(s[i])-\(s[j])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }

    /// A file-name-safe version of a label (no slashes, colons or control characters, at most 60 characters).
    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = s.components(separatedBy: bad).joined(separator: "-").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let t = String(cleaned.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return t.isEmpty ? "untitled" : t
    }

    /// Approximate file size of one page on its own (shared fonts are counted for every page, so sums overestimate).
    static func pageBytes(_ doc: PDFDocument, _ i: Int) -> Int {
        autoreleasepool {
            guard let c = doc.page(at: i)?.copy() as? PDFPage else { return 0 }
            let one = PDFDocument()
            one.insert(c, at: 0)
            return one.dataRepresentation()?.count ?? 0
        }
    }

    static func splitParts(_ doc: PDFDocument, _ mode: SplitMode, baseName: String) throws -> [SplitPart] {
        try checkReadable(doc)
        let n = doc.pageCount
        let base = safeName(baseName)
        func numbered(_ groups: [[Int]]) -> [SplitPart] {
            groups.enumerated().map { SplitPart(name: "\(base) (part \($0 + 1))", pages: $1) }
        }
        switch mode {
        case .every(let k):
            guard k >= 1 else { throw Failure.invalid(String(localized: "Pages per file must be at least 1.")) }
            return numbered(stride(from: 0, to: n, by: k).map { Array($0..<min($0 + k, n)) })
        case .ranges(let list):
            guard !list.isEmpty else { throw Failure.nothingToDo }
            return try list.map { g in
                guard !g.isEmpty else { throw Failure.invalid(String(localized: "A range selects no pages.")) }
                _ = try indices(g, in: doc)
                return SplitPart(name: "\(base) (pages \(rangeLabel(g)))", pages: g)
            }
        case .oddEven:
            let odd = stride(from: 0, to: n, by: 2).map { $0 }, even = stride(from: 1, to: n, by: 2).map { $0 }
            return [SplitPart(name: "\(base) (odd pages)", pages: odd)] + (even.isEmpty ? [] : [SplitPart(name: "\(base) (even pages)", pages: even)])
        case .maxBytes(let limit):
            guard limit >= 10_000 else { throw Failure.invalid(String(localized: "The size limit must be at least 10 KB.")) }
            var groups: [[Int]] = [[]]
            var sum = 0
            for i in 0..<n {
                let b = pageBytes(doc, i)
                if !groups[groups.count - 1].isEmpty && sum + b > limit { groups.append([]); sum = 0 }
                groups[groups.count - 1].append(i)
                sum += b
            }
            return numbered(groups)
        case .bookmarks:
            var starts: [(Int, String)] = []
            if let root = doc.outlineRoot {
                for k in 0..<root.numberOfChildren {
                    guard let c = root.child(at: k), let p = ((c.action as? PDFActionGoTo)?.destination ?? c.destination)?.page else { continue }
                    let i = doc.index(for: p)
                    if i != NSNotFound, !starts.contains(where: { $0.0 == i }) { starts.append((i, c.label ?? "")) }
                }
            }
            starts.sort { $0.0 < $1.0 }
            guard !starts.isEmpty else { throw Failure.invalid(String(localized: "The document has no bookmarks to split by.")) }
            return starts.enumerated().map { k, s in
                let from = k == 0 ? 0 : s.0, to = k + 1 < starts.count ? starts[k + 1].0 : n
                return SplitPart(name: "\(base) (\(String(format: "%02d", k + 1)) \(safeName(s.1)))", pages: Array(from..<to))
            }
        }
    }

    /// Parts as documents (page copies, internal links kept within a part, Info copied). Pages with pending
    /// redactions are refused: write bytes through PDFFile.exportSplit, which burns them in first.
    static func split(_ doc: PDFDocument, _ mode: SplitMode, baseName: String) throws -> [(name: String, document: PDFDocument)] {
        let parts = try splitParts(doc, mode, baseName: baseName)
        try refusePendingRedactions(doc, pages: Array(0..<doc.pageCount))
        return parts.map { part in
            let out = PDFDocument()
            var map = [ObjectIdentifier: PDFPage]()
            for i in part.pages {
                guard let p = doc.page(at: i), let c = p.copy() as? PDFPage else { continue }
                map[ObjectIdentifier(p)] = c
                out.insert(c, at: out.pageCount)
            }
            out.documentAttributes = doc.documentAttributes
            for c in map.values { PageLinks.retarget(links: PageLinks.links(on: c)) { map[ObjectIdentifier($0)] } }
            return (part.name, out)
        }
    }

    // MARK: Embedded images

    struct ExtractedImage {
        /// 0-based page the image is used on (first use).
        let page: Int
        /// 1-based number on that page.
        let number: Int
        let data: Data
        /// JPEG data passed through unchanged; otherwise PNG.
        let isJPEG: Bool
        let pixelWidth: Int
        let pixelHeight: Int
        var fileName: String { "page-\(page + 1)-\(number).\(isJPEG ? "jpg" : "png")" }
    }

    /// Raster images embedded in the pages' resources (also inside form XObjects), each written once. JPEG streams
    /// are passed through; JPEG 2000 and decoded Flate/LZW/RunLength/raw samples (Gray, RGB, CMYK, ICC, Indexed;
    /// 1–8 bits) become PNG. Not covered (counted in `skipped`): inline images, CCITT/JBIG2 streams, soft masks
    /// (the alpha channel), images over `maxPixels`. Pages with pending redaction marks are refused.
    static func extractImages(_ doc: PDFDocument, pages: [Int]? = nil, maxPixels: Int = 64_000_000) throws -> (images: [ExtractedImage], skipped: Int) {
        try checkReadable(doc)
        let list = try indices(pages, in: doc)
        try refusePendingRedactions(doc, pages: list)
        var out: [ExtractedImage] = []
        var skipped = 0
        var seen = Set<UInt>()
        for i in list {
            autoreleasepool {
                guard let ref = doc.page(at: i)?.pageRef else { return }
                var k = 0
                for s in imageStreams(ref) where seen.insert(unsafeBitCast(s, to: UInt.self)).inserted {
                    if let img = decodeImage(s, maxPixels: maxPixels) {
                        k += 1
                        out.append(ExtractedImage(page: i, number: k, data: img.data, isJPEG: img.jpeg, pixelWidth: img.w, pixelHeight: img.h))
                    } else { skipped += 1 }
                }
            }
        }
        return (out, skipped)
    }

    private static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var n: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(d, key, &n) ? n.map { String(cString: $0) } : nil
    }

    /// Image XObject streams of a page (resources inherited from parent nodes, form XObjects followed 8 deep).
    static func imageStreams(_ page: CGPDFPage) -> [CGPDFStreamRef] {
        var out: [CGPDFStreamRef] = []
        var visited = Set<UInt>()
        func walk(_ res: CGPDFDictionaryRef, depth: Int) {
            var xo: CGPDFDictionaryRef?
            guard depth < 8, CGPDFDictionaryGetDictionary(res, "XObject", &xo), let xo else { return }
            var found: [CGPDFStreamRef] = []
            CGPDFDictionaryApplyBlock(xo, { _, obj, _ in
                var s: CGPDFStreamRef?
                if CGPDFObjectGetValue(obj, .stream, &s), let s { found.append(s) }
                return true
            }, nil)
            for s in found where visited.insert(unsafeBitCast(s, to: UInt.self)).inserted {
                guard let d = CGPDFStreamGetDictionary(s) else { continue }
                switch name(d, "Subtype") {
                case "Image": out.append(s)
                case "Form":
                    var r: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(d, "Resources", &r), let r { walk(r, depth: depth + 1) }
                default: break
                }
            }
        }
        var node = page.dictionary
        for _ in 0..<16 {
            guard let n = node else { break }
            var res: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(n, "Resources", &res), let res { walk(res, depth: 0); break }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(n, "Parent", &parent) ? parent : nil
        }
        return out
    }

    private static func colorSpace(_ d: CGPDFDictionaryRef) -> (space: CGColorSpace, components: Int, indexed: Bool)? {
        func device(_ n: String) -> (CGColorSpace, Int)? {
            switch n {
            case "DeviceGray", "CalGray", "G": (CGColorSpaceCreateDeviceGray(), 1)
            case "DeviceRGB", "CalRGB", "RGB": (CGColorSpace(name: CGColorSpace.sRGB)!, 3)
            case "DeviceCMYK", "CMYK": (CGColorSpaceCreateDeviceCMYK(), 4)
            default: nil
            }
        }
        func resolve(_ obj: CGPDFObjectRef) -> (CGColorSpace, Int)? {
            var n: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(obj, .name, &n), let n { return device(String(cString: n)) }
            var a: CGPDFArrayRef?
            guard CGPDFObjectGetValue(obj, .array, &a), let a else { return nil }
            var first: UnsafePointer<CChar>?
            guard CGPDFArrayGetName(a, 0, &first), let first else { return nil }
            switch String(cString: first) {
            case "ICCBased":
                var s: CGPDFStreamRef?
                var comps: CGPDFInteger = 0
                guard CGPDFArrayGetStream(a, 1, &s), let s, let sd = CGPDFStreamGetDictionary(s), CGPDFDictionaryGetInteger(sd, "N", &comps) else { return nil }
                return device(comps == 1 ? "DeviceGray" : comps == 4 ? "DeviceCMYK" : "DeviceRGB")
            case "CalRGB", "CalGray": return device(String(cString: first))
            default: return nil
            }
        }
        var mask: Bool = false
        if CGPDFDictionaryGetBoolean(d, "ImageMask", &mask), mask { return (CGColorSpaceCreateDeviceGray(), 1, false) }
        var obj: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(d, "ColorSpace", &obj), let obj else { return nil }
        if let (s, n) = resolve(obj) { return (s, n, false) }
        // [/Indexed base hival lookup]
        var a: CGPDFArrayRef?
        var first: UnsafePointer<CChar>?
        guard CGPDFObjectGetValue(obj, .array, &a), let a, CGPDFArrayGetName(a, 0, &first), let first, String(cString: first) == "Indexed" else { return nil }
        var baseObj: CGPDFObjectRef?
        var hival: CGPDFInteger = 0
        guard CGPDFArrayGetObject(a, 1, &baseObj), let baseObj, let (base, n) = resolve(baseObj),
              CGPDFArrayGetInteger(a, 2, &hival), hival >= 0, hival < 256 else { return nil }
        var table = Data()
        var str: CGPDFStringRef?
        var stream: CGPDFStreamRef?
        if CGPDFArrayGetString(a, 3, &str), let str, let p = CGPDFStringGetBytePtr(str) {
            table = Data(bytes: p, count: CGPDFStringGetLength(str))
        } else if CGPDFArrayGetStream(a, 3, &stream), let stream {
            var f = CGPDFDataFormat.raw
            if let cf = CGPDFStreamCopyData(stream, &f), f == .raw { table = cf as Data }
        }
        let need = (hival + 1) * n
        guard table.count >= need else { return nil }
        let space: CGColorSpace? = table.prefix(need).withUnsafeBytes { buf in
            CGColorSpace(indexedBaseSpace: base, last: hival, colorTable: buf.bindMemory(to: UInt8.self).baseAddress!)
        }
        return space.map { ($0, 1, true) }
    }

    private static func decodeImage(_ s: CGPDFStreamRef, maxPixels: Int) -> (data: Data, jpeg: Bool, w: Int, h: Int)? {
        guard let d = CGPDFStreamGetDictionary(s) else { return nil }
        var w: CGPDFInteger = 0, h: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h), w > 0, h > 0, w * h <= maxPixels else { return nil }
        var fmt = CGPDFDataFormat.raw
        guard let cf = CGPDFStreamCopyData(s, &fmt) else { return nil }
        switch fmt {
        case .jpegEncoded:
            return (cf as Data, true, w, h)
        case .JPEG2000:
            guard let src = CGImageSourceCreateWithData(cf, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let png = png(img) else { return nil }
            return (png, false, w, h)
        case .raw:
            guard let cs = colorSpace(d) else { return nil }
            var bpc: CGPDFInteger = 8
            var mask = false
            if CGPDFDictionaryGetBoolean(d, "ImageMask", &mask), mask { bpc = 1 } else { _ = CGPDFDictionaryGetInteger(d, "BitsPerComponent", &bpc) }
            guard [1, 2, 4, 8].contains(bpc) else { return nil }
            let row = (w * cs.components * bpc + 7) / 8
            let data = cf as Data
            guard data.count >= row * h, let provider = CGDataProvider(data: data.prefix(row * h) as CFData) else { return nil }
            var decode: [CGFloat] = []
            var arr: CGPDFArrayRef?
            if !cs.indexed, CGPDFDictionaryGetArray(d, "Decode", &arr), let arr, CGPDFArrayGetCount(arr) == 2 * cs.components {
                for k in 0..<CGPDFArrayGetCount(arr) { var v: CGPDFReal = 0; if CGPDFArrayGetNumber(arr, k, &v) { decode.append(v) } }
            }
            let dec: [CGFloat]? = decode.count == 2 * cs.components ? decode : nil
            let made: CGImage? = (dec ?? [0]).withUnsafeBufferPointer { ptr in
                CGImage(width: w, height: h, bitsPerComponent: bpc, bitsPerPixel: bpc * cs.components, bytesPerRow: row, space: cs.space,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                        decode: dec == nil ? nil : ptr.baseAddress, shouldInterpolate: false, intent: .defaultIntent)
            }
            guard let img = made, let png = png(img) else { return nil }
            return (png, false, w, h)
        @unknown default:
            return nil
        }
    }

    /// PNG bytes; CMYK and indexed images are converted to sRGB first (PNG has no CMYK).
    static func png(_ image: CGImage) -> Data? {
        var img = image
        let model = image.colorSpace?.model
        if model != .rgb && model != .monochrome {
            guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let c = ctx.makeImage() else { return nil }
            img = c
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
