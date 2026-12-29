import AppKit
import PDFKit

enum EditTools {
    static var all: [MCPTool] { [annotate, image, textReplace, textMove, regionMove, redact] }

    static let kinds = ["text_box", "highlight", "underline", "strikeout", "note", "rectangle", "ellipse", "line", "arrow", "ink"]

    // MARK: annotate_add

    static let annotate = MCPTool(
        name: "annotate_add", title: "Add annotation",
        description: """
            Adds one annotation to a page. Needs per kind: text_box: text + rect (or point = top-left); highlight/underline/strikeout: \
            match (text on the page, every occurrence) or rect; note: text + point (or rect); rectangle/ellipse: rect (optional fill); \
            line/arrow: points [[x1,y1],[x2,y2]]; ink: points (≥2, one smooth stroke). Coordinates in page space.
            """,
        properties: S.writing.merging([
            "kind": S.string("Annotation kind.", enum: kinds),
            "page": S.page,
            "rect": S.rect,
            "point": S.point.merging(["description": "[x, y] in page space."]) { $1 },
            "points": S.array("[[x, y], …] for line, arrow and ink.", items: S.point, min: 2),
            "match": S.string("Text on the page to mark (highlight/underline/strikeout)."),
            "text": S.string("Text for text_box and note."),
            "color": S.color,
            "fill": S.string("Fill colour for rectangle/ellipse (same formats as color). Default: none."),
            "width": S.number("Line width in points (default 2).", min: 0.25, max: 50),
            "font_size": S.number("Text size in points for text_box (default 12).", min: 4, max: 200),
            "font": S.string("Font name for text_box (PostScript or family name). Default: the system font."),
        ]), required: ["path", "kind", "page"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let kind = try a.oneOf("kind", kinds, default: "")
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        let width = CGFloat(try a.number("width") ?? 2)
        var added: [PDFAnnotation] = []
        switch kind {
        case "text_box":
            let text = try a.requiredString("text")
            let size = CGFloat(try a.number("font_size") ?? 12)
            var font = NSFont.systemFont(ofSize: size)
            if let name = try a.string("font") {
                guard let f = NSFont(name: name, size: size) ?? NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) else {
                    throw ToolError("Font '\(name)' is not installed. Use a PostScript name like Helvetica-Bold or a family like Georgia.")
                }
                font = f
            }
            let color = try a.color("color", default: .black)
            if let r = try a.rect("rect") {
                let box = Annotate.textBox(text, topLeft: Placement.topLeft(of: r, on: page), on: page, font: font, color: color, width: Placement.readerSize(r.size, on: page).width)
                added.append(box)
            } else if let p = try a.point("point") {
                let box = Annotate.textBox(text, topLeft: p, on: page, font: font, color: color)
                added.append(box)
            } else { throw ToolError("text_box needs 'rect' (or 'point' = top-left corner).") }
        case "highlight", "underline", "strikeout":
            let type: PDFAnnotationSubtype = kind == "highlight" ? .highlight : kind == "underline" ? .underline : .strikeOut
            let color = try a.color("color", default: kind == "highlight" ? Colors.names["yellow"]! : Colors.names["red"]!)
            if let m = try a.string("match"), !m.isEmpty {
                let i = src.doc.index(for: page)
                let hits = try TextFinder.find(m, regex: false, caseSensitive: false, in: src.doc, pages: [i], limit: 500)
                guard !hits.isEmpty else { throw ToolError("'\(m)' was not found on page \(i + 1). Check with pdf_search.") }
                for h in hits { added += Annotate.markup(type, selection: h.selection, color: color).map(\.1) }
            } else if let r = try a.rect("rect") {
                let an = PDFAnnotation(bounds: r, forType: type, withProperties: nil)
                an.color = color
                an.quadrilateralPoints = [CGPoint(x: 0, y: r.height), CGPoint(x: r.width, y: r.height), .zero, CGPoint(x: r.width, y: 0)].map { NSValue(point: $0) }
                added.append(an)
            } else { throw ToolError("\(kind) needs 'match' (text on the page) or 'rect'.") }
        case "note":
            let text = try a.requiredString("text")
            guard let p = try a.point("point") ?? a.rect("rect").map({ CGPoint(x: $0.midX, y: $0.midY) }) else { throw ToolError("note needs 'point' (or 'rect').") }
            let n = Annotate.note(at: p, text: text)
            if a.has("color") { n.color = try a.color("color", default: .yellow) }
            added.append(n)
        case "rectangle", "ellipse":
            guard let r = try a.rect("rect") else { throw ToolError("\(kind) needs 'rect'.") }
            let fill = try a.string("fill").map { try Colors.parse($0, name: "fill") }
            added.append(Annotate.shape(kind == "rectangle" ? .rectangle : .ellipse, from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY),
                                        color: try a.color("color", default: Colors.names["red"]!), width: width, fill: fill))
        case "line", "arrow":
            guard let raw = a.raw["points"] else { throw ToolError("\(kind) needs 'points': [[x1, y1], [x2, y2]].") }
            let pts = try Geometry.points(raw, name: "points")
            guard pts.count == 2 else { throw ToolError("\(kind) needs exactly 2 points.") }
            added.append(Annotate.shape(kind == "line" ? .line : .arrow, from: pts[0], to: pts[1], color: try a.color("color", default: Colors.names["red"]!), width: width, fill: nil))
        case "ink":
            guard let raw = a.raw["points"] else { throw ToolError("ink needs 'points' (at least 2 [x, y] points).") }
            let pts = try Geometry.points(raw, name: "points")
            guard let ink = Annotate.ink(points: pts, color: try a.color("color", default: Colors.names["blue"]!), width: width) else {
                throw ToolError("ink needs at least 2 points.")
            }
            added.append(ink)
        default: break
        }
        let pageBox = page.bounds(for: .mediaBox)
        for an in added { page.addAnnotation(an) }
        var r = try Files.write(src, a)
        r["added"] = added.count
        r["rects"] = added.map { Geometry.json($0.bounds) }
        if added.contains(where: { !$0.bounds.intersects(pageBox) }) { r["warning"] = "An annotation lies outside the page's media box and may be invisible." }
        return ToolResult(data: r)
    }

    // MARK: image_add

    static let image = MCPTool(
        name: "image_add", title: "Place an image",
        description: "Places a picture (PNG, JPEG, HEIC, TIFF, …) on a page, inside 'rect' (aspect ratio kept, centred) or at 'center' with 'width'. It stays a movable stamp annotation.",
        properties: S.writing.merging([
            "image": S.string("Image file (absolute path)."), "page": S.page, "rect": S.rect,
            "center": S.point.merging(["description": "[x, y] centre in page space (with width)."]) { $1 },
            "width": S.number("Width in points when using center (default 150).", min: 4, max: 5000),
        ]), required: ["path", "image", "page"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let u = try Files.existing(try a.requiredString("image"), name: "image")
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
            throw ToolError("'image' is not a readable picture: \(u.lastPathComponent)")
        }
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        let stamp = try Placement.stamp(img, a, on: page)
        page.addAnnotation(stamp)
        var r = try Files.write(src, a)
        r["rect"] = Geometry.json(stamp.bounds)
        return ToolResult(data: r)
    }

    // MARK: text_replace / text_move

    static let lineArgs: [String: JSON] = [
        "page": S.page,
        "line": S.int("Line number from text_list_lines.", min: 1),
        "match": S.string("Text on the page that identifies the line (first occurrence)."),
        "point": S.point.merging(["description": "[x, y] on the line (page space)."]) { $1 },
        "redact_original": S.bool("Also burn the original text out (true redaction; the page becomes an image with an OCR text layer). Default false."),
    ]

    static let textReplace = MCPTool(
        name: "text_replace", title: "Replace a line of text",
        description: """
            Retypes one line of existing page text, keeping its font, size, colour and baseline (measured from the page). Identify the line by \
            'line' (text_list_lines), 'match' or 'point'. With 'match' only the matched part changes (scope 'match'); otherwise 'text' is the \
            whole new line. Honest limit: the original text is hidden under a patch but stays in the file unless redact_original is true.
            """,
        properties: S.writing.merging(lineArgs).merging([
            "text": S.string("The new text."),
            "scope": S.string("'line': text replaces the whole line; 'match': only the 'match' part. Default: 'match' when match is given, else 'line'.", enum: ["line", "match"]),
        ]), required: ["path", "page", "text"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        let target = try LineTarget.resolve(a, page: page, doc: src.doc)
        guard let fit = LineFitter.fit(target.selection, on: page) else { throw ToolError("The line could not be measured (no visible text there).") }
        let new = try a.string("text") ?? ""
        let scope = try a.oneOf("scope", ["line", "match"], default: target.match != nil ? "match" : "line")
        var text = new
        if scope == "match" {
            guard let m = target.match else { throw ToolError("scope 'match' needs 'match'.") }
            guard let r = fit.text.range(of: m) ?? fit.text.range(of: m, options: [.caseInsensitive, .diacriticInsensitive]) else {
                throw ToolError("'\(m)' is not inside the measured line '\(fit.text)'; use scope 'line'.")
            }
            text = fit.text.replacingCharacters(in: r, with: new)
        }
        let edit = Annotate.lineEdit(fit, text: text)
        page.addAnnotation(edit.cover)
        if !text.isEmpty { page.addAnnotation(edit.box) }
        var r: JSON = ["old_text": fit.text, "new_text": text, "font": edit.box.drawFont.fontName, "size": Geometry.round(edit.box.drawFont.pointSize),
                       "color": Colors.hex(fit.style.color) ?? "#000000", "rect": Geometry.json(edit.box.bounds), "fit_score": (fit.score * 1000).rounded() / 1000]
        if try a.bool("redact_original") {
            try Burn.marks([(page, [fit.cover])], in: src.doc)
            r["original_removed"] = true
        } else {
            r["original_removed"] = false
            r["note"] = "The old text is covered but still inside the file (extractable). Use redact_original: true or redact if it must be gone."
        }
        return ToolResult(data: try Files.write(src, a).merging(r) { $1 })
    }

    static let textMove = MCPTool(
        name: "text_move", title: "Move a line of text",
        description: "Moves one line of existing page text to a new place, keeping its look: 'to' = new baseline start [x, y], or 'by' = offset [dx, dy]. Identify the line like text_replace. The original position is covered (the text stays in the file unless redact_original).",
        properties: S.writing.merging(lineArgs).merging([
            "to": S.point.merging(["description": "New baseline start [x, y] (page space)."]) { $1 },
            "by": S.point.merging(["description": "Offset [dx, dy] in points."]) { $1 },
        ]), required: ["path", "page"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        let target = try LineTarget.resolve(a, page: page, doc: src.doc)
        guard let fit = LineFitter.fit(target.selection, on: page) else { throw ToolError("The line could not be measured (no visible text there).") }
        let dest: CGPoint
        if let to = try a.point("to") { dest = to } else if let by = try a.point("by") {
            dest = CGPoint(x: fit.origin.x + by.x, y: fit.origin.y + by.y)
        } else { throw ToolError("Pass 'to' ([x, y] new baseline start) or 'by' ([dx, dy]).") }
        let edit = Annotate.lineEdit(fit, text: fit.text)
        edit.box.bounds = edit.box.frame(for: fit.text, baseline: dest)
        page.addAnnotation(edit.cover)
        page.addAnnotation(edit.box)
        var r: JSON = ["text": fit.text, "from": [Geometry.round(fit.origin.x), Geometry.round(fit.origin.y)],
                       "to": [Geometry.round(dest.x), Geometry.round(dest.y)], "rect": Geometry.json(edit.box.bounds)]
        if try a.bool("redact_original") {
            try Burn.marks([(page, [fit.cover])], in: src.doc)
            r["original_removed"] = true
        } else { r["original_removed"] = false }
        return ToolResult(data: try Files.write(src, a).merging(r) { $1 })
    }

    // MARK: region_move

    static let regionMove = MCPTool(
        name: "region_move", title: "Move an area of a page",
        description: """
            Moves everything shown inside 'rect' (text, pictures, graphics) by [dx, dy]: the area becomes a picture stamp (4 px per point) \
            at the new place and the old place is covered with the sampled paper colour (one colour: an approximation on photos or \
            patterns). Pending redaction marks inside the area are burned into the picture. Honest limit: the original content stays \
            in the file under the patch (extractable); use redact if it must be gone. A plain-paper area writes nothing. 'rect', 'dx' and \
            'dy' are in unrotated page space (PDF user space, origin bottom-left): positive dx moves right, positive dy moves up, also \
            on rotated pages.
            """,
        properties: S.writing.merging([
            "page": S.page, "rect": S.rect,
            "dx": S.number("Horizontal offset in points (positive: right).", min: -1e9, max: 1e9),
            "dy": S.number("Vertical offset in points (positive: up).", min: -1e9, max: 1e9),
        ]), required: ["path", "page", "rect", "dx", "dy"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        guard let rect = try a.rect("rect") else { throw ToolError("'rect' is required: [x, y, width, height] in page space.") }
        guard let dx = try a.number("dx"), let dy = try a.number("dy") else { throw ToolError("'dx' and 'dy' are required (points).") }
        guard abs(dx) <= 1e9, abs(dy) <= 1e9 else { throw ToolError("'dx'/'dy' are beyond +-1e9.") }
        guard dx != 0 || dy != 0 else { throw ToolError("dx and dy are both 0: nothing to move.") }
        switch RegionMove.make(page: page, rect: rect) {
        case .tooSmall:
            throw ToolError("'rect' must overlap the page by at least \(Int(RegionMove.minSide)) x \(Int(RegionMove.minSide)) points (page box \(Geometry.json(page.bounds(for: .cropBox)))).")
        case .empty:
            return ToolResult(data: ["output": NSNull(), "note": "Nothing to move: the area is plain paper; nothing was written."])
        case .ready(let cover, let stamp):
            let from = stamp.bounds
            stamp.bounds = from.offsetBy(dx: dx, dy: dy)
            page.addAnnotation(cover)
            page.addAnnotation(stamp)
            var r = try Files.write(src, a)
            r["from"] = Geometry.json(from)
            r["rect"] = Geometry.json(stamp.bounds)
            r["original_removed"] = false
            r["note"] = "The old content is covered but still inside the file (extractable). Use redact if it must be gone."
            if !stamp.bounds.intersects(page.bounds(for: .cropBox)) { r["warning"] = "The moved area lies outside the visible page." }
            return ToolResult(data: r)
        }
    }

    // MARK: redact

    static let redact = MCPTool(
        name: "redact", title: "Redact (true removal)",
        description: """
            Permanently removes content: every match of 'query' (text or regex) and/or the given 'areas' is burned in black. Affected \
            pages are rebuilt as images (with an OCR text layer for the remaining text), so the covered text, images and vectors no longer \
            exist in the file. Links and form fields on those pages are lost. Document metadata is cleared. Default output '<name> (redacted).pdf'.
            """,
        properties: S.writing.merging([
            "query": S.string("Text to remove wherever it appears."),
            "regex": S.bool("Treat query as a regular expression (e.g. IBANs, e-mail addresses). Default false."),
            "case_sensitive": S.bool("Default false."),
            "pages": S.pages,
            "areas": S.array("Areas to remove: [{page, rect}] in page space.",
                             items: ["type": "object", "properties": ["page": S.page, "rect": S.rect], "required": ["page", "rect"], "additionalProperties": false]),
            "dpi": S.int("Resolution of rebuilt pages, 100-300 (default 200).", min: 100, max: 300),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var marks: [Int: [CGRect]] = [:]
        var found = 0
        let query = try a.string("query")
        if let q = query, !q.isEmpty {
            let hits = try TextFinder.find(q, regex: try a.bool("regex"), caseSensitive: try a.bool("case_sensitive"), in: src.doc,
                                           pages: Set(try a.pages(count: src.doc.pageCount)), limit: 100_000)
            found = hits.count
            for h in hits { marks[h.page, default: []] += h.rects.map { $0.insetBy(dx: -1, dy: -1) } }
        }
        if let areas = a.raw["areas"] {
            guard let list = areas as? [Any] else { throw ToolError("'areas' must be an array of {page, rect}.") }
            for (k, item) in list.enumerated() {
                guard let o = item as? JSON, let p = o["page"] as? NSNumber, let rv = o["rect"] else { throw ToolError("areas[\(k)] must be {page, rect}.") }
                guard !isBool(p), p.doubleValue.isFinite, p.doubleValue == p.doubleValue.rounded(), p.doubleValue >= 1, p.doubleValue <= Double(src.doc.pageCount) else {
                    throw ToolError("areas[\(k)].page must be an integer between 1 and \(src.doc.pageCount).")
                }
                marks[p.intValue - 1, default: []].append(try Geometry.rect(rv, name: "areas[\(k)].rect"))
            }
        }
        guard query?.isEmpty == false || a.has("areas") else { throw ToolError("Pass 'query' and/or 'areas'.") }
        guard !marks.isEmpty else {
            return ToolResult(data: ["output": NSNull(), "matches": 0, "note": "Nothing matched; nothing was written."])
        }
        let target = try Files.output(a, source: src.url, suffix: "redacted")
        let dpi = CGFloat(try a.int("dpi", default: 200, min: 100, max: 300)!)
        try Burn.marks(marks.sorted { $0.key < $1.key }.compactMap { k, v in src.doc.page(at: k).map { ($0, v) } }, in: src.doc, dpi: dpi)
        src.doc.documentAttributes = [:]
        var r = try Files.write(src.doc, to: target, protection: src.protection, scrub: true)
        r["matches"] = found
        r["areas"] = marks.values.reduce(0) { $0 + $1.count }
        r["pages_affected"] = PageRange.describe(Array(marks.keys))
        if let q = query, !q.isEmpty, !(try a.bool("regex")) {
            r["verified_gone"] = src.doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive]).isEmpty
        }
        return ToolResult(data: r)
    }
}

/// Which line of page text a text tool means.
enum LineTarget {
    struct Target { var selection: PDFSelection; var match: String? }

    static func resolve(_ a: Args, page: PDFPage, doc: PDFDocument) throws -> Target {
        let given = ["line", "match", "point"].filter(a.has)
        guard given.count == 1 else { throw ToolError("Identify the line with exactly one of 'line', 'match' or 'point' (got \(given.isEmpty ? "none" : given.joined(separator: ", ")))." ) }
        if let n = try a.int("line", min: 1) {
            let lines = TextLines.lines(on: page)
            guard n <= lines.count else { throw ToolError("Line \(n) does not exist: the page has \(lines.count) text lines (see text_list_lines).") }
            return Target(selection: lines[n - 1].selection, match: nil)
        }
        if let m = try a.string("match"), !m.isEmpty {
            let i = doc.index(for: page)
            guard let hit = try TextFinder.find(m, regex: false, caseSensitive: true, in: doc, pages: [i], limit: 1).first
                    ?? TextFinder.find(m, regex: false, caseSensitive: false, in: doc, pages: [i], limit: 1).first else {
                throw ToolError("'\(m)' was not found on page \(i + 1). Find the page with pdf_search, or see the lines with text_list_lines.")
            }
            let r = hit.rects[0]
            return Target(selection: try line(at: CGPoint(x: r.midX, y: r.midY), page: page), match: m)
        }
        guard let p = try a.point("point") else { throw ToolError("'match' must not be empty.") }
        return Target(selection: try line(at: p, page: page), match: nil)
    }

    private static func line(at p: CGPoint, page: PDFPage) throws -> PDFSelection {
        guard let whole = page.selectionForLine(at: p), let t = whole.string, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError("No text line at [\(Geometry.round(p.x)), \(Geometry.round(p.y))]. Use text_list_lines for line rects.")
        }
        return LineFitter.segment(whole, on: page, near: p)
    }
}

/// True redaction: rebuilds pages as images with black boxes burned in plus an OCR layer of the remaining text.
enum Burn {
    static func marks(_ items: [(PDFPage, [CGRect])], in doc: PDFDocument, dpi: CGFloat = 200) throws {
        for (page, rects) in items {
            guard let (image, size) = Redactor.render(page, rects: rects, hiding: [], dpi: dpi) else {
                throw ToolError("Page \(doc.index(for: page) + 1) could not be rendered for redaction; nothing was written.")
            }
            var lines = OCR.recognize(image, pageSize: size)
            let boxes = rects.map { PageGeometry.toDisplay($0, on: page) }
            lines.removeAll { l in boxes.contains { $0.intersects(l.rect) } }
            guard let new = OCR.rasterPage(image: image, size: size, lines: lines) else { throw ToolError("Rebuilding a redacted page failed; nothing was written.") }
            let i = doc.index(for: page)
            doc.removePage(at: i)
            doc.insert(new, at: i)
        }
    }
}

enum Placement {
    /// Width and height as the reader sees them (swapped on sideways pages).
    static func readerSize(_ s: CGSize, on page: PDFPage) -> CGSize { page.rotation % 180 == 0 ? s : CGSize(width: s.height, height: s.width) }

    /// The corner of a page-space rectangle that is top left for the reader.
    static func topLeft(of r: CGRect, on page: PDFPage) -> CGPoint {
        let turn = LineFitter.rotation(page.rotation), u = r.applying(turn.inverted())
        return CGPoint(x: u.minX, y: u.maxY).applying(turn)
    }

    /// Stamp for an image: inside `rect` (aspect kept, centred) or at `center` with `width`.
    static func stamp(_ img: CGImage, _ a: Args, on page: PDFPage, defaultWidth: CGFloat = 150) throws -> ImageStampAnnotation {
        let aspect = CGFloat(img.height) / CGFloat(max(img.width, 1))
        if let r = try a.rect("rect") {
            let room = readerSize(r.size, on: page)
            return Annotate.imageStamp(img, center: CGPoint(x: r.midX, y: r.midY), width: min(room.width, room.height / aspect), on: page)
        }
        guard let c = try a.point("center") else { throw ToolError("Pass 'rect' ([x, y, width, height]) or 'center' ([x, y]) with optional 'width'.") }
        return Annotate.imageStamp(img, center: c, width: CGFloat(try a.number("width") ?? Double(defaultWidth)), on: page)
    }
}
