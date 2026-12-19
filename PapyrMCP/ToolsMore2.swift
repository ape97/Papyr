import AppKit
import PDFKit

/// Compare, bookmarks, straighten, colours, flatten, rasterise, overlay and poster (engine: Core/Tools2*).
enum PageTools2MCP {
    static var all: [MCPTool] { [compare, outlineGet, outlineSet, outlineGenerate, deskew, colors, flatten, rasterize, overlay, poster] }

    static func rectJSON(_ r: CGRect) -> [Double] { Geometry.json(r) }

    static func number(_ a: Args, _ k: String, default d: Double, min lo: Double, max hi: Double) throws -> CGFloat {
        try LayoutTools.number(a, k, default: d, min: lo, max: hi)
    }

    /// Core failures (locked, pending redactions, invalid options) as tool errors.
    static func run<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as PageTools.Failure { throw ToolError(e.localizedDescription) }
    }

    // MARK: Compare

    static let compare = MCPTool(
        name: "pdf_compare", title: "Compare two PDFs",
        description: "Compares two versions of a document page by page (page k with page k): words added/removed (word-level diff) and visually changed regions (rects in points, display space of the new page, origin bottom-left). Returns a summary like '3 pages changed, 41 words added, 12 removed' and the changed pages. With 'output', also writes an overlay PDF of the changed pages (green = added, red = removed, orange frame = visual change). For a single page pair as a picture see compare_pages.",
        properties: S.source.merging([
            "other_path": S.string("The other (newer) PDF, absolute path. 'path' is the old version."),
            "other_password": S.password, "pages": S.pages,
            "dpi": S.int("Resolution of the visual comparison, 18-150 (default 50).", min: 18, max: 150),
            "text": S.bool("Word diff (default true)."), "visual": S.bool("Visual diff (default true)."),
            "max_words": S.int("Words listed per page and side (default 50; counts are always complete).", min: 0, max: 5000),
            "output": S.string("Optional overlay PDF of the changed pages (absolute path, .pdf)."), "overwrite": S.overwrite,
        ]), required: ["path", "other_path"], readOnly: false
    ) { a in
        let old = try Files.open(a)
        let new = try Files.open(a, key: "other_path", passwordKey: "other_password")
        var o = PageTools.CompareOptions()
        o.dpi = CGFloat(try a.int("dpi", default: 50, min: 18, max: 150)!)
        o.text = try a.bool("text", default: true)
        o.visual = try a.bool("visual", default: true)
        guard o.text || o.visual else { throw ToolError("Pass text or visual (or both) as true.") }
        if a.has("pages") { o.pages = try a.pages(count: old.doc.pageCount) }
        let limit = try a.int("max_words", default: 50, min: 0, max: 5000)!
        let target = a.has("output") ? try Files.output(a, source: nil) : nil
        let r = try run { try PageTools.compare(old.doc, new.doc, o) }
        let pages: [JSON] = r.changedPages.map { d in
            var j: JSON = ["page": (d.pageB ?? d.pageA ?? 0) + 1, "words_added": d.added.count, "words_removed": d.removed.count,
                           "added": d.added.prefix(limit).map(\.text), "removed": d.removed.prefix(limit).map(\.text),
                           "regions": d.regions.prefix(50).map(rectJSON), "changed_fraction": (d.changedFraction * 10_000).rounded() / 10_000,
                           "size_changed": d.sizeChanged]
            if d.pageA == nil { j["only_in"] = "new" } else if d.pageB == nil { j["only_in"] = "old" }
            return j
        }
        var out: JSON = ["summary": r.summary, "identical": r.identical, "pages_old": r.pageCountA, "pages_new": r.pageCountB,
                         "changed_pages": r.changedPages.count, "words_added": r.wordsAdded, "words_removed": r.wordsRemoved, "pages": pages]
        if let target {
            if r.identical { out["note"] = "No differences: no overlay written." } else {
                let doc = try run { try PageTools.compareOverlay(old.doc, new.doc, r) }
                out["overlay"] = try Files.write(doc, to: target, protection: new.protection ?? old.protection)
            }
        }
        return ToolResult(data: out)
    }

    // MARK: Outline

    static func entryJSON(_ e: PageTools.OutlineEntry) -> JSON {
        var j: JSON = ["title": e.title, "open": e.open]
        if let p = e.page { j["page"] = p + 1 }
        if let t = e.top { j["top"] = Geometry.round(t) }
        if let u = e.url { j["url"] = u }
        if !e.children.isEmpty { j["children"] = e.children.map(entryJSON) }
        return j
    }

    static func entries(_ v: Any, count: Int, name: String, depth: Int = 0, total: inout Int) throws -> [PageTools.OutlineEntry] {
        guard let list = v as? [Any] else { throw ToolError("'\(name)' must be an array of bookmark objects.") }
        guard depth < 32 else { throw ToolError("Bookmarks are nested more than 32 levels deep.") }
        return try list.enumerated().map { k, item in
            let here = "\(name)[\(k)]"
            total += 1
            guard total <= 20_000 else { throw ToolError("More than 20000 bookmarks.") }
            guard let o = item as? JSON else { throw ToolError("'\(here)' must be an object with 'title' and 'page'.") }
            let allowed: Set<String> = ["title", "page", "top", "open", "url", "children"]
            if let bad = o.keys.first(where: { !allowed.contains($0) }) { throw ToolError("'\(here)' has an unknown key '\(bad)' (allowed: \(allowed.sorted().joined(separator: ", "))).") }
            let ar = Args(o)
            guard let title = try? ar.string("title"), !title.trimmingCharacters(in: .whitespaces).isEmpty, title.count <= 1000 else {
                throw ToolError("'\(here).title' must be a non-empty string (at most 1000 characters).")
            }
            var e = PageTools.OutlineEntry(title: title)
            if ar.has("page") {
                guard let n = o["page"] as? NSNumber, !isBool(n), n.doubleValue == n.doubleValue.rounded(), n.doubleValue >= 1, n.doubleValue <= Double(count) else {
                    throw ToolError("'\(here).page' must be a whole number from 1 to \(count).")
                }
                e.page = n.intValue - 1
            }
            if ar.has("top") {
                guard let t = try? ar.number("top"), t >= 0, t <= 14_400 else { throw ToolError("'\(here).top' must be a number of points from 0 to 14400.") }
                e.top = CGFloat(t)
            }
            do { e.open = try ar.bool("open") } catch { throw ToolError("'\(here).open' must be true or false.") }
            if ar.has("url") {
                guard let u = try? ar.string("url"), let url = URL(string: u), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
                    throw ToolError("'\(here).url' must be an http, https or mailto link.")
                }
                guard e.page == nil else { throw ToolError("'\(here)' has both 'page' and 'url'; pass one.") }
                e.url = u
            }
            if ar.has("children") { e.children = try entries(o["children"]!, count: count, name: here + ".children", depth: depth + 1, total: &total) }
            return e
        }
    }

    static let outlineGet = MCPTool(
        name: "outline_get", title: "Read bookmarks",
        description: "Returns the bookmark (outline) tree: title, page (1-based), top (target height in points from the page bottom), open (expanded), url, children. The same shape outline_set accepts.",
        properties: S.source, required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let tree = PageTools.outline(of: src.doc)
        return ToolResult(data: ["entries": tree.map(entryJSON), "count": tree.reduce(0) { $0 + $1.count }, "pages": src.doc.pageCount])
    }

    static let outlineSet = MCPTool(
        name: "outline_set", title: "Replace bookmarks",
        description: "Replaces the whole bookmark tree. 'entries': [{\"title\": \"Intro\", \"page\": 1, \"children\": [{\"title\": \"Scope\", \"page\": 2}]}]; optional top, open, url (instead of page). An empty array removes all bookmarks. Read the current tree with outline_get, candidates from headings with outline_generate.",
        properties: S.writing.merging([
            "entries": S.array("Bookmark tree (objects with title, page, top, open, url, children).", items: ["type": "object"]),
        ]), required: ["path", "entries"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var total = 0
        let tree = try entries(a.raw["entries"]!, count: src.doc.pageCount, name: "entries", total: &total)
        try run { try PageTools.setOutline(src.doc, tree) }
        var r = try Files.write(src, a, suffix: "bookmarks")
        r["bookmarks"] = total
        return ToolResult(data: r)
    }

    static let outlineGenerate = MCPTool(
        name: "outline_generate", title: "Bookmark candidates from headings",
        description: "Finds lines that look like headings (clearly larger font than the body text, or short bold lines; running headers ignored) and returns them as candidates with page, level (0 = biggest), font size and bold, plus 'entries', a ready tree for outline_set. Nothing is written; review the candidates first.",
        properties: S.source.merging([
            "pages": S.pages,
            "limit": S.int("Most candidates returned (default 200).", min: 1, max: 2000),
        ]), required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let pages = try LayoutTools.pages(a, count: src.doc.pageCount)
        let limit = try a.int("limit", default: 200, min: 1, max: 2000)!
        let c = try run { try PageTools.headingCandidates(src.doc, pages: pages, limit: limit) }
        let list: [JSON] = c.map { ["title": $0.title, "page": $0.page + 1, "top": Geometry.round($0.top), "level": $0.level,
                                    "font_size": Geometry.round($0.fontSize), "bold": $0.bold] }
        return ToolResult(data: ["candidates": list, "count": list.count, "entries": PageTools.outline(from: c).map(entryJSON)])
    }

    // MARK: Deskew

    static let deskew = MCPTool(
        name: "pages_deskew", title: "Straighten scanned pages",
        description: "Detects how much scanned pages are tilted (±15 degrees, projection profile) and turns their content straight (same page size, white corners; an OCR text layer turns along). Returns angle and confidence per page; pages that are not mostly an image (only_scans), unclear or already straight pages are skipped with a reason. dry_run only reports.",
        properties: S.writing.merging([
            "pages": S.pages, "dry_run": S.bool("Only report the angles; write nothing."),
            "min_confidence": S.number("Skip pages below this confidence, 0-1 (default 0.25).", min: 0, max: 1),
            "min_angle": S.number("Leave pages tilted less than this, degrees (default 0.1).", min: 0, max: 15),
            "max_angle": S.number("Search range ± degrees, 0.5-15 (default 15).", min: 0.5, max: 15),
            "only_scans": S.bool("Only pages that are mostly one image, i.e. scans (default true)."),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.DeskewOptions()
        o.pages = try LayoutTools.pages(a, count: src.doc.pageCount)
        o.minConfidence = Double(try number(a, "min_confidence", default: 0.25, min: 0, max: 1))
        o.minAngle = try number(a, "min_angle", default: 0.1, min: 0, max: 15)
        o.maxAngle = try number(a, "max_angle", default: 15, min: 0.5, max: 15)
        o.onlyScans = try a.bool("only_scans", default: true)
        let dry = try a.bool("dry_run")
        if !dry { _ = try Files.output(a, source: src.url, suffix: "straightened") }   // refuse early, before the work
        let r = try run { try PageTools.deskewPlan(src.doc, o) }
        let est: [JSON] = r.estimates.map { e in
            var j: JSON = ["page": e.page + 1, "angle": Double(e.angle), "confidence": e.confidence, "straightened": e.skip == nil]
            if let s = e.skip { j["skipped"] = s.rawValue }
            return j
        }
        if dry { return ToolResult(data: ["pages": est, "would_change": r.plan.changed, "written": false]) }
        guard r.plan.changed > 0 else { throw ToolError("No page needs straightening (see dry_run for angles and confidences).") }
        r.plan.apply(to: src.doc)
        var out = try Files.write(src, a, suffix: "straightened")
        out["straightened_pages"] = r.plan.changed
        out["estimates"] = est
        return ToolResult(data: out)
    }

    // MARK: Colours, rasterise

    static let textLayerArg = S.string("Text layer of the image pages: ocr (default: the page's own text, else recognised), keep (own text only) or none.",
                                       enum: ["ocr", "keep", "none"])

    static func textLayer(_ a: Args) throws -> PageTools.ColorOptions.TextLayer {
        switch try a.oneOf("text_layer", ["ocr", "keep", "none"], default: "ocr") {
        case "keep": .keep
        case "none": PageTools.ColorOptions.TextLayer.none
        default: .keepOrOCR
        }
    }

    static func rasterResult(_ src: Source, _ a: Args, _ o: PageTools.ColorOptions, suffix: String) throws -> ToolResult {
        _ = try Files.output(a, source: src.url, suffix: suffix)   // refuse early, before the work
        let r = try run { try PageTools.colorPlan(src.doc, o) }
        r.plan.apply(to: src.doc)
        var out = try Files.write(src, a, suffix: suffix)
        out["changed_pages"] = r.plan.changed
        out["text_layer_pages"] = r.textPages.map { $0 + 1 }
        out["ocr_pages"] = r.ocrPages.map { $0 + 1 }
        out["note"] = "The changed pages are now images; their text is kept as an invisible, searchable layer."
        return ToolResult(data: out)
    }

    static let colors = MCPTool(
        name: "pdf_colors", title: "Page colours",
        description: "Converts pages to greyscale, black and white (threshold), inverted (dark mode) or adjusts brightness/contrast/saturation. The pages become images (rendered at dpi, default 200); their text stays searchable as an invisible layer (OCR when a page had none). Links and annotations stay.",
        properties: S.writing.merging([
            "mode": S.string("grayscale (default), bw, invert or adjust.", enum: ["grayscale", "bw", "invert", "adjust"]),
            "threshold": S.int("bw: luminance below this becomes black, 1-255 (default 160).", min: 1, max: 255),
            "brightness": S.number("adjust: -1 to 1 (default 0).", min: -1, max: 1),
            "contrast": S.number("adjust: 0-4, 1 = unchanged (default 1).", min: 0, max: 4),
            "saturation": S.number("adjust: 0-4, 0 = grey, 1 = unchanged (default 1).", min: 0, max: 4),
            "dpi": S.int("Resolution, 36-600 (default 200).", min: 36, max: 600),
            "text_layer": textLayerArg, "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.ColorOptions()
        let mode = try a.oneOf("mode", ["grayscale", "bw", "invert", "adjust"], default: "grayscale")
        for k in ["threshold"] where a.has(k) && mode != "bw" { throw ToolError("'\(k)' only applies to mode bw.") }
        for k in ["brightness", "contrast", "saturation"] where a.has(k) && mode != "adjust" { throw ToolError("'\(k)' only applies to mode adjust.") }
        switch mode {
        case "bw": o.mode = .blackWhite(threshold: try a.int("threshold", default: 160, min: 1, max: 255)!)
        case "invert": o.mode = .invert
        case "adjust":
            o.mode = .adjust(brightness: Double(try number(a, "brightness", default: 0, min: -1, max: 1)),
                             contrast: Double(try number(a, "contrast", default: 1, min: 0, max: 4)),
                             saturation: Double(try number(a, "saturation", default: 1, min: 0, max: 4)))
        default: o.mode = .grayscale
        }
        o.dpi = CGFloat(try a.int("dpi", default: 200, min: 36, max: 600)!)
        o.textLayer = try textLayer(a)
        o.pages = try LayoutTools.pages(a, count: src.doc.pageCount)
        return try rasterResult(src, a, o, suffix: mode == "bw" ? "black and white" : mode == "adjust" ? "adjusted" : mode == "invert" ? "inverted" : "grayscale")
    }

    static let rasterize = MCPTool(
        name: "pdf_rasterize", title: "Rasterise pages",
        description: "Turns pages into images (dpi, default 200), with annotations and form fields burned in by default; text stays searchable as an invisible layer (OCR when a page had none). Links stay clickable.",
        properties: S.writing.merging([
            "dpi": S.int("Resolution, 36-600 (default 200).", min: 36, max: 600), "text_layer": textLayerArg,
            "burn_annotations": S.bool("Draw annotations and form fields into the image (default true); false keeps them as annotations."),
            "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.ColorOptions(mode: .keep)
        o.dpi = CGFloat(try a.int("dpi", default: 200, min: 36, max: 600)!)
        o.textLayer = try textLayer(a)
        o.burnAnnotations = try a.bool("burn_annotations", default: true)
        o.pages = try LayoutTools.pages(a, count: src.doc.pageCount)
        return try rasterResult(src, a, o, suffix: "rasterized")
    }

    // MARK: Flatten

    static let flatten = MCPTool(
        name: "pdf_flatten", title: "Flatten forms and annotations",
        description: "Burns form fields (with their current values) and/or annotations into the page content as vectors (text stays text, nothing is rasterised) and removes them, so they can no longer be edited. Links stay clickable; bookmarks keep working.",
        properties: S.writing.merging([
            "scope": S.string("both (default), forms or annotations.", enum: ["both", "forms", "annotations"]), "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let scope = PageTools.FlattenOptions.Scope(rawValue: try a.oneOf("scope", ["both", "forms", "annotations"], default: "both")) ?? .both
        let o = PageTools.FlattenOptions(scope: scope, pages: try LayoutTools.pages(a, count: src.doc.pageCount))
        _ = try Files.output(a, source: src.url, suffix: "flattened")
        let plan = try run { try PageTools.flattenPlan(src.doc, o) }
        guard plan.changed > 0 else { throw ToolError("Nothing to flatten: the pages carry no \(scope == .forms ? "form fields" : scope == .annotations ? "annotations" : "form fields or annotations").") }
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "flattened")
        r["flattened_pages"] = plan.changed
        return ToolResult(data: r)
    }

    // MARK: Overlay

    static let overlay = MCPTool(
        name: "pdf_overlay", title: "Overlay / letterhead",
        description: "Puts pages of another PDF behind (letterhead, default) or over (stamp) the pages: the overlay's first page on every page, page by page, or page by page repeating the last. Scaled to fit by default. Content stays vector.",
        properties: S.writing.merging([
            "overlay_path": S.string("The letterhead / overlay PDF (absolute path)."), "overlay_password": S.password,
            "mode": S.string("first_page (default), page_by_page or repeat_last.", enum: ["first_page", "page_by_page", "repeat_last"]),
            "position": S.string("behind (default) or over.", enum: ["behind", "over"]),
            "scaling": S.string("fit (default), fill, stretch or none.", enum: ["fit", "fill", "stretch", "none"]),
            "opacity": S.number("0-1 (default 1).", min: 0, max: 1), "pages": S.pages,
        ]), required: ["path", "overlay_path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let ov = try Files.open(a, key: "overlay_path", passwordKey: "overlay_password")
        var o = PageTools.OverlayOptions(overlay: ov.doc)
        switch try a.oneOf("mode", ["first_page", "page_by_page", "repeat_last"], default: "first_page") {
        case "page_by_page": o.mode = .pageByPage
        case "repeat_last": o.mode = .repeatLast
        default: o.mode = .firstPage
        }
        o.behind = try a.oneOf("position", ["behind", "over"], default: "behind") == "behind"
        o.scaling = PageTools.ResizeOptions.Scaling(rawValue: try a.oneOf("scaling", ["fit", "fill", "stretch", "none"], default: "fit")) ?? .fit
        o.opacity = try number(a, "opacity", default: 1, min: 0, max: 1)
        o.pages = try LayoutTools.pages(a, count: src.doc.pageCount)
        _ = try Files.output(a, source: src.url, suffix: "overlay")
        let plan = try run { try PageTools.overlayPlan(src.doc, o) }
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "overlay")
        r["overlaid_pages"] = plan.changed
        return ToolResult(data: r)
    }

    // MARK: Poster

    static let poster = MCPTool(
        name: "pages_poster", title: "Poster (tile a page over sheets)",
        description: "Enlarges one page over columns × rows sheets with an overlap strip for gluing, crop marks and a row/column label in the margin. The output holds only the sheets (in rows, top-left first) unless keep_document is true (then the page is replaced by its sheets).",
        properties: S.writing.merging([
            "page": S.page, "columns": S.int("Sheets across, 1-20 (default 2).", min: 1, max: 20), "rows": S.int("Sheets down, 1-20 (default 2).", min: 1, max: 20),
            "sheet": LayoutTools.sheet, "landscape": S.bool("Sheets in landscape. Default false."),
            "overlap_mm": S.number("Overlap strip in mm (default 10).", min: 0, max: 100),
            "margin_mm": S.number("Unprinted sheet margin in mm (default 10).", min: 0, max: 50),
            "crop_marks": S.bool("Crop and glue marks (default true)."), "labels": S.bool("Row/column label in the margin (default true)."),
            "keep_document": S.bool("Replace the page within the whole document instead of writing only the sheets. Default false."),
        ]), required: ["path", "page"], readOnly: false
    ) { a in
        var src = try Files.open(a)
        var o = PageTools.PosterOptions()
        o.page = try a.page(count: src.doc.pageCount)
        o.columns = try a.int("columns", default: 2, min: 1, max: 20)!
        o.rows = try a.int("rows", default: 2, min: 1, max: 20)!
        o.sheet = try LayoutTools.paper(a)
        o.landscape = try a.bool("landscape")
        o.overlap = try number(a, "overlap_mm", default: 10, min: 0, max: 100) * PageTools.mm
        o.margin = try number(a, "margin_mm", default: 10, min: 0, max: 50) * PageTools.mm
        o.cropMarks = try a.bool("crop_marks", default: true)
        o.labels = try a.bool("labels", default: true)
        _ = try Files.output(a, source: src.url, suffix: "poster")
        let layout: PageTools.PosterLayout
        if try a.bool("keep_document") {
            let r = try run { try PageTools.posterPlan(src.doc, o) }
            r.plan.apply(to: src.doc)
            layout = r.layout
        } else {
            let r = try run { try PageTools.poster(src.doc, o) }
            src.doc = r.document
            layout = r.layout
        }
        var out = try Files.write(src, a, suffix: "poster")
        out["sheets"] = layout.tiles.count
        out["scale_percent"] = Geometry.round(layout.scale * 100)
        out["poster_mm"] = [Geometry.round(layout.size.width / PageTools.mm), Geometry.round(layout.size.height / PageTools.mm)]
        return ToolResult(data: out)
    }
}
