import AppKit
import PDFKit
import UniformTypeIdentifiers

enum PageFileTools {
    static var all: [MCPTool] { [rotate, delete, move, extract, crop, insert, merge, split, convert, exportImages, reduce] }

    static let rotate = MCPTool(
        name: "pages_rotate", title: "Rotate pages",
        description: "Rotates pages clockwise by 90, 180 or 270 degrees (negative values turn counter-clockwise).",
        properties: S.writing.merging(["pages": S.pages, "degrees": S.int("Clockwise rotation: 90, 180, 270, -90, -180 or -270.")]),
        required: ["path", "degrees"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        guard let deg = try a.int("degrees"), deg != 0, deg % 90 == 0, abs(deg) <= 270 else {
            throw ToolError("'degrees' must be 90, 180, 270, -90, -180 or -270.")
        }
        let pages = try a.pages(count: src.doc.pageCount)
        for i in pages { if let p = src.doc.page(at: i) { p.rotation = ((p.rotation + deg) % 360 + 360) % 360 } }
        var r = try Files.write(src, a)
        r["rotated_pages"] = PageRange.describe(pages)
        return ToolResult(data: r)
    }

    static let delete = MCPTool(
        name: "pages_delete", title: "Delete pages",
        description: "Removes pages. At least one page must remain.",
        properties: S.writing.merging(["pages": S.pages]), required: ["path", "pages"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let pages = try a.pages(count: src.doc.pageCount)
        guard pages.count < src.doc.pageCount else { throw ToolError("Cannot delete every page (the document has \(src.doc.pageCount)). Keep at least one.") }
        for i in pages.sorted(by: >) { src.doc.removePage(at: i) }
        var r = try Files.write(src, a)
        r["deleted_pages"] = PageRange.describe(pages)
        return ToolResult(data: r)
    }

    static let move = MCPTool(
        name: "pages_move", title: "Move pages",
        description: "Moves pages (kept in document order) so they land before page 'before' of the current document; before = page count + 1 moves them to the end.",
        properties: S.writing.merging(["pages": S.pages, "before": S.int("Target position: the pages end up in front of this page (1 = start, page count + 1 = end).", min: 1)]),
        required: ["path", "pages", "before"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let n = src.doc.pageCount
        let pages = try a.pages(count: n).sorted()
        guard let before = try a.int("before", min: 1, max: n + 1) else { throw ToolError("'before' is required (1-\(n + 1)).") }
        let moving = pages.compactMap { src.doc.page(at: $0) }
        let anchor = before <= n ? src.doc.page(at: before - 1) : nil
        if let anchor, moving.contains(anchor) { throw ToolError("'before' (\(before)) is one of the pages being moved; pick a page outside the selection.") }
        for p in moving.reversed() { src.doc.removePage(at: src.doc.index(for: p)) }
        var at = anchor.map { src.doc.index(for: $0) } ?? src.doc.pageCount
        for p in moving { src.doc.insert(p, at: at); at += 1 }
        var r = try Files.write(src, a)
        r["moved_pages"] = PageRange.describe(pages)
        r["new_positions"] = PageRange.describe(moving.map { src.doc.index(for: $0) })
        return ToolResult(data: r)
    }

    static let extract = MCPTool(
        name: "pages_extract", title: "Extract pages",
        description: "Writes the selected pages (in the given order) to a new PDF. Default output '<name> (pages X).pdf'.",
        properties: S.writing.merging(["pages": S.pages]), required: ["path", "pages"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let pages = try PageRange.parse(a.raw["pages"]!, count: src.doc.pageCount, name: "pages")
        let out = PDFDocument()
        for i in pages { if let c = src.doc.page(at: i).flatMap(CheckboxRepair.copy) { out.insert(c, at: out.pageCount) } }
        let target = try Files.output(a, source: src.url, suffix: "pages \(PageRange.describe(pages))")
        return ToolResult(data: try Files.write(out, to: target, protection: src.protection))
    }

    static let crop = MCPTool(
        name: "pages_crop", title: "Crop pages",
        description: "Sets the visible area (crop box) of pages: either 'rect' (page space) or 'margins' to trim from each edge in points. The content outside stays in the file but is hidden.",
        properties: S.writing.merging([
            "pages": S.pages, "rect": S.rect,
            "margins": ["type": "object", "description": "Points to trim from each edge of the current crop box.",
                        "properties": ["top": ["type": "number"], "bottom": ["type": "number"], "left": ["type": "number"], "right": ["type": "number"]],
                        "additionalProperties": false] as JSON,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let pages = try a.pages(count: src.doc.pageCount)
        let rect = try a.rect("rect")
        let margins = a.raw["margins"] as? JSON
        guard (rect == nil) != (margins == nil) else { throw ToolError("Pass exactly one of 'rect' or 'margins'.") }
        func m(_ k: String) throws -> CGFloat {
            guard let v = margins?[k] else { return 0 }
            guard let n = v as? NSNumber, !isBool(n), n.doubleValue >= 0 else { throw ToolError("margins.\(k) must be a number ≥ 0.") }
            return CGFloat(n.doubleValue)
        }
        let (t, b, l, rr) = (try m("top"), try m("bottom"), try m("left"), try m("right"))
        var cropped: [Int] = [], skipped: [Int] = []
        for i in pages {
            guard let p = src.doc.page(at: i) else { continue }
            let old = p.bounds(for: .cropBox)
            let new = rect.map { $0.intersection(old) }
                ?? CGRect(x: old.minX + l, y: old.minY + b, width: old.width - l - rr, height: old.height - t - b)
            guard !new.isNull, new.width > 10, new.height > 10 else { skipped.append(i); continue }
            p.setBounds(new, for: .cropBox)
            cropped.append(i)
        }
        guard !cropped.isEmpty else { throw ToolError("The crop leaves less than 10×10 points on every selected page; check 'rect'/'margins' against pdf_info's page boxes.") }
        var r = try Files.write(src, a)
        r["cropped_pages"] = PageRange.describe(cropped)
        if !skipped.isEmpty { r["skipped_pages"] = PageRange.describe(skipped) }
        return ToolResult(data: r)
    }

    static let insert = MCPTool(
        name: "pages_insert", title: "Insert pages from another file",
        description: "Inserts pages from another file (PDF or any format convert_to_pdf supports: images, Word, Markdown, HTML, CSV, EPUB, …) after a page.",
        properties: S.writing.merging([
            "source": S.string("File to insert pages from (absolute path)."),
            "source_password": S.password,
            "source_pages": S.pages,
            "after": S.int("Insert after this page (0 = at the start). Default: at the end.", min: 0),
        ]), required: ["path", "source"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let other = try Convert.anyDocument(try Files.existing(try a.requiredString("source"), name: "source"), password: try a.string("source_password"), name: "source")
        let pick = try a.pages("source_pages", count: other.doc.pageCount)
        let after = try a.int("after", default: src.doc.pageCount, min: 0, max: src.doc.pageCount)!
        var at = after
        for i in pick { if let c = other.doc.page(at: i).flatMap(CheckboxRepair.copy) { src.doc.insert(c, at: at); at += 1 } }
        var r = try Files.write(src, a)
        r["inserted"] = pick.count
        r["inserted_at"] = "\(after + 1)-\(after + pick.count)"
        return ToolResult(data: r)
    }

    static let mergeInput: JSON = ["oneOf": [
        ["type": "string", "description": "Absolute path."],
        ["type": "object", "properties": ["path": ["type": "string"], "password": ["type": "string"], "pages": S.pages], "required": ["path"], "additionalProperties": false],
    ]]

    static let merge = MCPTool(
        name: "pages_merge", title: "Merge files",
        description: "Joins several files (PDFs or any convertible format) into one PDF, in order. Each input is a path or {path, password, pages}. Default output '<first name> (merged).pdf'. The result is not password-protected.",
        properties: [
            "inputs": S.array("Files to join, in order (at least 2).", items: mergeInput, min: 2),
            "output": S.output, "overwrite": S.overwrite,
        ], required: ["inputs"], readOnly: false
    ) { a in
        guard let list = a.raw["inputs"] as? [Any], list.count >= 2 else { throw ToolError("'inputs' must list at least 2 files.") }
        let out = PDFDocument()
        var firstURL: URL?
        var parts: [JSON] = []
        for (k, item) in list.enumerated() {
            let name = "inputs[\(k)]"
            let (rawPath, pw, pagesSpec): (String, String?, Any?)
            if let s = item as? String { (rawPath, pw, pagesSpec) = (s, nil, nil) }
            else if let o = item as? JSON, let p = o["path"] as? String { (rawPath, pw, pagesSpec) = (p, o["password"] as? String, o["pages"]) }
            else { throw ToolError("\(name) must be a path or {path, password, pages}.") }
            let u = try Files.existing(rawPath, name: name)
            if firstURL == nil { firstURL = u }
            let doc = try Convert.anyDocument(u, password: pw, name: name).doc
            let pick = try pagesSpec.map { try PageRange.parse($0, count: doc.pageCount, name: "\(name).pages") } ?? Array(0..<doc.pageCount)
            for i in pick { if let c = doc.page(at: i).flatMap(CheckboxRepair.copy) { out.insert(c, at: out.pageCount) } }
            parts.append(["file": u.lastPathComponent, "pages": pick.count])
        }
        let target = try Files.output(a, source: firstURL, suffix: "merged")
        var r = try Files.write(out, to: target, protection: nil)
        r["inputs"] = parts
        return ToolResult(data: r)
    }

    static let split = MCPTool(
        name: "pages_split", title: "Split into several files",
        description: "Splits a PDF into several files: every N pages ('every') or explicit 'ranges' (one file each). Files are named '<name> (part K).pdf' in output_dir (default: beside the input). Refuses if any target exists unless overwrite. pdf_split adds odd/even, size and bookmark modes, descriptive names and all-or-nothing writing.",
        properties: S.source.merging([
            "every": S.int("Pages per file.", min: 1),
            "ranges": S.array("One page range per output file, e.g. [\"1-3\", \"4-10\"].", items: ["type": "string"], min: 1),
            "output_dir": S.string("Folder for the parts (absolute path). Default: the input's folder."),
            "overwrite": S.overwrite,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let n = src.doc.pageCount
        var groups: [[Int]] = []
        if let every = try a.int("every", min: 1) {
            guard !a.has("ranges") else { throw ToolError("Pass either 'every' or 'ranges', not both.") }
            groups = stride(from: 0, to: n, by: every).map { Array($0..<min($0 + every, n)) }
        } else if let ranges = a.raw["ranges"] as? [Any], !ranges.isEmpty {
            groups = try ranges.enumerated().map { try PageRange.parse($1, count: n, name: "ranges[\($0)]") }
        } else { throw ToolError("Pass 'every' (pages per file) or 'ranges' (e.g. [\"1-3\", \"4-\"]).") }
        let folder = try a.string("output_dir").map { try Files.url($0, name: "output_dir") } ?? src.url.deletingLastPathComponent()
        let base = src.url.deletingPathExtension().lastPathComponent
        let overwrite = try a.bool("overwrite")
        let targets = groups.indices.map { folder.appendingPathComponent("\(base) (part \($0 + 1)).pdf") }
        for t in targets { try Files.checkWritable(t, overwrite: overwrite) }   // check all before writing any
        var outputs: [JSON] = []
        for (g, t) in zip(groups, targets) {
            let out = PDFDocument()
            for i in g { if let c = src.doc.page(at: i).flatMap(CheckboxRepair.copy) { out.insert(c, at: out.pageCount) } }
            var r = try Files.write(out, to: t, protection: src.protection)
            r["source_pages"] = PageRange.describe(g)
            outputs.append(r)
        }
        return ToolResult(data: ["outputs": outputs, "files": outputs.count])
    }

    static let convert = MCPTool(
        name: "convert_to_pdf", title: "Convert to PDF",
        description: "Converts a file to PDF: images (PNG, JPEG, HEIC, TIFF, multi-page), SVG, Word (.doc/.docx), ODT, RTF/RTFD, HTML, Markdown, plain text, CSV/TSV, EPUB, PostScript/EPS, Pages/Numbers/Keynote (embedded preview; the apps are never opened). Default output '<name>.pdf' beside the input.",
        properties: ["path": S.string("File to convert (absolute path)."), "output": S.string("Where to write the PDF. Default: '<name>.pdf' beside the input."), "overwrite": S.overwrite],
        required: ["path"], readOnly: false
    ) { a in
        let u = try Files.existing(try a.requiredString("path"))
        let target: URL
        if a.has("output") { target = try Files.output(a, source: u) } else {
            let ext = u.pathExtension.lowercased() == "pdf" ? " (converted).pdf" : ".pdf"
            target = u.deletingLastPathComponent().appendingPathComponent(u.deletingPathExtension().lastPathComponent + ext)
            try Files.checkWritable(target, overwrite: try a.bool("overwrite"))
        }
        let converted = try Convert.anyDocument(u, password: nil, name: "path")
        var r = try Files.write(converted.doc, to: target, protection: nil)
        r["from"] = converted.type
        if let note = converted.note { r["note"] = note }
        return ToolResult(data: r)
    }

    static let exportImages = MCPTool(
        name: "export_images", title: "Export pages as images",
        description: "Renders pages to PNG or JPEG files ('<name> page N.png') in output_dir (default: a folder '<name> images' beside the input).",
        properties: S.source.merging([
            "pages": S.pages,
            "format": S.string("Image format (default png).", enum: ["png", "jpeg"]),
            "dpi": S.int("Resolution, 36-300 (default 150).", min: 36, max: 300),
            "output_dir": S.string("Folder for the images (absolute path); created if missing."),
            "overwrite": S.overwrite,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let pages = try a.pages(count: src.doc.pageCount)
        let format = try a.oneOf("format", ["png", "jpeg"], default: "png")
        let dpi = CGFloat(try a.int("dpi", default: 150, min: 36, max: 300)!)
        let base = src.url.deletingPathExtension().lastPathComponent
        let folder = try a.string("output_dir").map { try Files.url($0, name: "output_dir") }
            ?? src.url.deletingLastPathComponent().appendingPathComponent("\(base) images", isDirectory: true)
        let overwrite = try a.bool("overwrite")
        let ext = format == "png" ? "png" : "jpg"
        let targets = pages.map { folder.appendingPathComponent("\(base) page \($0 + 1).\(ext)") }
        if FileManager.default.fileExists(atPath: folder.path) { for t in targets { try Files.checkWritable(t, overwrite: overwrite) } }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else {
                throw ToolError("Could not create output_dir \(folder.path): \(error.localizedDescription)")
            }
        }
        var files: [JSON] = []
        for (i, t) in zip(pages, targets) {
            guard let p = src.doc.page(at: i), let img = Render.image(p, dpi: dpi),
                  let data = Render.encode(img, type: format == "png" ? .png : .jpeg) else { throw ToolError("Page \(i + 1) could not be rendered.") }
            do { try data.write(to: t, options: .atomic) } catch { throw ToolError("Could not write \(t.path): \(error.localizedDescription)") }
            files.append(["page": i + 1, "file": t.path, "bytes": data.count, "pixels": [img.width, img.height]])
        }
        return ToolResult(data: ["output_dir": folder.path, "files": files, "count": files.count])
    }

    static let reduce = MCPTool(
        name: "reduce_size", title: "Reduce file size",
        description: "Writes a smaller copy by downsampling and recompressing images (macOS 'Reduce File Size' filter). If that does not make the file smaller nothing is written and output is null.",
        properties: S.writing, required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let target = try Files.output(a, source: src.url, suffix: "reduced")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-mcp-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let outcome = Compression.writeReducedCopy(of: src.doc, to: tmp) else { throw ToolError("Compression failed.") }
        guard outcome.after < src.bytes, let reduced = PDFDocument(url: tmp) else {
            return ToolResult(data: ["output": NSNull(), "before": src.bytes, "after": outcome.after, "note": "Not smaller; nothing was written."])
        }
        var r = try Files.write(reduced, to: target, protection: src.protection)
        r["before"] = src.bytes
        r["saved_percent"] = Int((Double(src.bytes - (r["bytes"] as? Int ?? src.bytes)) / Double(max(src.bytes, 1)) * 100).rounded())
        return ToolResult(data: r)
    }
}

enum Convert {
    struct Loaded { var doc: PDFDocument; var type: String; var note: String? }

    /// Any supported file as a PDFDocument (PDF opened read-only; iWork via its embedded preview, never the app).
    static func anyDocument(_ u: URL, password: String?, name: String) throws -> Loaded {
        let type = (try? u.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: u.pathExtension) ?? .data
        if type.conforms(to: .pdf) { return Loaded(doc: try Files.open(u, password: password, name: name).doc, type: "pdf") }
        guard Formats.readable.contains(where: { type.conforms(to: $0) }) else {
            throw ToolError("\(name): '\(u.pathExtension)' files are not supported. Supported: PDF, images, SVG, Word, ODT, RTF, HTML, Markdown, text, CSV/TSV, EPUB, PostScript, Pages/Numbers/Keynote.")
        }
        do {
            if case .iwork(let kind) = Formats.kind(of: type) {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-mcp-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                let doc = try PagesImporter.document(at: u, workDirectory: dir, useApp: false, kind: kind)
                return Loaded(doc: doc, type: type.preferredFilenameExtension ?? type.identifier, note: "Converted from the preview embedded in the file (layout may be simplified).")
            }
            let doc = try Importer.document(at: u)
            guard doc.pageCount > 0 else { throw ToolError("\(name): the conversion produced no pages.") }
            return Loaded(doc: doc, type: type.preferredFilenameExtension ?? type.identifier)
        } catch let e as ToolError { throw e } catch {
            throw ToolError("\(name): could not convert \(u.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
