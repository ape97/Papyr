import AppKit
import PDFKit
import UniformTypeIdentifiers

/// A problem with the arguments or the file: reported to the agent as an isError tool result.
struct ToolError: Error { let message: String; init(_ m: String) { message = m } }

/// What a tool returns: a JSON object (sent as compact JSON text + structuredContent) and optional images.
struct ToolResult {
    var data: JSON
    var images: [Data] = []
}

struct MCPTool {
    let name: String
    let title: String
    let description: String
    let properties: [String: JSON]
    let required: [String]
    let readOnly: Bool
    let run: (Args) throws -> ToolResult

    var descriptor: JSON {
        [
            "name": name, "title": title, "description": Guide.describe(name, description),
            "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as JSON,
            "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": !readOnly, "idempotentHint": true, "openWorldHint": false],
        ]
    }

    func call(_ arguments: JSON) -> JSON {
        Files.opened = []
        do {
            let unknown = arguments.keys.filter { properties[$0] == nil }.sorted()
            if !unknown.isEmpty {
                throw ToolError("Unknown argument(s) \(unknown.joined(separator: ", ")). Valid arguments: \(properties.keys.sorted().joined(separator: ", ")).")
            }
            for r in required where arguments[r] == nil || arguments[r] is NSNull {
                throw ToolError("Missing required argument '\(r)': \((properties[r]?["description"] as? String) ?? "")")
            }
            let r = try run(Args(arguments))
            var content: [JSON] = [["type": "text", "text": MCPJSON.text(r.data)]]
            for png in r.images { content.append(["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]) }
            return ["content": content, "structuredContent": r.data, "isError": false]
        } catch let e as ToolError {
            return ["content": [["type": "text", "text": "Error: \(e.message)"]], "isError": true]
        } catch {
            return ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true]
        }
    }
}

// MARK: Schema builders

enum S {
    static func string(_ d: String, enum values: [String]? = nil) -> JSON {
        var s: JSON = ["type": "string", "description": d]
        if let values { s["enum"] = values }
        return s
    }
    static func int(_ d: String, min: Int? = nil, max: Int? = nil) -> JSON {
        var s: JSON = ["type": "integer", "description": d]
        if let min { s["minimum"] = min }
        if let max { s["maximum"] = max }
        return s
    }
    static func number(_ d: String, min: Double? = nil, max: Double? = nil) -> JSON {
        var s: JSON = ["type": "number", "description": d]
        if let min { s["minimum"] = min }
        if let max { s["maximum"] = max }
        return s
    }
    static func bool(_ d: String) -> JSON { ["type": "boolean", "description": d] }
    static func array(_ d: String, items: JSON, min: Int? = nil) -> JSON {
        var s: JSON = ["type": "array", "description": d, "items": items]
        if let min { s["minItems"] = min }
        return s
    }
    static func object(_ d: String, additional: JSON? = nil) -> JSON {
        var s: JSON = ["type": "object", "description": d]
        if let additional { s["additionalProperties"] = additional }
        return s
    }
    static let rect = array("Rectangle [x, y, width, height] in PDF points, page space (origin bottom-left).",
                            items: ["type": "number"], min: 4)
    static let point: JSON = ["type": "array", "items": ["type": "number"], "minItems": 2, "maxItems": 2]
    static let pages: JSON = ["description": "Pages, 1-based: a range string like \"1-3,5,8-\" or \"all\", or an array of page numbers. Default: all pages.",
                              "oneOf": [["type": "string"], ["type": "array", "items": ["type": "integer", "minimum": 1]]]]
    static let page = int("Page number, 1-based.", min: 1)
    static let path = string("Absolute path of the PDF (or ~/...).")
    static let password = string("Password, only needed for protected PDFs. Never logged or echoed.")
    static let output = string("Where to write the result (absolute path). Default: a new file beside the input, '<name> (…).pdf' with a suffix that fits the tool, e.g. (edited) or (redacted); the result reports the path.")
    static let overwrite = bool("Replace `output` if it already exists. Default false: the tool refuses instead.")
    static let color = string("Colour as #RRGGBB, #RRGGBBAA or a name (black, red, green, blue, yellow, orange, purple, gray, white).")

    static let source: [String: JSON] = ["path": path, "password": password]
    static let writing: [String: JSON] = ["path": path, "password": password, "output": output, "overwrite": overwrite]
}

extension Dictionary where Key == String, Value == JSON {
    func merging(_ other: [String: JSON]) -> [String: JSON] { merging(other) { $1 } }
}

// MARK: Arguments

struct Args {
    let raw: JSON
    init(_ raw: JSON) { self.raw = raw }

    func has(_ k: String) -> Bool { raw[k] != nil && !(raw[k] is NSNull) }

    func string(_ k: String) throws -> String? {
        guard has(k) else { return nil }
        guard let s = raw[k] as? String else { throw ToolError("'\(k)' must be a string.") }
        return s
    }
    func requiredString(_ k: String) throws -> String {
        guard let s = try string(k), !s.isEmpty else { throw ToolError("'\(k)' is required and must be a non-empty string.") }
        return s
    }
    func bool(_ k: String, default d: Bool = false) throws -> Bool {
        guard has(k) else { return d }
        guard isBool(raw[k]!), let b = raw[k] as? Bool else { throw ToolError("'\(k)' must be true or false.") }
        return b
    }
    func number(_ k: String) throws -> Double? {
        guard has(k) else { return nil }
        guard let n = raw[k] as? NSNumber, !isBool(n) else { throw ToolError("'\(k)' must be a number.") }
        guard n.doubleValue.isFinite, abs(n.doubleValue) <= 1e15 else { throw ToolError("'\(k)' is out of range.") }
        return n.doubleValue
    }
    func int(_ k: String, default d: Int? = nil, min: Int? = nil, max: Int? = nil) throws -> Int? {
        guard let v = try number(k) else { return d }
        guard v == v.rounded() else { throw ToolError("'\(k)' must be a whole number.") }
        let i = Int(v)   // |v| <= 1e15 (checked in number)
        if let min, i < min { throw ToolError("'\(k)' must be at least \(min) (got \(i)).") }
        if let max, i > max { throw ToolError("'\(k)' must be at most \(max) (got \(i)).") }
        return i
    }
    func oneOf(_ k: String, _ values: [String], default d: String) throws -> String {
        guard let s = try string(k) else { return d }
        guard values.contains(s) else { throw ToolError("'\(k)' must be one of \(values.joined(separator: ", ")) (got '\(s)').") }
        return s
    }
    func rect(_ k: String) throws -> CGRect? {
        guard has(k) else { return nil }
        return try Geometry.rect(raw[k]!, name: k)
    }
    func point(_ k: String) throws -> CGPoint? {
        guard has(k) else { return nil }
        return try Geometry.point(raw[k]!, name: k)
    }
    func color(_ k: String, default d: NSColor) throws -> NSColor {
        guard let s = try string(k) else { return d }
        return try Colors.parse(s, name: k)
    }
    func pages(_ k: String = "pages", count: Int) throws -> [Int] {
        guard has(k) else { return Array(0..<count) }
        return try PageRange.parse(raw[k]!, count: count, name: k)
    }
    func page(_ k: String = "page", count: Int) throws -> Int {
        guard has(k) else { throw ToolError("'\(k)' is required (a page number from 1 to \(count)).") }
        guard let n = raw[k] as? NSNumber, !isBool(n), n.doubleValue.isFinite, n.doubleValue == n.doubleValue.rounded(),
              n.doubleValue >= 1, n.doubleValue <= Double(count) else {
            throw ToolError("'\(k)' must be an integer between 1 and \(count): page does not exist, the document has \(count) page\(count == 1 ? "" : "s").")
        }
        return n.intValue - 1
    }
}

// MARK: Values

enum Geometry {
    static func numbers(_ v: Any, name: String) throws -> [CGFloat] {
        guard let a = v as? [Any], a.allSatisfy({ $0 is NSNumber && !isBool($0) }) else {
            throw ToolError("'\(name)' must be an array of numbers.")
        }
        let n = a.map { CGFloat(($0 as! NSNumber).doubleValue) }
        guard n.allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else { throw ToolError("'\(name)' contains a number that is not finite or beyond +-1e9.") }
        return n
    }
    static func rect(_ v: Any, name: String) throws -> CGRect {
        if let o = v as? JSON, let x = o["x"] as? NSNumber, let y = o["y"] as? NSNumber,
           let w = (o["width"] ?? o["w"]) as? NSNumber, let h = (o["height"] ?? o["h"]) as? NSNumber {
            return try checked(CGRect(x: x.doubleValue, y: y.doubleValue, width: w.doubleValue, height: h.doubleValue), name)
        }
        let n = try numbers(v, name: name)
        guard n.count == 4 else { throw ToolError("'\(name)' must be [x, y, width, height] (4 numbers, PDF points).") }
        return try checked(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), name)
    }
    private static func checked(_ r: CGRect, _ name: String) throws -> CGRect {
        guard [r.minX, r.minY, r.width, r.height].allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else {
            throw ToolError("'\(name)' contains a number that is not finite or beyond +-1e9.")
        }
        guard r.width > 0, r.height > 0 else { throw ToolError("'\(name)' needs a positive width and height.") }
        return r
    }
    static func point(_ v: Any, name: String) throws -> CGPoint {
        let n = try numbers(v, name: name)
        guard n.count == 2 else { throw ToolError("'\(name)' must be [x, y] (PDF points, page space).") }
        return CGPoint(x: n[0], y: n[1])
    }
    static func points(_ v: Any, name: String) throws -> [CGPoint] {
        guard let a = v as? [Any] else { throw ToolError("'\(name)' must be an array of [x, y] points.") }
        return try a.enumerated().map { try point($1, name: "\(name)[\($0)]") }
    }
    static func round(_ v: CGFloat) -> Double { (Double(v) * 100).rounded() / 100 }
    static func json(_ r: CGRect) -> [Double] { [round(r.minX), round(r.minY), round(r.width), round(r.height)] }
}

