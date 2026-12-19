import Foundation
import PDFKit
import CommonCrypto
import Security

/// Writes a PDF protected with the PDF 2.0 standard security handler, revision 6 (AES-256, /V 5 /R 6 /AESV3).
/// PDFKit's own password option only produces RC4-128 (/V 2 /R 3).
///
/// Approach: PDFKit serializes the document (classic xref, no object streams); every indirect object is then
/// re-emitted byte-for-byte except that strings and stream data are AES-256-CBC encrypted. Streams keep their
/// filters (Flate, DCT, JPX …) – nothing is decoded. R6 uses the file key for every object (no per-object key).
enum PDFEncryptor {
    struct Permissions: Equatable {
        var printing = true
        var copying = true
        var modifying = false
        var annotating = false

        static let all = Permissions(printing: true, copying: true, modifying: true, annotating: true)

        /// /P: bits 7–8 and 13–32 must be 1; bit 9 (fill forms) and 10 (accessibility) always granted.
        var value: Int32 {
            var p: UInt32 = 0xFFFF_F0C0 | (1 << 8) | (1 << 9)
            if printing { p |= (1 << 2) | (1 << 11) }
            if modifying { p |= (1 << 3) | (1 << 10) }
            if copying { p |= 1 << 4 }
            if annotating { p |= 1 << 5 }
            return Int32(bitPattern: p)
        }
    }

    enum Failure: LocalizedError {
        case serialization, unsupported(String), crypto, alreadyEncrypted, unsupportedPassword, verification

        var errorDescription: String? {
            switch self {
            case .serialization, .alreadyEncrypted: String(localized: "The document could not be prepared for encryption.")
            case .unsupported(let what): String(localized: "This PDF uses a structure Papyr cannot encrypt yet (\(what)). Nothing was saved.")
            case .crypto: String(localized: "Encryption failed. Nothing was saved.")
            case .unsupportedPassword: String(localized: "Use only letters A–Z, digits, spaces and common symbols in the password – macOS apps cannot open PDFs whose password has accented or non-Latin characters. Nothing was saved.")
            case .verification: String(localized: "The protected file could not be opened again for checking. Nothing was saved.")
            }
        }
    }

