import AppKit
import PDFKit

// MARK: Signatures

enum SignatureTools {
    static var all: [MCPTool] { [list, add] }

    /// Papyr's signature folder; PAPYR_SIGNATURES_DIR overrides it (tests, other libraries).
    static var folder: URL {
        if let o = ProcessInfo.processInfo.environment["PAPYR_SIGNATURES_DIR"], !o.isEmpty { return URL(fileURLWithPath: o, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Papyr/Signatures", isDirectory: true)
    }

    /// nil when there is no signature folder yet (never created just for reading).
    static func store() -> SignatureStore? {
        FileManager.default.fileExists(atPath: folder.path) ? SignatureStore(folder: folder) : nil
    }

    static func listing() -> JSON {
        let items = store().map { s in s.items.map { item -> JSON in
            var j: JSON = ["name": item.label, "id": item.id.uuidString, "added": ISO8601DateFormatter().string(from: item.added)]
            if let img = s.image(for: item) { j["pixels"] = [img.width, img.height] }
            return j
        } } ?? []
        return ["count": items.count, "signatures": items]
    }

    static let list = MCPTool(
        name: "signature_list", title: "List saved signatures",
        description: "Signatures, initials and stamps saved in Papyr (read-only). Use a name with signature_add. Visual signatures only, not cryptographic.",
        properties: [:], required: [], readOnly: true
    ) { _ in ToolResult(data: listing()) }

    static let add = MCPTool(
        name: "signature_add", title: "Place a saved signature",
        description: "Places a saved Papyr signature (by name from signature_list, case-insensitive, or id) on a page inside 'rect' or at 'center' with 'width' (default 160 pt). A visual signature, not a cryptographic one.",
        properties: S.writing.merging([
            "name": S.string("Signature name (or id) from signature_list."), "page": S.page, "rect": S.rect,
            "center": S.point.merging(["description": "[x, y] centre in page space."]) { $1 },
            "width": S.number("Width in points with center (default 160).", min: 10, max: 2000),
        ]), required: ["path", "name", "page"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let name = try a.requiredString("name")
        guard let store = store(), !store.items.isEmpty else { throw ToolError("No saved signatures. Create one in Papyr first (Sign tool).") }
        guard let item = store.items.first(where: { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame })
                ?? store.items.first(where: { $0.label.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ToolError("No signature named '\(name)'. Saved: \(store.items.map { "'\($0.label)'" }.joined(separator: ", ")).")
        }
        guard let img = store.image(for: item) else { throw ToolError("The image of signature '\(item.label)' is missing.") }
        let page = src.doc.page(at: try a.page(count: src.doc.pageCount))!
        let stamp = try Placement.stamp(img, a, defaultWidth: 160)
        page.addAnnotation(stamp)
        var r = try Files.write(src, a)
        r["signature"] = item.label
        r["rect"] = Geometry.json(stamp.bounds)
        return ToolResult(data: r)
    }
}

// MARK: Forms

enum FormTools {
    static var all: [MCPTool] { [list, fill] }

    static func widgets(_ doc: PDFDocument) -> [(page: Int, an: PDFAnnotation)] {
        (0..<doc.pageCount).flatMap { i in (doc.page(at: i)?.annotations ?? []).filter { $0.type == "Widget" }.map { (i, $0) } }
    }

    static func kind(_ w: PDFAnnotation) -> String {
        switch w.widgetFieldType {
        case .text: "text"
        case .choice: w.isListChoice ? "list" : "choice"
        case .signature: "signature"
        case .button: w.widgetControlType == .checkBoxControl ? "checkbox" : w.widgetControlType == .radioButtonControl ? "radio" : "button"
        default: "other"
        }
    }

    static let list = MCPTool(
        name: "form_list", title: "List form fields",
        description: "Form fields with name, type (text, checkbox, radio, choice, list, signature, button), current value, options, page and rect.",
        properties: S.source, required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        var order: [String] = []
        var fields: [String: JSON] = [:]
        for (i, w) in widgets(src.doc) {
            let name = w.fieldName ?? "(unnamed)"
            let k = kind(w)
            if fields[name] == nil {
                order.append(name)
                var f: JSON = ["name": name, "type": k, "page": i + 1, "rect": Geometry.json(w.bounds), "read_only": w.isReadOnly]
                switch k {
                case "checkbox": f["value"] = w.buttonWidgetState == .onState
                case "radio": f["value"] = NSNull(); f["options"] = [String]()
                case "choice", "list": f["value"] = w.widgetStringValue ?? ""; f["options"] = w.choices ?? []
                default: f["value"] = w.widgetStringValue ?? ""
                }
                if k == "text", w.maximumLength > 0 { f["max_length"] = w.maximumLength }
                fields[name] = f
            }
            if k == "radio", case let opt = w.buttonWidgetStateString, !opt.isEmpty {
                var f = fields[name]!
                f["options"] = ((f["options"] as? [String]) ?? []) + [opt]
                if w.buttonWidgetState == .onState { f["value"] = opt }
                fields[name] = f
            }
        }
        return ToolResult(data: ["count": order.count, "fields": order.map { fields[$0]! }])
    }

    static let fill = MCPTool(
        name: "form_fill", title: "Fill form fields",
        description: "Sets form fields by name (see form_list): text fields take strings, checkboxes true/false, radio groups and choices one of their options. flatten: true burns the filled fields into the page content (no longer editable).",
        properties: S.writing.merging([
            "values": S.object("Field name → value.", additional: ["oneOf": [["type": "string"], ["type": "boolean"], ["type": "number"]]]),
            "flatten": S.bool("Turn the form into plain page content. Default false."),
        ]), required: ["path", "values"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        guard let values = a.raw["values"] as? JSON, !values.isEmpty else { throw ToolError("'values' must be an object of field name → value.") }
        let all = widgets(src.doc)
        guard !all.isEmpty else { throw ToolError("This PDF has no form fields.") }
        let names = Set(all.compactMap(\.an.fieldName))
        let unknown = values.keys.filter { !names.contains($0) }.sorted()
        guard unknown.isEmpty else {
            throw ToolError("Unknown field(s) \(unknown.map { "'\($0)'" }.joined(separator: ", ")). Fields: \(names.sorted().prefix(60).map { "'\($0)'" }.joined(separator: ", ")).")
        }
        var filled: [String] = []
        for (name, v) in values.sorted(by: { $0.key < $1.key }) {
            let ws = all.map(\.an).filter { $0.fieldName == name }
            let k = kind(ws[0])
            if ws.contains(where: \.isReadOnly) { throw ToolError("Field '\(name)' is read-only.") }
            switch k {
            case "checkbox":
                let on: Bool
                if isBool(v) { on = v as! Bool } else if let s = (v as? String)?.lowercased(), ["true", "yes", "on", "1", "x", "false", "no", "off", "0", ""].contains(s) {
                    on = ["true", "yes", "on", "1", "x"].contains(s)
                } else { throw ToolError("Checkbox '\(name)' takes true or false.") }
                ws.forEach { $0.buttonWidgetState = on ? .onState : .offState }
            case "radio":
                guard let s = v as? String, !isBool(v) else { throw ToolError("Radio group '\(name)' takes one of its options as a string.") }
                let opts = ws.map(\.buttonWidgetStateString)
                guard opts.contains(s) else { throw ToolError("'\(s)' is not an option of radio group '\(name)'. Options: \(opts.joined(separator: ", ")).") }
                ws.forEach { $0.buttonWidgetState = $0.buttonWidgetStateString == s ? .onState : .offState }
            case "choice", "list":
                let s = "\(v)"
                let opts = ws[0].choices ?? []
                guard let pick = opts.first(where: { $0 == s }) ?? opts.first(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) else {
                    throw ToolError("'\(s)' is not an option of '\(name)'. Options: \(opts.joined(separator: ", ")).")
                }
                ws.forEach { $0.widgetStringValue = pick }
            case "text":
                guard !isBool(v) else { throw ToolError("Text field '\(name)' takes a string.") }
                let s = v is String ? v as! String : "\(v)"
                if ws[0].maximumLength > 0, s.count > ws[0].maximumLength {
                    throw ToolError("'\(name)' allows at most \(ws[0].maximumLength) characters (got \(s.count)).")
                }
                ws.forEach { $0.widgetStringValue = s }
            default:
                throw ToolError("Field '\(name)' is a \(k) field and cannot be filled here.")
            }
            filled.append(name)
        }
        var flattened = 0
        if try a.bool("flatten") { flattened = try Flatten.pages(src.doc) }
        var r = try Files.write(src, a)
        r["filled"] = filled
        if flattened > 0 { r["flattened_pages"] = flattened }
        return ToolResult(data: r)
    }
}

enum Flatten {
    /// Redraws every page that has annotations as vector content (text stays text); annotations become page content.
    static func pages(_ doc: PDFDocument) throws -> Int {
        var n = 0
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), !page.annotations.isEmpty else { continue }
            var box = CGRect(origin: .zero, size: PageGeometry.displaySize(page))
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
                throw ToolError("Flattening page \(i + 1) failed.")
            }
            ctx.beginPDFPage(nil)
            page.draw(with: .cropBox, to: ctx)
            ctx.endPDFPage()
            ctx.closePDF()
            guard let new = PDFDocument(data: data as Data)?.page(at: 0) else { throw ToolError("Flattening page \(i + 1) failed.") }
            doc.removePage(at: i)
            doc.insert(new, at: i)
            n += 1
        }
        return n
    }
}

// MARK: Protection

enum SecurityTools {
    static var all: [MCPTool] { [protect, unprotect] }

    static let protect = MCPTool(
        name: "protect", title: "Password-protect",
        description: "Encrypts with AES-256 (PDF 2.0, revision 6). user_password is needed to open the file; owner_password (optional, random if omitted) controls the permissions. Passwords: printable ASCII only. Default output '<name> (protected).pdf'.",
        properties: S.writing.merging([
            "user_password": S.string("Password to open the file. Omit (or empty) for a file that opens freely but keeps the permission limits."),
            "owner_password": S.string("Password that lifts the permission limits."),
            "permissions": ["type": "object", "description": "What readers may do without the owner password (defaults: printing and copying true, modifying and annotating false).",
                            "properties": ["printing": ["type": "boolean"], "copying": ["type": "boolean"], "modifying": ["type": "boolean"], "annotating": ["type": "boolean"]],
                            "additionalProperties": false] as JSON,
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        let user = try a.string("user_password") ?? ""
        let owner = try a.string("owner_password")
        guard !user.isEmpty || !(owner ?? "").isEmpty else { throw ToolError("Pass user_password and/or owner_password.") }
        for (k, v) in [("user_password", user), ("owner_password", owner ?? "")] where !PDFEncryptor.isSupported(v) {
            throw ToolError("\(k) may only use printable ASCII (A–Z, digits, spaces, common symbols); macOS cannot open PDFs with other password characters.")
        }
        var perms = PDFEncryptor.Permissions()
        if let p = a.raw["permissions"] {
            guard let o = p as? JSON else { throw ToolError("'permissions' must be an object.") }
            for (k, v) in o {
                guard isBool(v), let b = v as? Bool else { throw ToolError("permissions.\(k) must be true or false.") }
                switch k {
                case "printing": perms.printing = b
                case "copying": perms.copying = b
                case "modifying": perms.modifying = b
                case "annotating": perms.annotating = b
                default: throw ToolError("Unknown permission '\(k)'. Valid: printing, copying, modifying, annotating.")
                }
            }
        }
        let target = try Files.output(a, source: src.url, suffix: "protected")
        Files.scrubAuthor(src.doc)
        let data: Data
        do { data = try PDFEncryptor.encrypt(src.doc, userPassword: user, ownerPassword: owner?.isEmpty == true ? nil : owner, permissions: perms) }
        catch { throw ToolError(error.localizedDescription) }
        do { try data.write(to: target, options: .atomic) } catch { throw ToolError("Could not write \(target.path): \(error.localizedDescription)") }
        return ToolResult(data: ["output": target.path, "pages": src.doc.pageCount, "bytes": data.count, "encryption": "AES-256",
                                 "needs_password_to_open": !user.isEmpty,
                                 "permissions": ["printing": perms.printing, "copying": perms.copying, "modifying": perms.modifying, "annotating": perms.annotating]])
    }

    static let unprotect = MCPTool(
        name: "unprotect", title: "Remove password",
        description: "Writes an unencrypted copy of a protected PDF (needs its password, unless it only has permission limits). Default output '<name> (unlocked).pdf'.",
        properties: S.writing, required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        guard src.wasEncrypted else { return ToolResult(data: ["output": NSNull(), "note": "The file is not protected; nothing was written."]) }
        let target = try Files.output(a, source: src.url, suffix: "unlocked")
        let r = try Files.write(src.doc, to: target, protection: nil)
        guard let back = PDFDocument(url: target), !back.isEncrypted else {
            try? FileManager.default.removeItem(at: target)
            throw ToolError("PDFKit kept the encryption; nothing was written.")
        }
        return ToolResult(data: r)
    }
}

// MARK: Metadata

enum MetadataTools {
    static var all: [MCPTool] { [get, set, strip] }

    static let fields: [(String, PDFDocumentAttribute)] = [
        ("title", .titleAttribute), ("author", .authorAttribute), ("subject", .subjectAttribute),
        ("creator", .creatorAttribute), ("producer", .producerAttribute),
    ]

    static func read(_ doc: PDFDocument) -> JSON {
        let attrs = doc.documentAttributes ?? [:]
        var r: JSON = [:]
        for (k, key) in fields { if let v = attrs[key] as? String, !v.isEmpty { r[k] = v } }
        if let kw = attrs[PDFDocumentAttribute.keywordsAttribute] {
            let list = (kw as? [String]) ?? (kw as? String).map { $0.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
            if !list.filter({ !$0.isEmpty }).isEmpty { r["keywords"] = list.filter { !$0.isEmpty } }
        }
        let iso = ISO8601DateFormatter()
        if let d = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date { r["created"] = iso.string(from: d) }
        if let d = attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date { r["modified"] = iso.string(from: d) }
        return r
    }

    static let get = MCPTool(
        name: "metadata_get", title: "Read metadata",
        description: "Document metadata: title, author, subject, keywords, creator, producer, creation and modification dates; plus whether an XMP metadata packet is present.",
        properties: S.source, required: ["path"], readOnly: true
    ) { a in
        let src = try Files.open(a)
        var r = read(src.doc)
        r["xmp_present"] = hasXMP(try Data(contentsOf: src.url))
        return ToolResult(data: ["metadata": r])
    }

    static let set = MCPTool(
        name: "metadata_set", title: "Change metadata",
        description: "Sets title, author, subject, keywords, creator and/or producer. An empty string removes that field; omitted fields stay as they are.",
        properties: S.writing.merging([
            "title": S.string("Title."), "author": S.string("Author."), "subject": S.string("Subject."),
            "keywords": ["description": "Keywords: array of strings or one comma-separated string.", "oneOf": [["type": "string"], ["type": "array", "items": ["type": "string"]]]],
            "creator": S.string("Creating application."), "producer": S.string("Producer."),
        ]), required: ["path"], readOnly: false
    ) { a in
        let src = try Files.open(a)
        var attrs = src.doc.documentAttributes ?? [:]
        var changed: [String] = []
        for (k, key) in fields {
            guard let v = try a.string(k) else { continue }
            attrs[key] = v.isEmpty ? nil : v
            changed.append(k)
        }
        if a.has("keywords") {
            let kw: [String]
            if let s = a.raw["keywords"] as? String { kw = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            else if let l = a.raw["keywords"] as? [Any], l.allSatisfy({ $0 is String }) { kw = l as! [String] }
            else { throw ToolError("'keywords' must be a string or an array of strings.") }
            attrs[PDFDocumentAttribute.keywordsAttribute] = kw.isEmpty ? nil : kw
            changed.append("keywords")
        }
        guard !changed.isEmpty else { throw ToolError("Pass at least one of title, author, subject, keywords, creator, producer.") }
        attrs[PDFDocumentAttribute.modificationDateAttribute] = Date()
        src.doc.documentAttributes = attrs
        var r = try Files.write(src, a)
        r["changed"] = changed
        if let back = PDFDocument(url: URL(fileURLWithPath: r["output"] as! String)), !back.isLocked { r["metadata"] = read(back) }
        return ToolResult(data: r)
    }

    static let strip = MCPTool(
        name: "metadata_strip", title: "Remove metadata",
        description: "Removes document metadata (info dictionary and XMP packet) and annotation author names. Default output '<name> (no metadata).pdf'.",
        properties: S.writing, required: ["path"], readOnly: false
    ) { a in
        var src = try Files.open(a)
        let before = read(src.doc)
        src.doc.documentAttributes = [:]
        for i in 0..<src.doc.pageCount { for an in src.doc.page(at: i)?.annotations ?? [] { an.userName = nil; an.modificationDate = nil } }
        // PDFKit carries the catalog's XMP packet over; a fresh document with the same pages has none.
        if let d = src.doc.dataRepresentation(), hasXMP(d) {
            let fresh = PDFDocument()
            for i in 0..<src.doc.pageCount { if let p = src.doc.page(at: i)?.copy() as? PDFPage { fresh.insert(p, at: fresh.pageCount) } }
            src.doc = fresh
        }
        let target = try Files.output(a, source: src.url, suffix: "no metadata")
        var r = try Files.write(src.doc, to: target, protection: src.protection)
        r["removed"] = before.keys.sorted()
        if let back = PDFDocument(url: target) {
            if back.isLocked, let pw = src.protection?.password { back.unlock(withPassword: pw) }
            r["remaining"] = read(back)
        }
        r["xmp_present"] = hasXMP((try? Data(contentsOf: target)) ?? Data())
        return ToolResult(data: r)
    }

    static func hasXMP(_ data: Data) -> Bool {
        data.range(of: Data("<x:xmpmeta".utf8)) != nil || data.range(of: Data("/Type /Metadata".utf8)) != nil || data.range(of: Data("/Type/Metadata".utf8)) != nil
    }
}