enum Colors {
    static let names: [String: NSColor] = [
        "black": .black, "white": .white, "red": NSColor(srgbRed: 0.86, green: 0.1, blue: 0.1, alpha: 1),
        "green": NSColor(srgbRed: 0.1, green: 0.6, blue: 0.2, alpha: 1), "blue": NSColor(srgbRed: 0.1, green: 0.3, blue: 0.85, alpha: 1),
        "yellow": NSColor(srgbRed: 1, green: 0.85, blue: 0.1, alpha: 1), "orange": NSColor(srgbRed: 1, green: 0.55, blue: 0.1, alpha: 1),
        "purple": NSColor(srgbRed: 0.5, green: 0.2, blue: 0.7, alpha: 1), "gray": .gray, "grey": .gray,
    ]
    static func parse(_ s: String, name: String) throws -> NSColor {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if let c = names[t] { return c }
        var hex = t.hasPrefix("#") ? String(t.dropFirst()) : t
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else {
            throw ToolError("'\(name)' is not a colour: use #RRGGBB, #RRGGBBAA or one of \(names.keys.sorted().joined(separator: ", ")).")
        }
        let full = hex.count == 6 ? (v << 8 | 0xFF) : v
        func c(_ shift: UInt64) -> CGFloat { CGFloat((full >> shift) & 0xFF) / 255 }
        return NSColor(srgbRed: c(24), green: c(16), blue: c(8), alpha: c(0))
    }
    static func hex(_ c: NSColor?) -> String? {
        guard let s = c?.usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(s.redComponent), b(s.greenComponent), b(s.blueComponent))
    }
}

