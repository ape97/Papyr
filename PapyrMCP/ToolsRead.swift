import AppKit
import PDFKit

enum MCPTools {
    static var all: [MCPTool] {
        ReadTools.all + PageFileTools.all + LayoutTools.all + EditTools.all + SignatureTools.all + FormTools.all + SecurityTools.all + MetadataTools.all
            + PageTools2MCP.all
    }
}

enum ReadTools {
    static var all: [MCPTool] { [info, getText, search, render, ocr, listLines, librarySearch, compare] }

    // MARK: pdf_info

    static let info = MCPTool(
        name: "pdf_info", title: "PDF info",
        description: "Facts about a PDF: page count and sizes, PDF version, metadata, encryption and permissions, whether pages carry a text layer (sampled), form fields, annotations and outline. Works on locked files without a password (reports locked: true).",
        properties: S.source, required: ["path"], readOnly: true
    ) { a in
        let u = try Files.existing(try a.requiredString("path"))
        guard let raw = PDFDocument(url: u) else { throw ToolError("'path' is not a PDF (\(u.lastPathComponent)). Use convert_to_pdf for other formats.") }
        var r: JSON = ["path": u.path, "bytes": Files.size(u), "pdf_version": "\(raw.majorVersion).\(raw.minorVersion)",
                       "encrypted": raw.isEncrypted, "locked": raw.isLocked]
        if raw.isLocked {
            if let pw = try a.string("password"), !pw.isEmpty {
                guard raw.unlock(withPassword: pw) else { throw ToolError("The password is wrong.") }
                r["locked"] = false; r["unlocked_with_password"] = true
            } else {
                r["note"] = "Password-protected: pass 'password' for pages, metadata and permissions."
                return ToolResult(data: r)
            }
        }
        let doc = raw
        if doc.isEncrypted {
            r["permissions"] = ["printing": doc.allowsPrinting, "copying": doc.allowsCopying, "modifying": doc.allowsDocumentChanges,
                                "annotating": doc.allowsCommenting, "form_filling": doc.allowsFormFieldEntry,
                                "owner_access": doc.permissionsStatus == .owner]
        }
        r["pages"] = doc.pageCount
        r["metadata"] = MetadataTools.read(doc)
        var sizes: [String: (w: Double, h: Double, count: Int, first: Int)] = [:]
        var rotated = 0, widgets = 0, annotations = 0
        var fields = Set<String>()
        let scan = min(doc.pageCount, 2000)
        for i in 0..<scan {
            guard let p = doc.page(at: i) else { continue }
            let s = PageGeometry.displaySize(p)
            let key = "\(Int(min(max(s.width, 0), 1e9).rounded()))x\(Int(min(max(s.height, 0), 1e9).rounded()))"
            sizes[key, default: (Geometry.round(s.width), Geometry.round(s.height), 0, i + 1)].count += 1
            if p.rotation != 0 { rotated += 1 }
            for an in p.annotations {
                if an.type == "Widget" { widgets += 1; if let n = an.fieldName { fields.insert(n) } } else { annotations += 1 }
            }
        }
        r["page_sizes"] = sizes.values.sorted { $0.first < $1.first }.map {
            ["width": $0.w, "height": $0.h, "pages": $0.count, "first_page": $0.first, "name": paperName($0.w, $0.h)] as JSON
        }
        if let first = doc.page(at: 0) {
            r["first_page_boxes"] = ["media": Geometry.json(first.bounds(for: .mediaBox)), "crop": Geometry.json(first.bounds(for: .cropBox)),
                                     "rotation": first.rotation]
        }
        r["rotated_pages"] = rotated
        r["annotations"] = annotations
        r["form"] = ["fields": fields.count, "widgets": widgets]
        if scan < doc.pageCount { r["scanned_pages"] = scan }
        let sample = samplePages(doc.pageCount, max: 12)
        let withText = sample.filter { doc.page(at: $0).map(OCR.hasText) ?? false }
        r["text_layer"] = ["sampled_pages": sample.map { $0 + 1 }, "pages_with_text": withText.map { $0 + 1 },
                           "verdict": withText.count == sample.count ? "text" : withText.isEmpty ? "none (scanned? use pdf_ocr)" : "partial"]
        r["outline"] = (doc.outlineRoot?.numberOfChildren ?? 0) > 0
        return ToolResult(data: r)
    }

