import Foundation

/// The HTML importer (NSAttributedString) fetches remote images, stylesheets and frames and blocks until they load.
/// This points every resource URL that would leave the machine (or the document's folder) at `about:blank`.
/// Only URL values inside tags and CSS are touched: text, `<pre>` content and the encoding stay as they are.
enum OfflineHTML {
    /// Rewritten bytes in the source's own encoding, and that encoding (pass it as `.characterEncoding`).
    /// `base`: the file the HTML came from (relative URLs resolve against it); `inside`: the folder local files must
    /// stay in. Without them every `file:` URL is blocked.
    static func make(_ data: Data, base: URL? = nil, inside: URL? = nil) -> (data: Data, encoding: String.Encoding) {
        let enc = encoding(of: data)
        guard let text = String(data: data, encoding: enc) else {
            let s = String(decoding: data, as: UTF8.self)
            return (Data(rewrite(s, base: base, inside: inside).utf8), .utf8)
        }
        let out = rewrite(text, base: base, inside: inside)
        if let bytes = out.data(using: enc) { return (bytes, enc) }
        return (Data(out.utf8), .utf8)
    }

    // MARK: Encoding

    /// BOM, then `<meta charset>` / `http-equiv` content type, then UTF-8 if valid, else Windows-1252 (Latin-1 never fails).
    static func encoding(of data: Data) -> String.Encoding {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return .utf8 }
        if data.starts(with: [0xFF, 0xFE]) { return .utf16LittleEndian }
        if data.starts(with: [0xFE, 0xFF]) { return .utf16BigEndian }
        let head = String(decoding: data.prefix(4096).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self)
        if let r = head.range(of: #"(?i)<meta\b[^>]*?charset\s*=\s*["']?\s*([A-Za-z0-9_.:\-]+)"#, options: .regularExpression),
           let n = head[r].range(of: #"(?i)charset\s*=\s*["']?\s*"#, options: .regularExpression) {
            let name = String(head[r][n.upperBound...])
            for e in candidates(forLabel: name) where String(data: data, encoding: e) != nil { return e }
        }
        if String(data: data, encoding: .utf8) != nil { return .utf8 }
        return String(data: data, encoding: .windowsCP1252) != nil ? .windowsCP1252 : .isoLatin1
    }