enum PageRange {
    /// Accepts "all", "1-3,5,8-", "-2", "last", arrays of numbers. Returns 0-based indices in the given order, deduplicated.
    static func parse(_ v: Any, count: Int, name: String) throws -> [Int] {
        var out: [Int] = []
        func add(_ d: Double) throws {
            guard d.isFinite, d >= 1, d <= Double(count) else {
                let shown = d.isFinite && abs(d) < 1e15 ? String(Int(d)) : "?"
                throw ToolError("Page \(shown) in '\(name)' does not exist: the document has \(count) page\(count == 1 ? "" : "s") (valid 1-\(count)).")
            }
            try add(Int(d))
        }
        func add(_ p: Int) throws {
            guard p >= 1, p <= count else {
                throw ToolError("Page \(p) in '\(name)' does not exist: the document has \(count) page\(count == 1 ? "" : "s") (valid 1-\(count)).")
            }
            if !out.contains(p - 1) { out.append(p - 1) }
        }
        if let a = v as? [Any] {
            for x in a {
                guard let n = x as? NSNumber, !isBool(n), n.doubleValue == n.doubleValue.rounded() else {
                    throw ToolError("'\(name)' must contain whole page numbers.")
                }
                try add(n.doubleValue)
            }
        } else if let n = v as? NSNumber, !isBool(n) {
            guard n.doubleValue == n.doubleValue.rounded() else { throw ToolError("'\(name)' must contain whole page numbers.") }
            try add(n.doubleValue)
        } else if let s = v as? String {
            let t = s.replacingOccurrences(of: " ", with: "").lowercased()
            if t == "all" || t.isEmpty { return Array(0..<count) }
            for part in t.split(separator: ",") {
                let bits = part.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                func num(_ x: String, _ fallback: Int) throws -> Int {
                    if x.isEmpty { return fallback }
                    if x == "last" { return count }
                    guard let i = Int(x) else { throw ToolError("'\(name)': '\(part)' is not a page or range. Use e.g. \"1-3,5,8-\" or \"all\".") }
                    return i
                }
                switch bits.count {
                case 1: try add(try num(bits[0], 0))
                case 2:
                    let a = try num(bits[0], 1), b = try num(bits[1], count)
                    guard a <= b else { throw ToolError("'\(name)': range \(part) runs backwards.") }
                    for p in a...b { try add(p) }
                default: throw ToolError("'\(name)': '\(part)' is not a page or range.")
                }
            }
        } else {
            throw ToolError("'\(name)' must be a range string like \"1-3,5\" or an array of page numbers.")
        }
        guard !out.isEmpty else { throw ToolError("'\(name)' selects no pages.") }
        return out
    }

