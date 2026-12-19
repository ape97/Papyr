import AppKit
import PDFKit

/// Page size, header/footer, watermark, print layouts, blank pages, split and embedded images (engine: Core/PageTools).
enum LayoutTools {
    static var all: [MCPTool] { [sizes, resize, stamp, watermark, nup, booklet, halve, removeBlank, split, extractImages] }

    static let presetNames = PageTools.Paper.presets.map(\.name)
    static let sheet = S.string("Paper preset (default A4).", enum: presetNames)

    static func paper(_ a: Args, _ key: String = "sheet") throws -> CGSize {
        guard let s = try a.string(key) else { return PageTools.Paper.a4.size }
        guard let p = PageTools.Paper.named(s) else { throw ToolError("'\(key)' must be one of \(presetNames.joined(separator: ", ")) (got '\(s)').") }
        return p.size
    }

    static func number(_ a: Args, _ k: String, default d: Double, min lo: Double, max hi: Double) throws -> CGFloat {
        let v = try a.number(k) ?? d
        guard v >= lo, v <= hi else { throw ToolError("'\(k)' must be between \(lo) and \(hi) (got \(v)).") }
        return CGFloat(v)
    }

    /// nil when `pages` is absent (all pages).
    static func pages(_ a: Args, count: Int) throws -> [Int]? { a.has("pages") ? try a.pages(count: count) : nil }

    static func sizeJSON(_ s: CGSize) -> JSON {
        ["width_pt": Geometry.round(s.width), "height_pt": Geometry.round(s.height),
         "width_mm": Geometry.round(s.width / PageTools.mm), "height_mm": Geometry.round(s.height / PageTools.mm)]
    }

    static let sizes = MCPTool(
        name: "pdf_page_sizes", title: "Page sizes",
        description: "Lists the distinct page sizes (as displayed, 1 mm tolerance) with page counts and paper names, plus a suggested common target for pages_resize.",
        properties: S.source, required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        let groups: [JSON] = PageTools.sizes(of: src.doc).map { g in
            sizeJSON(g.size).merging(["name": g.name, "count": g.count, "pages": PageRange.describe(g.pages)]) { $1 }
        }
        var suggested = "A4"
        if case .paper(let p) = PageTools.suggestTarget(for: src.doc) { suggested = p.name }
        return ToolResult(data: ["pages": src.doc.pageCount, "sizes": groups, "summary": PageTools.summary(of: src.doc),
                                 "uniform": groups.count == 1, "suggested_size": suggested])
    }