    /// Encodings to try for a charset label, widest first (the CJK labels browsers decode with the superset tables).
    static func candidates(forLabel label: String) -> [String.Encoding] {
        func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }
        let name = label.lowercased()
        switch name {
        case "utf-16", "utf16", "utf-16le", "utf-16be":
            return [.utf8]   // browsers read a BOM-less "utf-16" page as UTF-8
        case "shift_jis", "shift-jis", "sjis", "x-sjis", "ms_kanji", "windows-31j", "ms932", "cp932":
            return [cf(.dosJapanese), .shiftJIS]
        case "gbk", "gb2312", "gb_2312", "x-gbk", "gb18030", "cp936":
            return [cf(.GB_18030_2000)]
        case "euc-kr", "ks_c_5601-1987", "windows-949", "cp949":
            return [cf(.dosKorean), cf(.EUC_KR)]
        case "big5", "big5-hkscs", "x-x-big5":
            return [cf(.big5_HKSCS_1999), .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))]
        default:
            let id = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            guard id != kCFStringEncodingInvalidId else { return [] }
            return [String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(id))]
        }
    }

    // MARK: Tags

    /// Attributes whose value the importer loads (`href` only outside hyperlinks).
    private static let urlAttributes: Set<String> = [
        "src", "href", "xlink:href", "data", "background", "poster", "lowsrc", "dynsrc", "codebase", "archive",
        "classid", "manifest", "icon", "action", "formaction",
    ]
    private static let srcsets: Set<String> = ["srcset", "imagesrcset"]
    private static let hyperlinks: Set<String> = ["a", "area"]
    /// Elements whose content is raw text, not markup.
    private static let rawText: Set<String> = ["script", "textarea", "title", "xmp"]

    static func rewrite(_ html: String, base: URL?, inside: URL?) -> String {
        let u = Array(html.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(u.count + 64)
        let ctx = Context(base: base, inside: inside)
        var i = 0
        while i < u.count {
            guard u[i] == lt, i + 1 < u.count else { out.append(u[i]); i += 1; continue }
            let next = u[i + 1]
            if starts(u, i, "<!--") {
                let end = find(u, "-->", from: i + 4).map { $0 + 3 } ?? u.count
                out.append(contentsOf: u[i..<end]); i = end
            } else if next == bang || next == question || next == slash {
                let end = (u[i...].firstIndex(of: gt)).map { $0 + 1 } ?? u.count
                out.append(contentsOf: u[i..<end]); i = end
            } else if isLetter(next) {
                i = tag(u, i, &out, ctx)
            } else {
                out.append(u[i]); i += 1
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    struct Context { let base: URL?; let inside: URL? }

    /// Copies one start tag from `start` (rewriting URL values) and, for `<style>` and raw-text elements, its content.
    private static func tag(_ u: [UInt16], _ start: Int, _ out: inout [UInt16], _ ctx: Context) -> Int {
        var i = start + 1
        while i < u.count, !isSpace(u[i]), u[i] != gt, u[i] != slash { i += 1 }
        let name = String(decoding: u[(start + 1)..<i], as: UTF16.self).lowercased()
        out.append(contentsOf: u[start..<i])
        var attrs: [(name: String, value: String)] = []
        var pending: [(at: Int, len: Int, quote: UInt16?, range: Range<Int>, name: String)] = []
        while i < u.count {
            if isSpace(u[i]) || u[i] == slash { out.append(u[i]); i += 1; continue }
            if u[i] == gt { break }
            let ns = i
            while i < u.count, !isSpace(u[i]), u[i] != gt, u[i] != eq, !(u[i] == slash && i + 1 < u.count && u[i + 1] == gt) { i += 1 }
            if i == ns { out.append(u[i]); i += 1; continue }
            let attr = String(decoding: u[ns..<i], as: UTF16.self).lowercased()
            out.append(contentsOf: u[ns..<i])
            var j = i
            while j < u.count, isSpace(u[j]) { j += 1 }
            guard j < u.count, u[j] == eq else { attrs.append((attr, "")); continue }
            j += 1
            while j < u.count, isSpace(u[j]) { j += 1 }
            out.append(contentsOf: u[i..<j]); i = j
            var quote: UInt16?
            let vs: Int, ve: Int
            if i < u.count, u[i] == dq || u[i] == sq {
                quote = u[i]
                vs = i + 1
                ve = u[vs...].firstIndex(of: u[i]) ?? u.count
                i = min(ve + 1, u.count)
            } else {
                vs = i
                while i < u.count, !isSpace(u[i]), u[i] != gt { i += 1 }
                ve = i
            }
            let value = String(decoding: u[vs..<ve], as: UTF16.self)
            attrs.append((attr, value))
            let from = quote == nil ? vs : vs - 1
            pending.append((out.count, i - from, quote, vs..<ve, attr))
            out.append(contentsOf: u[from..<i])
        }
        // Rewrite values from the back so earlier output offsets stay valid.
        for p in pending.reversed() {
            let value = String(decoding: u[p.range], as: UTF16.self)
            guard let new = replacement(tag: name, attr: p.name, value: value, attrs: attrs, ctx) else { continue }
            let q = p.quote ?? dq
            out.replaceSubrange(p.at..<(p.at + p.len), with: [q] + Array(new.utf16) + [q])
        }
        guard i < u.count else { return i }
        out.append(u[i]); i += 1   // '>'
        if name == "style" || rawText.contains(name) {
            let end = findClose(u, name, from: i) ?? u.count
            let body = String(decoding: u[i..<end], as: UTF16.self)
            out.append(contentsOf: name == "style" ? Array(css(body, ctx).utf16) : Array(body.utf16))
            i = end
        }
        return i
    }

    /// New value for an attribute, or nil to keep it.
    private static func replacement(tag: String, attr: String, value: String, attrs: [(name: String, value: String)], _ ctx: Context) -> String? {
        if attr == "srcdoc" { return "" }   // a whole embedded document
        if attr == "style" {
            let d = decode(value), c = css(d, ctx)
            return c == d ? nil : c.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
        }
        if srcsets.contains(attr) {
            let urls = value.split(separator: ",").compactMap { $0.split(whereSeparator: \.isWhitespace).first.map(String.init) }
            return urls.contains { blocked($0, ctx) } ? "" : nil
        }
        if tag == "meta", attr == "content",
           attrs.contains(where: { $0.name == "http-equiv" && decode($0.value).lowercased() == "refresh" }) {
            let d = decode(value)
            guard let r = d.range(of: #"(?i)url\s*=\s*['"]?"#, options: .regularExpression) else { return nil }
            return blocked(String(d[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "'\" ")), ctx) ? "" : nil
        }
        guard urlAttributes.contains(attr), !(attr.hasSuffix("href") && hyperlinks.contains(tag)) else { return nil }
        return blocked(value, ctx) ? "about:blank" : nil
    }

    // MARK: CSS

    /// Rewrites `url(...)` values and quoted strings (`@import "..."`, `image-set("...")`) that would load.
    private static func css(_ s: String, _ ctx: Context) -> String {
        let u = Array(s.utf16)
        var out: [UInt16] = []
        var i = 0
        let blank = Array("about:blank".utf16)
        while i < u.count {
            if starts(u, i, "/*") {
                let end = find(u, "*/", from: i + 2).map { $0 + 2 } ?? u.count
                out.append(contentsOf: u[i..<end]); i = end
            } else if u[i] == dq || u[i] == sq {
                let q = u[i]
                var j = i + 1
                while j < u.count, u[j] != q { j += u[j] == backslash ? 2 : 1 }
                let value = String(decoding: u[(i + 1)..<min(j, u.count)], as: UTF16.self)
                if blocked(cssUnescape(value), ctx) { out.append(q); out.append(contentsOf: blank); out.append(q) }
                else { out.append(contentsOf: u[i..<min(j + 1, u.count)]) }
                i = min(j + 1, u.count)
            } else if startsIgnoringCase(u, i, "url(") {
                var j = i + 4
                while j < u.count, isSpace(u[j]) { j += 1 }
                if j < u.count, u[j] == dq || u[j] == sq {   // quoted: the string branch handles it
                    out.append(contentsOf: u[i..<j]); i = j; continue
                }
                let vs = j
                while j < u.count, u[j] != rparen { j += u[j] == backslash ? 2 : 1 }
                let value = String(decoding: u[vs..<min(j, u.count)], as: UTF16.self)
                out.append(contentsOf: u[i..<vs])
                out.append(contentsOf: blocked(cssUnescape(value), ctx) ? blank : Array(u[vs..<min(j, u.count)]))
                i = min(j, u.count)
            } else {
                out.append(u[i]); i += 1
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// CSS escapes (`\68 ttp`, `\:`) resolved.
    private static func cssUnescape(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        var out = "", hex = "", inEscape = false
        func flush() {
            if let v = UInt32(hex, radix: 16), let c = Unicode.Scalar(v) { out.unicodeScalars.append(c) }
            hex = ""; inEscape = false
        }
        for c in s {
            if inEscape {
                if c.isHexDigit, hex.count < 6 { hex.append(c); continue }
                if hex.isEmpty { out.append(c); inEscape = false; continue }
                flush()
                if c == " " { continue }
            }
            if c == "\\" { inEscape = true; continue }
            out.append(c)
        }
        if inEscape { flush() }
        return out
    }

    // MARK: URLs

    /// HTML character references resolved (`&#116;`, `&#x68`, `&colon;` ...).
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "colon": ":", "sol": "/",
                                       "bsol": "\\", "tab": "\t", "newline": "\n", "period": ".", "num": "#", "nbsp": " ",
                                       "lpar": "(", "rpar": ")", "quest": "?", "equals": "="]
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            var j = rest.index(after: amp)
            var body = ""
            while j < rest.endIndex, rest[j].isLetter || rest[j].isNumber || rest[j] == "#", body.count < 12 { body.append(rest[j]); j = rest.index(after: j) }
            var semi = false
            if j < rest.endIndex, rest[j] == ";" { j = rest.index(after: j); semi = true }
            let lower = body.lowercased()
            var scalar: Unicode.Scalar?
            if lower.hasPrefix("#x") { scalar = UInt32(lower.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init) }
            else if lower.hasPrefix("#") { scalar = UInt32(lower.dropFirst()).flatMap(Unicode.Scalar.init) }
            if let scalar { out.unicodeScalars.append(scalar) }
            else if let n = named[lower] { out += n }
            else { out += "&" + body + (semi ? ";" : "") }
            rest = rest[j...]
        }
        return out + rest
    }

    /// The URL would load something from the network, or a local file outside `inside`.
    static func blocked(_ raw: String, _ ctx: Context) -> Bool {
        // Browsers drop tabs and newlines inside URLs, trim spaces and controls, and read "\" as "/".
        let s = String(String.UnicodeScalarView(decode(raw).unicodeScalars.filter { $0.value > 0x20 && $0.value != 0x7F }))
            .replacingOccurrences(of: "\\", with: "/")
        guard !s.isEmpty else { return false }
        if s.hasPrefix("//") { return true }
        let lower = s.lowercased()
        if let colon = lower.firstIndex(of: ":"), let first = lower.first, first.isLetter,
           lower[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }) {
            switch String(lower[..<colon]) {
            case "data", "about", "cid": return false
            case "file":
                guard let inside = ctx.inside, let url = URL(string: s), url.host == nil || url.host == "" || url.host == "localhost" else { return true }
                return !contains(inside, url.path)
            default: return true
            }
        }
        guard let inside = ctx.inside, let base = ctx.base else { return false }
        let path = String(s.prefix { $0 != "?" && $0 != "#" })
        let decoded = path.removingPercentEncoding ?? path
        let target = decoded.hasPrefix("/") ? decoded : base.deletingLastPathComponent().appendingPathComponent(decoded).path
        return !contains(inside, target)
    }

    private static func contains(_ folder: URL, _ path: String) -> Bool {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let p = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return p == root || p.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    // MARK: Scanning helpers

    private static let lt = UInt16(UInt8(ascii: "<")), gt = UInt16(UInt8(ascii: ">")), slash = UInt16(UInt8(ascii: "/"))
    private static let bang = UInt16(UInt8(ascii: "!")), question = UInt16(UInt8(ascii: "?")), eq = UInt16(UInt8(ascii: "="))
    private static let dq = UInt16(UInt8(ascii: "\"")), sq = UInt16(UInt8(ascii: "'")), rparen = UInt16(UInt8(ascii: ")"))
    private static let backslash = UInt16(UInt8(ascii: "\\"))

    private static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D }
    private static func isLetter(_ c: UInt16) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }

    private static func starts(_ u: [UInt16], _ i: Int, _ s: String) -> Bool {
        let p = Array(s.utf16)
        return i + p.count <= u.count && Array(u[i..<(i + p.count)]) == p
    }

    private static func startsIgnoringCase(_ u: [UInt16], _ i: Int, _ s: String) -> Bool {
        let p = Array(s.lowercased().utf16)
        guard i + p.count <= u.count else { return false }
        for k in 0..<p.count { let c = u[i + k]; if (isLetter(c) ? c | 0x20 : c) != p[k] { return false } }
        return true
    }

    private static func find(_ u: [UInt16], _ s: String, from: Int) -> Int? {
        var i = from
        while i < u.count { if starts(u, i, s) { return i }; i += 1 }
        return nil
    }

    /// Start of the closing tag `</name` (case-insensitive).
    private static func findClose(_ u: [UInt16], _ name: String, from: Int) -> Int? {
        var i = from
        while i < u.count {
            if u[i] == lt, startsIgnoringCase(u, i, "</" + name) { return i }
            i += 1
        }
        return nil
    }
}