    static func describe(_ indices: [Int]) -> String {
        let s = indices.map { $0 + 1 }.sorted()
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
}

// MARK: Files

/// An opened source document: an in-memory copy (the file itself is never written), unlocked and with owner
/// restrictions lifted so edits work. `protection` remembers how to re-protect outputs.
struct Source {
    let url: URL
    var doc: PDFDocument
    let bytes: Int
    let wasEncrypted: Bool
    let protection: (password: String, permissions: PDFEncryptor.Permissions)?
}

enum Files {
    /// Input files opened by the current tool call (symlinks resolved): an output may never be one of them.
    static var opened: [URL] = []

    /// Largest input file in bytes: PAPYR_MCP_MAX_MB (default 512 MB).
    static let maxBytes: Int = {
        if let s = ProcessInfo.processInfo.environment["PAPYR_MCP_MAX_MB"], let mb = Int(s), mb > 0, mb <= 1_000_000 { return mb * 1_048_576 }
        return 512 * 1_048_576
    }()

    static func url(_ raw: String, name: String = "path") throws -> URL {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("file://"), let u = URL(string: p) { p = u.path }
        p = (p as NSString).expandingTildeInPath
        guard p.hasPrefix("/") else { throw ToolError("'\(name)' must be an absolute path (or start with ~/), got a relative path.") }
        return URL(fileURLWithPath: p).standardizedFileURL
    }

    static func existing(_ raw: String, name: String = "path") throws -> URL {
        let u = try url(raw, name: name)
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { throw ToolError("No file at '\(name)': \(u.path). Check the spelling or ask the user for the path (library_search finds PDFs).") }
        if dir.boolValue, !["rtfd", "pages", "numbers", "key"].contains(u.pathExtension.lowercased()) {
            throw ToolError("'\(name)' is a folder, not a file: \(u.path)")
        }
        guard FileManager.default.isReadableFile(atPath: u.path) else { throw ToolError("'\(name)' is not readable: \(u.path)") }
        if !dir.boolValue, size(u) > maxBytes {
            throw ToolError("'\(name)' is too large (\(size(u) / 1_048_576) MB, limit \(maxBytes / 1_048_576) MB; set PAPYR_MCP_MAX_MB to change it).")
        }
        opened.append(u.resolvingSymlinksInPath())
        return u
    }

    /// Opens a PDF read-only (copied into memory).
    static func open(_ a: Args, key: String = "path", passwordKey: String = "password") throws -> Source {
        let u = try existing(try a.requiredString(key), name: key)
        return try open(u, password: try a.string(passwordKey), name: key)
    }