    static let resize = MCPTool(
        name: "pages_resize", title: "Normalise page size",
        description: "Gives pages one size (e.g. all A4). Content is redrawn as vectors (text stays searchable); annotations, links, form fields and the outline move along. Target: 'size' preset, 'like_page', 'most_common', or 'width'+'height' in 'unit'.",
        properties: S.writing.merging([
            "size": S.string("Paper preset (default A4).", enum: presetNames),
            "like_page": S.int("Use the displayed size of this page (1-based).", min: 1),
            "most_common": S.bool("Use the most common page size of the document."),
            "width": S.number("Custom width in 'unit'.", min: 0), "height": S.number("Custom height in 'unit'.", min: 0),
            "unit": S.string("Unit of width/height (default mm).", enum: ["mm", "in", "pt"]),
            "orientation": S.string("auto (default: each page keeps its orientation), as_given, portrait or landscape.", enum: ["auto", "as_given", "portrait", "landscape"]),
            "scaling": S.string("fit (default: whole page, centred), fill (crop overflow), stretch (distorts) or none (box only, content centred).",
                                enum: ["fit", "fill", "stretch", "none"]),
            "margin": S.number("Inner margin in points (default 0).", min: 0, max: 720),
            "background": S.color, "pages": S.pages,
            "only_differing": S.bool("Only pages whose size differs from the target by more than 1 mm. Default false."),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let n = src.doc.pageCount
        var o = PageTools.ResizeOptions()
        let given = ["size", "like_page", "width", "height"].filter { a.has($0) } + (try a.bool("most_common") ? ["most_common"] : [])
        if a.has("width") || a.has("height") {
            guard let w = try a.number("width"), let h = try a.number("height") else { throw ToolError("Pass both 'width' and 'height'.") }
            guard given.count == 2 else { throw ToolError("Pass one target: 'size', 'like_page', 'most_common' or 'width'+'height'.") }
            let unit = try a.oneOf("unit", ["mm", "in", "pt"], default: "mm")
            let k = unit == "mm" ? PageTools.mm : unit == "in" ? 72 : 1
            o.target = .size(CGSize(width: CGFloat(w) * k, height: CGFloat(h) * k))
        } else {
            guard given.count <= 1 else { throw ToolError("Pass one target: 'size', 'like_page', 'most_common' or 'width'+'height'.") }
            if a.has("like_page") { o.target = .pageOf(try a.page("like_page", count: n)) }
            else if given == ["most_common"] { o.target = .mostCommon }
            else { o.target = .paper(PageTools.Paper.named(try a.oneOf("size", presetNames, default: "A4")) ?? .a4) }
        }
        let orient = try a.oneOf("orientation", ["auto", "as_given", "portrait", "landscape"], default: "auto")
        o.orientation = orient == "as_given" ? .asTarget : PageTools.ResizeOptions.Orientation(rawValue: orient) ?? .auto
        o.scaling = PageTools.ResizeOptions.Scaling(rawValue: try a.oneOf("scaling", ["fit", "fill", "stretch", "none"], default: "fit")) ?? .fit
        o.margin = try number(a, "margin", default: 0, min: 0, max: 720)
        if a.has("background") { o.background = try a.color("background", default: .white) }
        o.pages = try pages(a, count: n)
        o.onlyDiffering = try a.bool("only_differing")
        let plan = try PageTools.resizePlan(src.doc, o)
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "resized")
        r["changed_pages"] = plan.changed
        r["sizes_after"] = PageTools.summary(of: src.doc)
        return ToolResult(data: r)
    }

    static let stamp = MCPTool(
        name: "pages_stamp", title: "Header, footer, page numbers",
        description: "Writes header/footer text into the pages as real text (searchable). Tokens: {page} {pages} {date} {file} {title}. Example: footer_center \"Page {page} of {pages}\".",
        properties: S.writing.merging([
            "header_left": S.string("Text top left."), "header_center": S.string("Text top centre."), "header_right": S.string("Text top right."),
            "footer_left": S.string("Text bottom left."), "footer_center": S.string("Text bottom centre."), "footer_right": S.string("Text bottom right."),
            "font": S.string("Font name or family (default Helvetica)."),
            "font_size": S.number("Points, 4-200 (default 10).", min: 4, max: 200), "color": S.color,
            "margin": S.number("Distance from the page edges in points (default 28).", min: 0, max: 360),
            "first_number": S.int("Number of the first stamped page (default 1).", min: 0, max: 1_000_000),
            "pages": S.pages, "skip_first": S.bool("Leave the first page (cover) unstamped."),
            "mirror": S.bool("Swap left and right on even page numbers (facing pages)."),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let keys: [(String, PageTools.Position)] = [("header_left", .topLeft), ("header_center", .topCenter), ("header_right", .topRight),
                                                    ("footer_left", .bottomLeft), ("footer_center", .bottomCenter), ("footer_right", .bottomRight)]
        var entries: [PageTools.StampOptions.Entry] = []
        for (k, pos) in keys { if let t = try a.string(k), !t.isEmpty { entries.append(.init(position: pos, text: t)) } }
        guard !entries.isEmpty else { throw ToolError("Pass at least one of \(keys.map(\.0).joined(separator: ", ")).") }
        var o = PageTools.StampOptions(entries: entries)
        o.fontName = try a.string("font") ?? "Helvetica"
        o.fontSize = try number(a, "font_size", default: 10, min: 4, max: 200)
        o.color = try a.color("color", default: .black)
        o.margin = try number(a, "margin", default: 28, min: 0, max: 360)
        o.firstNumber = try a.int("first_number", default: 1, min: 0, max: 1_000_000)!
        o.pages = try pages(a, count: src.doc.pageCount)
        o.skipFirst = try a.bool("skip_first")
        o.mirror = try a.bool("mirror")
        o.fileName = src.url.deletingPathExtension().lastPathComponent
        let plan = try PageTools.stampPlan(src.doc, o)
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "numbered")
        r["stamped_pages"] = plan.changed
        return ToolResult(data: r)
    }

    static let watermark = MCPTool(
        name: "pdf_watermark", title: "Watermark",
        description: "Adds a text or image watermark to pages, burned into the content: centred or tiled, rotated (default 45 degrees), translucent, over or behind the content.",
        properties: S.writing.merging([
            "text": S.string("Watermark text (or use 'image')."), "image": S.string("Image file (absolute path) instead of text."),
            "font": S.string("Font name (default Helvetica-Bold)."), "font_size": S.number("Points, 4-1000 (default 72).", min: 4, max: 1000),
            "color": S.color, "image_scale": S.number("Image width as a share of the page width, 0.02-4 (default 0.5).", min: 0.02, max: 4),
            "angle": S.number("Degrees counter-clockwise (default 45).", min: -360, max: 360),
            "opacity": S.number("0-1 (default 0.3).", min: 0, max: 1),
            "placement": S.string("center (default) or tile.", enum: ["center", "tile"]),
            "behind": S.bool("Put it under the content (hidden where the page has an opaque background). Default false."),
            "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.WatermarkOptions()
        if let path = try a.string("image") {
            guard !a.has("text") else { throw ToolError("Pass either 'text' or 'image', not both.") }
            let u = try Files.existing(path, name: "image")
            guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(s, 0, nil) else {
                throw ToolError("'image' is not a readable image: \(u.lastPathComponent)")
            }
            guard img.width <= 1 << 20, img.height <= 1 << 20, img.width * img.height <= 40_000_000 else { throw ToolError("'image' is too large (over 40 megapixels).") }
            o.content = .image(img)
        } else {
            guard let t = try a.string("text"), !t.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError("Pass 'text' or 'image'.") }
            guard t.count <= 200 else { throw ToolError("'text' is limited to 200 characters.") }
            o.content = .text(t)
        }
        o.fontName = try a.string("font") ?? "Helvetica-Bold"
        o.fontSize = try number(a, "font_size", default: 72, min: 4, max: 1000)
        o.color = try a.color("color", default: o.color)
        o.imageScale = try number(a, "image_scale", default: 0.5, min: 0.02, max: 4)
        o.angle = try number(a, "angle", default: 45, min: -360, max: 360)
        o.opacity = try number(a, "opacity", default: 0.3, min: 0, max: 1)
        o.placement = try a.oneOf("placement", ["center", "tile"], default: "center") == "tile" ? .tile : .center
        o.behind = try a.bool("behind")
        o.pages = try pages(a, count: src.doc.pageCount)
        let plan = try PageTools.watermarkPlan(src.doc, o)
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "watermarked")
        r["watermarked_pages"] = plan.changed
        return ToolResult(data: r)
    }

    static func sheetsJSON(_ s: PageTools.Sheets) -> [[Int?]] { s.map { $0.map { $0.map { $0 + 1 } } } }

    static let nup = MCPTool(
        name: "pages_nup", title: "Pages per sheet (N-up)",
        description: "Puts 2, 4, 6, 9 or 16 pages on each sheet, scaled to fit. Returns which page sits in which slot (null = empty). Annotations are flattened; links on the pages are dropped (links elsewhere that pointed at a page go to its sheet). Refuses pages with pending redaction marks.",
        properties: S.writing.merging([
            "per_sheet": S.int("2, 4, 6, 9 or 16 (default 4).", min: 2, max: 16), "sheet": sheet,
            "landscape": S.bool("Sheet orientation; default: whichever shows the pages larger."),
            "margin": S.number("Sheet margin in points (default 18).", min: 0, max: 360),
            "gutter": S.number("Gap between pages in points (default 12).", min: 0, max: 360),
            "border": S.bool("Thin frame around each page."),
            "order": S.string("across (default: rows left to right) or down (columns top to bottom).", enum: ["across", "down"]),
            "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.NUpOptions()
        o.perSheet = try a.int("per_sheet", default: 4)!
        guard PageTools.NUpOptions.counts.contains(o.perSheet) else { throw ToolError("'per_sheet' must be 2, 4, 6, 9 or 16.") }
        o.sheet = try paper(a)
        if a.has("landscape") { o.landscape = try a.bool("landscape") }
        o.margin = try number(a, "margin", default: 18, min: 0, max: 360)
        o.gutter = try number(a, "gutter", default: 12, min: 0, max: 360)
        o.border = try a.bool("border")
        o.order = try a.oneOf("order", ["across", "down"], default: "across") == "down" ? .down : .across
        o.pages = try pages(a, count: src.doc.pageCount)
        let r0 = try PageTools.nupPlan(src.doc, o)
        r0.plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "\(o.perSheet)-up")
        r["sheets"] = sheetsJSON(r0.sheets)
        return ToolResult(data: r)
    }

    static let booklet = MCPTool(
        name: "pages_booklet", title: "Booklet",
        description: "Arranges pages for a booklet: two pages side by side per sheet side, padded with blanks to a multiple of 4. Print double-sided (flip on the short edge), fold in the middle. Returns the page pairs (null = blank). Annotations are flattened, links on the pages dropped; refuses pages with pending redaction marks.",
        properties: S.writing.merging([
            "sheet": sheet, "right_to_left": S.bool("Binding on the right (right-to-left reading)."),
            "margin": S.number("Sheet margin in points (default 0).", min: 0, max: 360),
            "gutter": S.number("Gap at the fold in points (default 0).", min: 0, max: 360),
            "border": S.bool("Thin frame around each page."), "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.BookletOptions()
        o.sheet = try paper(a)
        o.rightToLeft = try a.bool("right_to_left")
        o.margin = try number(a, "margin", default: 0, min: 0, max: 360)
        o.gutter = try number(a, "gutter", default: 0, min: 0, max: 360)
        o.border = try a.bool("border")
        o.pages = try pages(a, count: src.doc.pageCount)
        let r0 = try PageTools.bookletPlan(src.doc, o)
        r0.plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "booklet")
        r["sheets"] = sheetsJSON(r0.sheets)
        return ToolResult(data: r)
    }

    static let halve = MCPTool(
        name: "pages_halve", title: "Split double pages",
        description: "Cuts pages in two down the middle (vertical, e.g. scanned book spreads) or across (horizontal). Content stays vector; annotations go with the half that holds them.",
        properties: S.writing.merging([
            "cut": S.string("vertical (default: left | right) or horizontal (top / bottom).", enum: ["vertical", "horizontal"]),
            "reverse": S.bool("Right (or bottom) half first."), "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var o = PageTools.HalveOptions()
        o.cut = try a.oneOf("cut", ["vertical", "horizontal"], default: "vertical") == "horizontal" ? .horizontal : .vertical
        o.reverse = try a.bool("reverse")
        o.pages = try pages(a, count: src.doc.pageCount)
        let plan = try PageTools.halvePlan(src.doc, o)
        plan.apply(to: src.doc)
        var r = try Files.write(src, a, suffix: "halved")
        r["new_pages"] = plan.changed
        return ToolResult(data: r)
    }

    static let removeBlank = MCPTool(
        name: "pages_remove_blank", title: "Remove blank pages",
        description: "Finds pages without visible content (scanner specks ignored) and removes them. dry_run lists the candidates with their ink coverage and writes nothing.",
        properties: S.writing.merging([
            "threshold": S.number("Maximum ink coverage of a blank page in percent (default 0.05).", min: 0, max: 10),
            "keep_annotated": S.bool("Keep pages that carry annotations or form fields (default true)."),
            "dry_run": S.bool("Only list the blank pages."), "pages": S.pages,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let threshold = Double(try number(a, "threshold", default: 0.05, min: 0, max: 10)) / 100
        let blank = try PageTools.blankPages(in: src.doc, threshold: threshold, keepAnnotated: try a.bool("keep_annotated", default: true),
                                             pages: try pages(a, count: src.doc.pageCount))
        if try a.bool("dry_run") {
            return ToolResult(data: ["blank_pages": blank.map { $0 + 1 }, "count": blank.count, "pages": src.doc.pageCount, "written": false])
        }
        guard blank.count < src.doc.pageCount else { throw ToolError("Every page looks blank; nothing was written.") }
        for i in blank.sorted(by: >) { src.doc.removePage(at: i) }
        var r = try Files.write(src, a, suffix: "no blanks")
        r["removed_pages"] = blank.map { $0 + 1 }
        return ToolResult(data: r)
    }

    static let split = MCPTool(
        name: "pdf_split", title: "Split (every N, ranges, odd/even, size, bookmarks)",
        description: "Splits a PDF into several files in output_dir (default: beside the input). Exactly one of: every, ranges, odd_even, max_mb, bookmarks. Names: '<name> (part K).pdf', '(pages 1-3)' (long range lists cut, with the part number), '(odd pages)', '(01 Chapter)'. Never overwrites: refuses if any target exists; writes all parts or none. Refuses a document with pending redaction marks (open it in Papyr and save, which burns them in). Prefer this over pages_split for odd/even, size, bookmark splits and descriptive names; pages_split (every/ranges, numbered names, overwrite) stays for scripts that rely on it.",
        properties: S.source.merging([
            "every": S.int("Pages per file.", min: 1),
            "ranges": S.array("One page range per file, e.g. [\"1-3\", \"4-\"].", items: ["type": "string"], min: 1),
            "odd_even": S.bool("Two files: odd pages and even pages."),
            "max_mb": S.number("Approximate maximum file size in MB (at least 0.01).", min: 0.01, max: 100_000),
            "bookmarks": S.bool("One file per top-level bookmark."),
            "output_dir": S.string("Existing folder for the parts (absolute path). Default: the input's folder."),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let n = src.doc.pageCount
        var modes: [PageTools.SplitMode] = []
        if let k = try a.int("every", min: 1) { modes.append(.every(k)) }
        if a.has("ranges") {
            guard let list = a.raw["ranges"] as? [Any], !list.isEmpty else { throw ToolError("'ranges' must be a non-empty array of range strings.") }
            modes.append(.ranges(try list.enumerated().map { try PageRange.parse($1, count: n, name: "ranges[\($0)]") }))
        }
        if try a.bool("odd_even") { modes.append(.oddEven) }
        if let mb = try a.number("max_mb") {
            guard mb >= 0.01, mb <= 100_000 else { throw ToolError("'max_mb' must be between 0.01 and 100000 (got \(mb)).") }
            modes.append(.maxBytes(Int(mb * 1_048_576)))
        }
        if try a.bool("bookmarks") { modes.append(.bookmarks) }
        guard modes.count == 1 else { throw ToolError("Pass exactly one of every, ranges, odd_even, max_mb, bookmarks.") }
        let folder = try a.string("output_dir").map { try Files.url($0, name: "output_dir") } ?? src.url.deletingLastPathComponent()
        let parts = try PageTools.split(src.doc, modes[0], baseName: src.url.deletingPathExtension().lastPathComponent)
        for p in parts {   // all names checked before any file is written
            let file = p.name + ".pdf"
            guard !p.name.isEmpty, !file.hasPrefix("."), !file.contains("/"), file.utf8.count <= 255 else {
                throw ToolError("Part name is not a valid file name: '\(file.prefix(80))'; nothing was written.")
            }
        }
        let targets = parts.map { folder.appendingPathComponent($0.name + ".pdf") }
        guard Set(targets.map { $0.path.lowercased() }).count == targets.count else { throw ToolError("Two parts would get the same file name.") }
        for t in targets { try Files.checkWritable(t, overwrite: false) }
        var outputs: [JSON] = []
        do {
            for (p, t) in zip(parts, targets) { outputs.append(try Files.write(p.document, to: t, protection: src.protection)) }
        } catch {
            // all or nothing: the targets did not exist before (checked above)
            for t in targets.prefix(outputs.count) { try? FileManager.default.removeItem(at: t) }
            throw error
        }
        return ToolResult(data: ["outputs": outputs, "files": outputs.count])
    }

    static let extractImages = MCPTool(
        name: "pdf_extract_images", title: "Extract embedded images",
        description: "Saves the image XObjects of pages as files 'page-P-K.jpg' (JPEG stream passed through; EXIF/GPS/XMP/IPTC blocks removed losslessly unless strip_metadata is false) or '.png' in output_dir (default: '<name> images' beside the input, created if missing). Images with transparency come out without it (alpha_dropped per file). Not extracted: inline images (counted in inline_images), CCITT/JBIG2 scans, unsupported colour spaces, oversized or broken images (counted in skipped).",
        properties: S.source.merging([
            "pages": S.pages,
            "output_dir": S.string("Folder for the images (absolute path); created if missing."),
            "strip_metadata": S.bool("Remove EXIF (camera, GPS), XMP, IPTC and comments from passed-through JPEGs (default true)."),
            "overwrite": S.overwrite,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let r0 = try PageTools.extractImages(src.doc, pages: try pages(a, count: src.doc.pageCount), stripMetadata: try a.bool("strip_metadata", default: true))
        let base = src.url.deletingPathExtension().lastPathComponent
        let folder = try a.string("output_dir").map { try Files.url($0, name: "output_dir") }
            ?? src.url.deletingLastPathComponent().appendingPathComponent("\(base) images", isDirectory: true)
        let targets = r0.images.map { folder.appendingPathComponent($0.fileName) }
        let overwrite = try a.bool("overwrite")
        if FileManager.default.fileExists(atPath: folder.path) { for t in targets { try Files.checkWritable(t, overwrite: overwrite) } }
        if !r0.images.isEmpty {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
                var dir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else {
                    throw ToolError("Could not create output_dir \(folder.path): \(error.localizedDescription)")
                }
            }
        }
        var files: [JSON] = []
        for (img, t) in zip(r0.images, targets) {
            do { try img.data.write(to: t, options: .atomic) } catch { throw ToolError("Could not write \(t.path): \(error.localizedDescription)") }
            var f: JSON = ["page": img.page + 1, "file": t.path, "bytes": img.data.count, "pixels": [img.pixelWidth, img.pixelHeight],
                           "format": img.isJPEG ? "jpeg" : "png"]
            if img.alphaDropped { f["alpha_dropped"] = true }
            files.append(f)
        }
        return ToolResult(data: ["output_dir": folder.path, "files": files, "count": files.count, "skipped": r0.skipped, "inline_images": r0.inline,
                                 "alpha_dropped": r0.images.filter(\.alphaDropped).count])
    }
}