    static func encrypt(_ document: PDFDocument, userPassword: String, ownerPassword: String?, permissions: Permissions) throws -> Data {
        // An unlocked encrypted document re-serializes with its old (RC4) encryption; an empty user password
        // option makes PDFKit write it in the clear so it can be re-encrypted here.
        guard isSupported(userPassword), ownerPassword.map(isSupported) ?? true else { throw Failure.unsupportedPassword }
        guard let plain = document.dataRepresentation() else { throw Failure.serialization }
        let out: Data
        do {
            out = try encrypt(data: plain, userPassword: userPassword, ownerPassword: ownerPassword, permissions: permissions)
        } catch Failure.alreadyEncrypted {
            guard let clear = document.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: ""]) else { throw Failure.serialization }
            out = try encrypt(data: clear, userPassword: userPassword, ownerPassword: ownerPassword, permissions: permissions)
        }
        // Never hand out a file that cannot be opened again.
        guard let check = PDFDocument(data: out), check.isEncrypted,
              check.isLocked ? check.unlock(withPassword: userPassword) : userPassword.isEmpty,
              check.pageCount == document.pageCount else { throw Failure.verification }
        return out
    }

    /// PDFKit decomposes non-ASCII passwords (NFD) while the standard and other readers use composed UTF-8,
    /// so such a password would lock people out in one or the other. Printable ASCII works everywhere.
    static func isSupported(_ password: String) -> Bool {
        password.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }
    }

    /// Encrypts an unencrypted PDF file.
    static func encrypt(data: Data, userPassword: String, ownerPassword: String?, permissions: Permissions) throws -> Data {
        var parser = Parser(Array(data))
        let file = try parser.parse()
        if file.trailer.value(for: "Encrypt") != nil { throw Failure.alreadyEncrypted }
        guard case .ref(let rootNum, _)? = file.trailer.value(for: "Root") else { throw Failure.unsupported("no catalog") }

        var user = prepare(userPassword)
        var owner = prepare(ownerPassword ?? randomPassword())
        defer { wipe(&user); wipe(&owner) }
        var key = try random(32)
        defer { wipe(&key) }
        let dict = try securityDictionary(user: user, owner: owner, key: key, permissions: permissions)

        var w = Writer(key: key)
        w.out.reserveCapacity(data.count + data.count / 8 + 4096)
        w.raw("%PDF-1.7\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".unicodeScalars.map { UInt8($0.value) })
        var offsets: [Int: (offset: Int, gen: Int)] = [:]
        for num in file.objects.keys.sorted() {
            let obj = file.objects[num]!
            offsets[num] = (w.out.count, obj.gen)
            w.raw("\(num) \(obj.gen) obj\n")
            var value = obj.value
            if num == rootNum { value = addExtension(value) }
            if let stream = obj.stream {
                let encrypted = try w.aes(stream)
                guard case .dict(var entries) = value else { throw Failure.unsupported("stream without dictionary") }
                entries.removeAll { $0.key == Array("/Length".utf8) }
                entries.append((Array("/Length".utf8), .raw(Array(String(encrypted.count).utf8))))
                try w.emit(.dict(entries), encrypt: true)
                w.raw("\nstream\r\n"); w.raw(encrypted); w.raw("\nendstream")
            } else {
                try w.emit(value, encrypt: true)
            }
            w.raw("\nendobj\n")
        }
        let encNum = (file.objects.keys.max() ?? 0) + 1
        offsets[encNum] = (w.out.count, 0)
        w.raw("\(encNum) 0 obj\n"); w.raw(dict); w.raw("\nendobj\n")

        let size = encNum + 1
        let xref = w.out.count
        w.raw("xref\n0 \(size)\n")
        let free = (1..<size).filter { offsets[$0] == nil }
        w.raw(String(format: "%010d 65535 f\r\n", free.first ?? 0))
        for n in 1..<size {
            if let o = offsets[n] { w.raw(String(format: "%010d %05d n\r\n", o.offset, o.gen)) }
            else { w.raw(String(format: "%010d 00000 f\r\n", free.first { $0 > n } ?? 0)) }
        }
        var first = try random(16)
        if case .array(let ids)? = file.trailer.value(for: "ID"), case .str(let s)? = ids.first, !s.isEmpty { first = s }
        let second = try random(16)
        w.raw("trailer\n<< /Size \(size) /Root \(rootNum) 0 R")
        if case .ref(let n, let g)? = file.trailer.value(for: "Info") { w.raw(" /Info \(n) \(g) R") }
        w.raw(" /Encrypt \(encNum) 0 R /ID [<"); w.raw(hex(first)); w.raw("> <"); w.raw(hex(second)); w.raw(">] >>\n")
        w.raw("startxref\n\(xref)\n%%EOF\n")
        return Data(w.out)
    }

    // MARK: Security handler (ISO 32000-2, 7.6.4.3.3 / 7.6.4.4)

    private static func securityDictionary(user: [UInt8], owner: [UInt8], key: [UInt8], permissions: Permissions) throws -> [UInt8] {
        // Algorithm 8: U and UE.
        let uSalts = try random(16)
        let u = try hash(user, salt: Array(uSalts[0..<8]), udata: []) + uSalts
        var ueKey = try hash(user, salt: Array(uSalts[8..<16]), udata: [])
        defer { wipe(&ueKey) }
        let ue = try aesRaw(key, key: ueKey, iv: [UInt8](repeating: 0, count: 16), ecb: false)
        // Algorithm 9: O and OE (salted with the 48-byte U).
        let oSalts = try random(16)
        let o = try hash(owner, salt: Array(oSalts[0..<8]), udata: u) + oSalts
        var oeKey = try hash(owner, salt: Array(oSalts[8..<16]), udata: u)
        defer { wipe(&oeKey) }
        let oe = try aesRaw(key, key: oeKey, iv: [UInt8](repeating: 0, count: 16), ecb: false)
        // Algorithm 10: Perms.
        let p = UInt32(bitPattern: permissions.value)
        var perms: [UInt8] = [UInt8(p & 0xFF), UInt8((p >> 8) & 0xFF), UInt8((p >> 16) & 0xFF), UInt8(p >> 24), 0xFF, 0xFF, 0xFF, 0xFF,
                              UInt8(ascii: "T"), UInt8(ascii: "a"), UInt8(ascii: "d"), UInt8(ascii: "b")]
        perms += try random(4)
        let permsEnc = try aesRaw(perms, key: key, iv: nil, ecb: true)
        var d = "<< /Filter /Standard /V 5 /R 6 /Length 256 /CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >>"
        d += " /StmF /StdCF /StrF /StdCF /EncryptMetadata true /P \(permissions.value)"
        d += " /O <\(String(decoding: hex(o), as: UTF8.self))> /U <\(String(decoding: hex(u), as: UTF8.self))>"
        d += " /OE <\(String(decoding: hex(oe), as: UTF8.self))> /UE <\(String(decoding: hex(ue), as: UTF8.self))>"
        d += " /Perms <\(String(decoding: hex(permsEnc), as: UTF8.self))> >>"
        return Array(d.utf8)
    }

    /// Algorithm 2.B: SHA-256/384/512 loop over AES-128-CBC rounds.
    static func hash(_ password: [UInt8], salt: [UInt8], udata: [UInt8]) throws -> [UInt8] {
        var k = sha(256, password + salt + udata)
        var round = 0
        while true {
            let block = password + k + udata
            var k1 = [UInt8](); k1.reserveCapacity(block.count * 64)
            for _ in 0..<64 { k1 += block }
            let e = try aesRaw(k1, key: Array(k[0..<16]), iv: Array(k[16..<32]), ecb: false)
            wipe(&k1)
            let mod = e[0..<16].reduce(0) { $0 + Int($1) } % 3
            k = sha(mod == 0 ? 256 : mod == 1 ? 384 : 512, e)
            round += 1
            if round >= 64 && Int(e[e.count - 1]) <= round - 32 { break }
        }
        return Array(k[0..<32])
    }

    private static func sha(_ bits: Int, _ data: [UInt8]) -> [UInt8] {
        switch bits {
        case 384: var o = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH)); CC_SHA384(data, CC_LONG(data.count), &o); return o
        case 512: var o = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH)); CC_SHA512(data, CC_LONG(data.count), &o); return o
        default: var o = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH)); CC_SHA256(data, CC_LONG(data.count), &o); return o
        }
    }

    /// AES without padding (input is a multiple of 16 bytes); key size picks AES-128/256.
    private static func aesRaw(_ input: [UInt8], key: [UInt8], iv: [UInt8]?, ecb: Bool) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: input.count + 16)
        var moved = 0
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(ecb ? kCCOptionECBMode : 0),
                             key, key.count, iv, input, input.count, &out, out.count, &moved)
        guard status == kCCSuccess else { throw Failure.crypto }
        return Array(out[0..<moved])
    }

    /// Random 16-byte IV, then AES-256-CBC with PKCS#7 padding (the form used for strings and streams).
    fileprivate static func aesCBC(_ input: ArraySlice<UInt8>, key: [UInt8]) throws -> [UInt8] {
        let iv = try random(16)
        var out = [UInt8](repeating: 0, count: 16 + input.count + 16)
        out.replaceSubrange(0..<16, with: iv)
        var moved = 0
        let status = out.withUnsafeMutableBytes { buf in
            input.withUnsafeBytes { src in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        key, key.count, iv, src.baseAddress, src.count, buf.baseAddress! + 16, buf.count - 16, &moved)
            }
        }
        guard status == kCCSuccess else { throw Failure.crypto }
        out.removeSubrange((16 + moved)...)
        return out
    }

    /// SASLprep is approximated by NFC; UTF-8, at most 127 bytes.
    static func prepare(_ password: String) -> [UInt8] {
        Array(Array(password.precomposedStringWithCanonicalMapping.utf8).prefix(127))
    }

    static func random(_ count: Int) throws -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &b) == errSecSuccess else { throw Failure.crypto }
        return b
    }

    static func randomPassword() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var rng = SecureRandom()
        return String((0..<32).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
    }

    static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { if let p = $0.baseAddress { _ = memset_s(p, $0.count, 0, $0.count) } }
    }

    fileprivate static func hex(_ bytes: [UInt8]) -> [UInt8] {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8](); out.reserveCapacity(bytes.count * 2)
        for b in bytes { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)]) }
        return out
    }

    /// Declares the AES-256 extension in a PDF 1.7 file (ExtensionLevel 8), as Acrobat does.
    private static func addExtension(_ value: Value) -> Value {
        guard case .dict(var entries) = value, !entries.contains(where: { $0.key == Array("/Extensions".utf8) }) else { return value }
        let adbe: Value = .dict([(Array("/BaseVersion".utf8), .raw(Array("/1.7".utf8))), (Array("/ExtensionLevel".utf8), .raw(Array("8".utf8)))])
        entries.append((Array("/Extensions".utf8), .dict([(Array("/ADBE".utf8), adbe)])))
        return .dict(entries)
    }
}