    static func open(_ u: URL, password: String?, name: String = "path") throws -> Source {
        let data: Data
        do { data = try Data(contentsOf: u, options: [.mappedIfSafe]) } catch { throw ToolError("Could not read '\(name)': \(error.localizedDescription)") }
        guard data.count > 4, data.prefix(1024).range(of: Data("%PDF".utf8)) != nil, let doc = PDFDocument(data: data) else {
            throw ToolError("'\(name)' is not a PDF (\(u.lastPathComponent)). Use convert_to_pdf for other formats.")
        }
        let encrypted = doc.isEncrypted
        var used: String?
        if doc.isLocked {
            guard let password, !password.isEmpty else { throw ToolError("'\(name)' is password-protected: pass 'password'. Ask the user for it; never guess.") }
            guard doc.unlock(withPassword: password) else { throw ToolError("The password for '\(name)' is wrong. Ask the user for the correct one.") }
            used = password
        } else if encrypted {
            used = ""
        }
        var protection: (password: String, permissions: PDFEncryptor.Permissions)?
        if encrypted, let used {
            let perms: PDFEncryptor.Permissions = doc.permissionsStatus == .owner ? .all
                : .init(printing: doc.allowsPrinting, copying: doc.allowsCopying, modifying: false, annotating: doc.allowsCommenting)
            protection = (used, perms)   // outputs keep the password the file was opened with (AES-256)
        }
        CheckboxRepair.prepare(doc)
        return Source(url: u, doc: Importer.unrestricted(doc) ?? doc, bytes: data.count, wasEncrypted: encrypted, protection: protection)
    }

    /// Resolved output URL for a writing tool; refuses existing files unless overwrite.
    static func output(_ a: Args, source: URL?, suffix: String = "edited", ext: String = "pdf") throws -> URL {
        let target: URL
        if let o = try a.string("output"), !o.isEmpty {
            target = try url(o, name: "output")
            guard target.pathExtension.lowercased() == ext else { throw ToolError("'output' must end in .\(ext): \(target.lastPathComponent)") }
        } else {
            guard let source else { throw ToolError("'output' is required here.") }
            let base = source.deletingPathExtension().lastPathComponent
            target = source.deletingLastPathComponent().appendingPathComponent("\(base) (\(suffix)).\(ext)")
        }
        try checkWritable(target, overwrite: try a.bool("overwrite"))
        return target
    }

    private static func identity(_ u: URL) -> (dev: UInt64, ino: UInt64)? {
        var st = stat()
        guard stat(u.path, &st) == 0 else { return nil }
        return (UInt64(bitPattern: Int64(st.st_dev)), UInt64(st.st_ino))
    }