    static func samplePages(_ count: Int, max n: Int) -> [Int] {
        guard count > n else { return Array(0..<count) }
        return (0..<n).map { Int((Double($0) * Double(count - 1) / Double(n - 1)).rounded()) }
    }

    static func paperName(_ w: Double, _ h: Double) -> String {
        let a = min(w, h), b = max(w, h)
        let known: [(String, Double, Double)] = [("A4", 595, 842), ("Letter", 612, 792), ("Legal", 612, 1008), ("A3", 842, 1191), ("A5", 420, 595)]
        for k in known where abs(a - k.1) < 3 && abs(b - k.2) < 3 { return k.0 + (w > h ? " landscape" : "") }
        return "custom"
    }

    // MARK: pdf_get_text

    static let getText = MCPTool(
        name: "pdf_get_text", title: "Get text",
        description: "Plain text of pages. ocr: 'auto' (default) recognises pages without a text layer with Vision, 'never' returns only the embedded text, 'force' recognises every page. Long results are cut at max_chars.",
        properties: S.source.merging([
            "pages": S.pages,
            "ocr": S.string("When to run text recognition.", enum: ["auto", "never", "force"]),
            "max_chars": S.int("Stop after this many characters (default 200000).", min: 100, max: 5_000_000),
        ]), required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let pages = try a.pages(count: src.doc.pageCount)
        let mode = try a.oneOf("ocr", ["auto", "never", "force"], default: "auto")
        let limit = try a.int("max_chars", default: 200_000, min: 100, max: 5_000_000)!
        var out: [JSON] = []
        var total = 0, truncated = false
        for i in pages {
            guard let page = src.doc.page(at: i) else { continue }
            var text = page.string ?? ""
            var how = "text_layer"
            if mode == "force" || (mode == "auto" && !OCR.hasText(page)) {
                if let img = OCR.render(page, dpi: 250) {
                    text = OCR.recognize(img, pageSize: PageGeometry.displaySize(page)).map(\.text).joined(separator: "\n")
                    how = "ocr"
                }
            }
            if total + text.count > limit { text = String(text.prefix(max(limit - total, 0))); truncated = true }
            total += text.count
            out.append(["page": i + 1, "text": text, "source": how])
            if truncated { break }
        }
        return ToolResult(data: ["pages": out, "characters": total, "truncated": truncated])
    }

    // MARK: pdf_search