/// CSPRNG for `Int.random(using:)`.
private struct SecureRandom: RandomNumberGenerator {
    mutating func next() -> UInt64 {
        var v: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &v) { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        return v
    }
}

// MARK: Object model and parser

extension PDFEncryptor {
    /// Names, numbers, booleans, null are kept as their raw source bytes.
    indirect enum Value {
        case raw([UInt8])
        case str([UInt8])
        case array([Value])
        case dict([(key: [UInt8], value: Value)])
        case ref(Int, Int)

        func value(for key: String) -> Value? {
            guard case .dict(let entries) = self else { return nil }
            let k = Array(("/" + key).utf8)
            return entries.last { $0.key == k }?.value
        }
    }

    struct Object { var gen: Int; var value: Value; var stream: ArraySlice<UInt8>? }

    struct File { var objects: [Int: Object] = [:]; var trailer: Value = .dict([]) }

    struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ bytes: [UInt8]) { b = bytes }

        private static func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0 }
        private static func isDelimiter(_ c: UInt8) -> Bool {
            c == 40 || c == 41 || c == 60 || c == 62 || c == 91 || c == 93 || c == 123 || c == 125 || c == 47 || c == 37
        }

        mutating func parse() throws -> File {
            var file = File()
            var trailerSeen = false
            while true {
                skipSpace()
                guard i < b.count else { break }
                let start = i
                guard let tok = try token() else { break }
                switch tok {
                case .raw(let t) where Parser.integer(t) != nil:
                    let after = i
                    if let gen = readInt(), keyword("obj") {
                        var obj = Object(gen: gen, value: try value(), stream: nil)
                        skipSpace()
                        if keyword("stream") { obj.stream = try streamData(obj.value) }
                        skipSpace(); _ = keyword("endobj")
                        let type = obj.value.value(for: "Type")
                        if case .raw(let t)? = type, t == Array("/ObjStm".utf8) { throw Failure.unsupported("object streams") }
                        if case .raw(let t)? = type, t == Array("/XRef".utf8) {
                            if !trailerSeen { file.trailer = obj.value }   // xref-stream file: its dictionary is the trailer
                            continue
                        }
                        if obj.value.value(for: "Linearized") != nil { continue }
                        file.objects[Parser.integer(t)!] = obj
                    } else { i = after }
                case .raw(let t) where t == Array("trailer".utf8):
                    file.trailer = try value(); trailerSeen = true
                default:
                    if i == start { i += 1 }
                }
            }
            return file
        }

        private mutating func streamData(_ dict: Value) throws -> ArraySlice<UInt8> {
            if i < b.count, b[i] == 13 { i += 1 }
            if i < b.count, b[i] == 10 { i += 1 }
            let start = i
            if case .raw(let l)? = dict.value(for: "Length"), let n = Parser.integer(l), n >= 0, start + n <= b.count {
                var j = start + n
                while j < b.count, Parser.isSpace(b[j]) { j += 1 }
                if matches("endstream", at: j) { i = j + 9; return b[start..<start + n] }
            }
            // Indirect or wrong /Length: find the keyword and drop the EOL before it.
            guard let j = find("endstream", from: start) else { throw Failure.unsupported("unterminated stream") }
            var end = j
            if end > start, b[end - 1] == 10 { end -= 1 }
            if end > start, b[end - 1] == 13 { end -= 1 }
            i = j + 9
            return b[start..<end]
        }

        private func matches(_ word: String, at j: Int) -> Bool {
            let w = Array(word.utf8)
            guard j + w.count <= b.count else { return false }
            return b[j..<j + w.count].elementsEqual(w)
        }

        private func find(_ word: String, from j: Int) -> Int? {
            let w = Array(word.utf8)
            var k = j
            while k + w.count <= b.count {
                if b[k] == w[0], b[k..<k + w.count].elementsEqual(w) { return k }
                k += 1
            }
            return nil
        }

        private static func integer(_ t: [UInt8]) -> Int? {
            guard !t.isEmpty, t.count < 19, t.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
            return t.reduce(0) { $0 * 10 + Int($1 - 48) }
        }

        private mutating func readInt() -> Int? {
            let save = i
            skipSpace()
            var j = i
            while j < b.count, b[j] >= 48, b[j] <= 57 { j += 1 }
            if j > i, j == b.count || Parser.isSpace(b[j]) || Parser.isDelimiter(b[j]), let n = Parser.integer(Array(b[i..<j])) { i = j; return n }
            i = save
            return nil
        }

        private mutating func keyword(_ word: String) -> Bool {
            let save = i
            skipSpace()
            let w = Array(word.utf8)
            if matches(word, at: i), i + w.count == b.count || Parser.isSpace(b[i + w.count]) || Parser.isDelimiter(b[i + w.count]) {
                i += w.count; return true
            }
            i = save
            return false
        }

        private mutating func skipSpace() {
            while i < b.count {
                if Parser.isSpace(b[i]) { i += 1 }
                else if b[i] == 37 { while i < b.count, b[i] != 10, b[i] != 13 { i += 1 } }
                else { break }
            }
        }

        private enum Token { case raw([UInt8]), value(Value), arrayOpen, arrayClose, dictOpen, dictClose }

        private mutating func token() throws -> Token? {
            skipSpace()
            guard i < b.count else { return nil }
            let c = b[i]
            switch c {
            case 91: i += 1; return .arrayOpen
            case 93: i += 1; return .arrayClose
            case 60 where i + 1 < b.count && b[i + 1] == 60: i += 2; return .dictOpen
            case 62 where i + 1 < b.count && b[i + 1] == 62: i += 2; return .dictClose
            case 60: return .value(.str(hexString()))
            case 40: return .value(.str(literalString()))
            case 41, 62, 123, 125: i += 1; return .raw([c])
            default:
                let s = i
                i += 1
                while i < b.count, !Parser.isSpace(b[i]), !Parser.isDelimiter(b[i]) { i += 1 }
                return .raw(Array(b[s..<i]))
            }
        }

        mutating func value() throws -> Value {
            guard let t = try token() else { throw Failure.unsupported("truncated object") }
            return try value(from: t)
        }

        private mutating func value(from t: Token) throws -> Value {
            switch t {
            case .value(let v): return v
            case .raw(let r):
                if let n = Parser.integer(r) {
                    let save = i
                    if let g = readInt(), keyword("R") { return .ref(n, g) }
                    i = save
                }
                return .raw(r)
            case .arrayOpen:
                var items: [Value] = []
                while true {
                    guard let t = try token() else { throw Failure.unsupported("unterminated array") }
                    if case .arrayClose = t { break }
                    items.append(try value(from: t))
                }
                return .array(items)
            case .dictOpen:
                var entries: [(key: [UInt8], value: Value)] = []
                while true {
                    guard let t = try token() else { throw Failure.unsupported("unterminated dictionary") }
                    if case .dictClose = t { break }
                    guard case .raw(let k) = t, k.first == 47 else { throw Failure.unsupported("malformed dictionary") }
                    entries.append((k, try value()))
                }
                return .dict(entries)
            case .arrayClose, .dictClose: throw Failure.unsupported("unbalanced brackets")
            }
        }

        private mutating func hexString() -> [UInt8] {
            i += 1
            var out: [UInt8] = []
            var high: UInt8?
            while i < b.count, b[i] != 62 {
                let c = b[i]; i += 1
                let v: UInt8
                switch c {
                case 48...57: v = c - 48
                case 65...70: v = c - 55
                case 97...102: v = c - 87
                default: continue
                }
                if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
            }
            if let h = high { out.append(h << 4) }
            i += 1
            return out
        }

        private mutating func literalString() -> [UInt8] {
            i += 1
            var out: [UInt8] = []
            var depth = 1
            while i < b.count {
                let c = b[i]; i += 1
                switch c {
                case 40: depth += 1; out.append(c)
                case 41:
                    depth -= 1
                    if depth == 0 { return out }
                    out.append(c)
                case 13:
                    if i < b.count, b[i] == 10 { i += 1 }
                    out.append(10)
                case 92:
                    guard i < b.count else { return out }
                    let e = b[i]; i += 1
                    switch e {
                    case 110: out.append(10)
                    case 114: out.append(13)
                    case 116: out.append(9)
                    case 98: out.append(8)
                    case 102: out.append(12)
                    case 13: if i < b.count, b[i] == 10 { i += 1 }
                    case 10: break
                    case 48...55:
                        var v = Int(e - 48)
                        for _ in 0..<2 where i < b.count && b[i] >= 48 && b[i] <= 55 { v = v * 8 + Int(b[i] - 48); i += 1 }
                        out.append(UInt8(v & 0xFF))
                    default: out.append(e)
                    }
                default: out.append(c)
                }
            }
            return out
        }
    }

    struct Writer {
        let key: [UInt8]
        var out: [UInt8] = []

        mutating func raw(_ s: String) { out += Array(s.utf8) }
        mutating func raw(_ bytes: [UInt8]) { out += bytes }

        func aes(_ data: ArraySlice<UInt8>) throws -> [UInt8] { try PDFEncryptor.aesCBC(data, key: key) }

        mutating func emit(_ v: Value, encrypt: Bool) throws {
            switch v {
            case .raw(let r): out += r
            case .ref(let n, let g): raw("\(n) \(g) R")
            case .str(let s):
                let bytes = try encrypt ? aes(s[...]) : s
                out.append(60); out += PDFEncryptor.hex(bytes); out.append(62)
            case .array(let items):
                out.append(91)
                for (n, item) in items.enumerated() { if n > 0 { out.append(32) }; try emit(item, encrypt: encrypt) }
                out.append(93)
            case .dict(let entries):
                out += [60, 60]
                for e in entries { out.append(32); out += e.key; out.append(32); try emit(e.value, encrypt: encrypt) }
                out += [32, 62, 62]
            }
        }
    }
}