    static func checkWritable(_ target: URL, overwrite: Bool) throws {
        var dir: ObjCBool = false
        // never an input: same path after symlinks, same file (hard link, case-insensitive volume), or same name ignoring case
        let resolved = target.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(target.lastPathComponent)
        let id = identity(target)
        for input in opened {
            let same = input.path == resolved.path || input.path == target.resolvingSymlinksInPath().path
                || input.path.lowercased() == resolved.path.lowercased()
                || (id != nil && identity(input).map { $0 == id! } == true)
            if same { throw ToolError("Output \(target.path) is the input file; inputs are never modified. Choose another 'output'.") }
        }
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &dir) {
            if dir.boolValue { throw ToolError("Output \(target.path) is a folder.") }
            if !overwrite { throw ToolError("Output already exists: \(target.path). Pass overwrite: true to replace it, or choose another 'output'.") }
        }
        if let type = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.type] as? FileAttributeType, type != .typeRegular {
            throw ToolError("Output \(target.path) exists but is not a regular file (symlink, device or pipe); choose another 'output'.")
        }
        let folder = target.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else {
            throw ToolError("The output folder does not exist: \(folder.path). Choose an existing folder for 'output'.")
        }
    }

    /// Serializes `doc` (re-protected with `protection`, else in the clear).
    static func serialize(_ doc: PDFDocument, protection: (password: String, permissions: PDFEncryptor.Permissions)?) throws -> Data {
        if let protection {
            do { return try PDFEncryptor.encrypt(doc, userPassword: protection.password, ownerPassword: nil, permissions: protection.permissions) }
            catch { throw ToolError("Could not re-protect the output: \(error.localizedDescription)") }
        }
        // an unlocked encrypted document would re-serialize with its old encryption; an empty user password writes it in the clear
        let options: [PDFDocumentWriteOption: Any] = doc.isEncrypted ? [.userPasswordOption: ""] : [:]
        guard let d = OutlineWriter.data(doc, options: options) else { throw ToolError("PDFKit could not serialize the document.") }
        return d
    }

    /// Serializes and writes atomically after re-opening the bytes. `scrub` removes all metadata (Info, XMP) at byte
    /// level and refuses to write if any is left.
    static func write(_ doc: PDFDocument, to target: URL, protection: (password: String, permissions: PDFEncryptor.Permissions)?, scrub: Bool = false) throws -> JSON {
        scrubAuthor(doc)
        var doc = doc
        if scrub, let plain = try? serialize(doc, protection: nil), hasXMP(plain) {
            // PDFKit carries the catalog's XMP packet over; a fresh document with the same pages has none.
            let fresh = PDFDocument()
            for i in 0..<doc.pageCount { if let p = doc.page(at: i).flatMap(CheckboxRepair.copy) { fresh.insert(p, at: fresh.pageCount) } }
            doc = fresh
        }
        var data = try serialize(doc, protection: protection)
        if scrub && protection == nil { data = MetaScrub.apply(to: data, stripped: true, noProducer: false) }
        guard let check = PDFDocument(data: data), check.pageCount == doc.pageCount else { throw ToolError("The result failed verification; nothing was written.") }
        if scrub {
            // read through the encryption with the output's own password; no verification means no output
            if let protection, check.isLocked, !check.unlock(withPassword: protection.password) {
                throw ToolError("The protected result could not be verified; nothing was written.")
            }
            guard let left = MetaScrub.leftovers(in: data, password: protection?.password) else {
                throw ToolError("The result could not be verified; nothing was written.")
            }
            let keys: [PDFDocumentAttribute] = [.titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute, .creatorAttribute]
            let attrLeft = keys.contains { check.documentAttributes?[$0] != nil }
            guard left.isEmpty, !attrLeft, protection != nil || !hasXMP(data) else {
                throw ToolError("Metadata could not be removed completely; nothing was written.")
            }
        }
        do { try data.write(to: target, options: .atomic) } catch { throw ToolError("Could not write \(target.path): \(error.localizedDescription)") }
        var r: JSON = ["output": target.path, "pages": doc.pageCount, "bytes": data.count]
        if protection != nil { r["protected"] = true }
        if scrub { r["metadata_cleared"] = true }
        return r
    }

    /// An XMP packet or a metadata stream is present in the bytes.
    static func hasXMP(_ data: Data) -> Bool {
        ["<x:xmpmeta", "<?xpacket", "/Type /Metadata", "/Type/Metadata"].contains { data.range(of: Data($0.utf8)) != nil }
    }

    static func write(_ src: Source, _ a: Args, suffix: String = "edited") throws -> JSON {
        let target = try output(a, source: src.url, suffix: suffix)
        return try write(src.doc, to: target, protection: src.protection)
    }

    /// PDFKit stamps new annotations with the account's full name; never write that into a file.
    static func scrubAuthor(_ doc: PDFDocument) {
        let me = NSFullUserName()
        for i in 0..<doc.pageCount {
            for a in doc.page(at: i)?.annotations ?? [] where a.userName != nil && (me.isEmpty || a.userName == me) { a.userName = nil }
        }
    }

    /// Size of the file a path names; symlinks are resolved first (their own size is the link's, not the file's).
    static func size(_ u: URL) -> Int {
        let real = URL(fileURLWithPath: u.path).resolvingSymlinksInPath()
        return (try? FileManager.default.attributesOfItem(atPath: real.path))?[.size] as? Int ?? 0
    }
}

// MARK: Rendering

enum Render {
    /// Page as displayed (crop box, rotation, annotations) at `dpi`; `crop` is a page-space rect.
    static func image(_ page: PDFPage, dpi: CGFloat, crop: CGRect? = nil, maxPixels: CGFloat = 40_000_000) -> CGImage? {
        let size = PageGeometry.displaySize(page)
        let area = crop.map { PageGeometry.toDisplay($0, on: page).intersection(CGRect(origin: .zero, size: size)) } ?? CGRect(origin: .zero, size: size)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return nil }
        var scale = dpi / 72
        if area.width * area.height * scale * scale > maxPixels { scale = sqrt(maxPixels / (area.width * area.height)) }
        let w = max(Int((area.width * scale).rounded()), 1), h = max(Int((area.height * scale).rounded()), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    static func encode(_ image: CGImage, type: UTType = .png, quality: Double = 0.85) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