    static let search = MCPTool(
        name: "pdf_search", title: "Search text",
        description: "Finds text (or a regular expression) and returns each match with page, rect (page space, usable for redact/annotate_add) and surrounding context.",
        properties: S.source.merging([
            "query": S.string("Text to find (or an ICU regular expression when regex is true)."),
            "regex": S.bool("Treat query as a regular expression. Default false."),
            "case_sensitive": S.bool("Default false (also ignores diacritics when false)."),
            "pages": S.pages,
            "limit": S.int("Maximum matches (default 200).", min: 1, max: 10000),
        ]), required: ["path", "query"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let query = try a.requiredString("query")
        let pages = Set(try a.pages(count: src.doc.pageCount))
        let limit = try a.int("limit", default: 200, min: 1, max: 10000)!
        let hits = try TextFinder.find(query, regex: try a.bool("regex"), caseSensitive: try a.bool("case_sensitive"), in: src.doc, pages: pages, limit: limit + 1)
        let matches = hits.prefix(limit).map { h -> JSON in
            ["page": h.page + 1, "text": h.text, "rect": Geometry.json(h.rects.reduce(CGRect.null) { $0.union($1) }),
             "line_rects": h.rects.map(Geometry.json), "context": h.context]
        }
        return ToolResult(data: ["query": query, "count": matches.count, "truncated": hits.count > limit, "matches": matches])
    }

    // MARK: pdf_render_page

    static let render = MCPTool(
        name: "pdf_render_page", title: "Render page",
        description: "Renders a page as it looks (annotations included) and returns a PNG image. Optional crop rect in page space to zoom into a region.",
        properties: S.source.merging([
            "page": S.page,
            "dpi": S.int("Resolution, 36-300 (default 110).", min: 36, max: 300),
            "crop": S.rect,
        ]), required: ["path", "page"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let i = try a.page(count: src.doc.pageCount)
        let dpi = try a.int("dpi", default: 110, min: 36, max: 300)!
        let crop = try a.rect("crop")
        guard let page = src.doc.page(at: i), let img = Render.image(page, dpi: CGFloat(dpi), crop: crop, maxPixels: 16_000_000),
              let png = Render.encode(img) else { throw ToolError(crop != nil ? "Nothing to render: 'crop' lies outside the page." : "The page could not be rendered.") }
        return ToolResult(data: ["page": i + 1, "width_px": img.width, "height_px": img.height, "dpi": dpi, "png_bytes": png.count], images: [png])
    }

    // MARK: pdf_ocr

    static let ocr = MCPTool(
        name: "pdf_ocr", title: "Make searchable (OCR)",
        description: "Adds an invisible, searchable text layer (Vision OCR) to pages that have no text. The visible page is unchanged. Writes a new file.",
        properties: S.writing.merging(["pages": S.pages, "force": S.bool("Also recognise pages that already have text. Default false.")]),
        required: ["path"], readOnly: false
    ) { a in
        var src = try Files.open(a)
        let pages = try a.pages(count: src.doc.pageCount)
        let force = try a.bool("force")
        let target = try Files.output(a, source: src.url, suffix: "OCR")
        var done: [Int] = [], skipped: [Int] = [], empty: [Int] = []
        for i in pages {
            guard let page = src.doc.page(at: i) else { continue }
            if !force && OCR.hasText(page) { skipped.append(i); continue }
            guard let img = OCR.render(page, dpi: 250) else { empty.append(i); continue }
            let lines = OCR.recognize(img, pageSize: PageGeometry.displaySize(page))
            guard !lines.isEmpty, let new = OCR.searchablePage(from: page, lines: lines) else { empty.append(i); continue }
            src.doc.removePage(at: i)
            src.doc.insert(new, at: i)
            done.append(i)
        }
        var r = try Files.write(src.doc, to: target, protection: src.protection)
        r["recognized_pages"] = PageRange.describe(done)
        r["skipped_with_text"] = PageRange.describe(skipped)
        r["no_text_found"] = PageRange.describe(empty)
        return ToolResult(data: r)
    }

    // MARK: text_list_lines

    static let listLines = MCPTool(
        name: "text_list_lines", title: "List text lines",
        description: "Lines of text on a page with their rect, detected font, size and colour. Use the line number (or its rect/point) with text_replace and text_move. PDFKit may join text at the same height across columns into one line; text_replace/text_move then pick the piece under 'point'.",
        properties: S.source.merging(["page": S.page]), required: ["path", "page"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let i = try a.page(count: src.doc.pageCount)
        let page = src.doc.page(at: i)!
        let lines = TextLines.lines(on: page).enumerated().map { n, l -> JSON in
            var j: JSON = ["line": n + 1, "text": l.text, "rect": Geometry.json(l.rect)]
            if let s = FontMatcher.style(of: l.selection) {
                j["font"] = s.font.fontName
                j["size"] = Geometry.round(s.font.pointSize)
                j["color"] = Colors.hex(s.color) ?? "#000000"
            }
            return j
        }
        return ToolResult(data: ["page": i + 1, "rotation": page.rotation, "count": lines.count, "lines": lines])
    }

    // MARK: library_search

    static let librarySearch = MCPTool(
        name: "library_search", title: "Find PDFs (Spotlight)",
        description: "Searches PDFs on this Mac with Spotlight by file name and content. Returns paths, names, sizes and dates.",
        properties: [
            "query": S.string("Words to look for in names and content. Empty lists recent PDFs in the folder."),
            "folder": S.string("Limit to this folder (absolute path). Default: the home folder."),
            "limit": S.int("Maximum results (default 50).", min: 1, max: 500),
        ], required: [], readOnly: true
    ) { a in
        let q = (try a.string("query") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = try a.string("folder").map { try Files.url($0, name: "folder") } ?? FileManager.default.homeDirectoryForCurrentUser
        let limit = try a.int("limit", default: 50, min: 1, max: 500)!
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else { throw ToolError("'folder' is not a folder: \(folder.path)") }
        var expr = "kMDItemContentType == \"com.adobe.pdf\""
        for word in q.split(whereSeparator: \.isWhitespace) {
            let w = word.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "*", with: "")
            guard !w.isEmpty else { continue }
            expr += " && (kMDItemDisplayName == \"*\(w)*\"cd || kMDItemTextContent == \"\(w)*\"cd || kMDItemTitle == \"*\(w)*\"cd)"
        }
        guard let out = PagesImporter.run("/usr/bin/mdfind", ["-onlyin", folder.path, expr], timeout: 20) else {
            throw ToolError("Spotlight (mdfind) did not answer in time.")
        }
        let paths = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init)
        let items = paths.compactMap { p -> (JSON, Date)? in
            let u = URL(fileURLWithPath: p)
            guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            let m = v.contentModificationDate ?? .distantPast
            return (["path": p, "name": u.lastPathComponent, "bytes": v.fileSize ?? 0, "modified": ISO8601DateFormatter().string(from: m)], m)
        }.sorted { $0.1 > $1.1 }
        return ToolResult(data: ["count": min(items.count, limit), "total": items.count, "results": items.prefix(limit).map(\.0)])
    }

    // MARK: compare_pages

    static let compare = MCPTool(
        name: "compare_pages", title: "Compare pages visually",
        description: "Renders two pages (same or different files) and measures how different they look: score 0 = identical, 1 = opposite; changed_fraction = share of pixels that differ clearly; regions = changed areas as [x, y, width, height] (content only, annotations ignored). For whole documents with a word diff see pdf_compare. Optionally returns a difference image (changes in red).",
        properties: S.source.merging([
            "page": S.page,
            "other_path": S.string("Second PDF (absolute path). Default: the same file."),
            "other_password": S.password,
            "other_page": S.int("Page in the second file (default: same number).", min: 1),
            "dpi": S.int("Comparison resolution, 36-150 (default 72).", min: 36, max: 150),
            "diff_image": S.bool("Also return a PNG that marks the differences. Default false."),
        ]), required: ["path", "page"], readOnly: true
    ) { a in
        let first = try Files.open(a)
        let i = try a.page(count: first.doc.pageCount)
        let second = try a.has("other_path") ? Files.open(a, key: "other_path", passwordKey: "other_password") : first
        let j = try a.has("other_page") ? a.page("other_page", count: second.doc.pageCount) : i
        guard j < second.doc.pageCount else { throw ToolError("The second file has no page \(j + 1).") }
        let dpi = CGFloat(try a.int("dpi", default: 72, min: 36, max: 150)!)
        guard let p1 = first.doc.page(at: i), let p2 = second.doc.page(at: j),
              let g1 = Render.image(p1, dpi: dpi), let g2 = Render.image(p2, dpi: dpi) else { throw ToolError("A page could not be rendered.") }
        let w = g1.width, h = g1.height
        guard let a1 = Gray.pixels(g1, w: w, h: h), let a2 = Gray.pixels(g2, w: w, h: h) else { throw ToolError("Rendering failed.") }
        var sum = 0, changed = 0
        for k in 0..<(w * h) { let d = abs(Int(a1[k]) - Int(a2[k])); sum += d; if d > 32 { changed += 1 } }
        let s1 = PageGeometry.displaySize(p1), s2 = PageGeometry.displaySize(p2)
        var r: JSON = ["score": Double(sum) / Double(w * h * 255), "changed_fraction": Double(changed) / Double(w * h),
                       "same_size": abs(s1.width - s2.width) < 1 && abs(s1.height - s2.height) < 1, "pixels": [w, h]]
        r["identical"] = changed == 0
        // Where it changed: grouped regions (display space of the second page, points), as pdf_compare reports them.
        r["regions"] = PageTools.visualDiff(p1, p2, dpi: dpi).regions.prefix(50).map(Geometry.json)
        var images: [Data] = []
        if try a.bool("diff_image"), let png = Gray.diffImage(a1, a2, w: w, h: h) { images.append(png) }
        return ToolResult(data: r, images: images)
    }
}

/// Text matches with page-space rects.
enum TextFinder {
    struct Hit { var page: Int; var text: String; var rects: [CGRect]; var context: String; var selection: PDFSelection }

    static func find(_ query: String, regex: Bool, caseSensitive: Bool, in doc: PDFDocument, pages: Set<Int>, limit: Int) throws -> [Hit] {
        var hits: [Hit] = []
        if regex {
            let re: NSRegularExpression
            do { re = try NSRegularExpression(pattern: query, options: caseSensitive ? [] : [.caseInsensitive]) }
            catch { throw ToolError("'query' is not a valid regular expression: \(error.localizedDescription)") }
            for i in pages.sorted() {
                guard let page = doc.page(at: i), let s = page.string else { continue }
                let ns = s as NSString
                for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) where m.range.length > 0 {
                    guard let sel = page.selection(for: m.range) else { continue }
                    hits.append(hit(sel, page: page, index: i, text: ns.substring(with: m.range), context: context(ns, m.range)))
                    if hits.count >= limit { return hits }
                }
            }
            return hits
        }
        let opts: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
        for sel in doc.findString(query, withOptions: opts) {
            guard let page = sel.pages.first else { continue }
            let i = doc.index(for: page)
            guard pages.contains(i) else { continue }
            var ctx = sel.string ?? query
            if let s = page.string, sel.numberOfTextRanges(on: page) > 0 { ctx = context(s as NSString, sel.range(at: 0, on: page)) }
            hits.append(hit(sel, page: page, index: i, text: sel.string ?? query, context: ctx))
            if hits.count >= limit { break }
        }
        return hits
    }

    private static func hit(_ sel: PDFSelection, page: PDFPage, index: Int, text: String, context: String) -> Hit {
        let rects = sel.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.1 && $0.height > 0.1 }
        return Hit(page: index, text: text, rects: rects.isEmpty ? [sel.bounds(for: page)] : rects, context: context, selection: sel)
    }

    static func context(_ s: NSString, _ r: NSRange) -> String {
        let start = max(r.location - 40, 0), end = min(NSMaxRange(r) + 40, s.length)
        guard start < end else { return "" }
        return s.substring(with: NSRange(location: start, length: end - start))
            .components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// Lines of page text in reading order, as PDFKit groups them.
enum TextLines {
    struct Line { var text: String; var rect: CGRect; var selection: PDFSelection }

    static func lines(on page: PDFPage) -> [Line] {
        let n = page.numberOfCharacters
        guard n > 0, let all = page.selection(for: NSRange(location: 0, length: n)) else { return [] }
        return all.selectionsByLine().compactMap { sel in
            guard let t = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            let r = sel.bounds(for: page)
            guard r.width > 0.5, r.height > 0.5 else { return nil }
            return Line(text: t, rect: r, selection: sel)
        }
    }
}

enum Gray {
    static func pixels(_ img: CGImage, w: Int, h: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 255, count: w * h)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    static func diffImage(_ a: [UInt8], _ b: [UInt8], w: Int, h: Int) -> Data? {
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for k in 0..<(w * h) {
            let d = abs(Int(a[k]) - Int(b[k]))
            let base = UInt8(min(255, 160 + Int(a[k]) * 95 / 255))
            if d > 32 { rgba[k * 4] = 230; rgba[k * 4 + 1] = 30; rgba[k * 4 + 2] = 30 }
            else { rgba[k * 4] = base; rgba[k * 4 + 1] = base; rgba[k * 4 + 2] = base }
        }
        let img: CGImage? = rgba.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
        return img.flatMap { Render.encode($0) }
    }
}
