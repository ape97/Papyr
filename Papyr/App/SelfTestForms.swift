import AppKit
import PDFKit

/// Headless checks of form detection, label matching and filling, on generated pages with invented data.
@MainActor
enum SelfTestForms {
    private static let me = ContactProfile(givenName: "Erika", familyName: "Beispiel", street: "Musterweg", houseNumber: "12a",
                                           postalCode: "12345", city: "Probstadt", country: "Germany", email: "erika@example.org",
                                           phone: "030 000000", mobile: "0170 0000000", birthday: "01.02.1980", company: "Muster AG", jobTitle: "Tester")

    private struct Expect { let label: String; let key: ContactKey?; let kind: FieldKind; let at: CGPoint }

    /// Draws in upright page coordinates (origin bottom-left).
    private struct Pen {
        let ctx: CGContext
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 11, font: String = "Helvetica") {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont(name: font, size: size)!]))
            ctx.textPosition = CGPoint(x: x, y: y); CTLineDraw(line, ctx)
        }
        func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, width: CGFloat = 0.7, dash: [CGFloat] = []) {
            ctx.setLineWidth(width); ctx.setLineDash(phase: 0, lengths: dash)
            ctx.move(to: CGPoint(x: x0, y: y0)); ctx.addLine(to: CGPoint(x: x1, y: y1)); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { ctx.setLineWidth(0.7); ctx.stroke(CGRect(x: x, y: y, width: w, height: h)) }
    }

    private static func page(_ size: CGSize, rotation: Int = 0, offset: CGPoint = .zero, _ draw: (Pen) -> Void) -> PDFPage {
        let turned = rotation % 180 != 0
        let crop = CGRect(origin: offset, size: turned ? CGSize(width: size.height, height: size.width) : size)
        var media = CGRect(x: 0, y: 0, width: crop.maxX + offset.x, height: crop.maxY + offset.y)
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &media, nil)!
        ctx.beginPDFPage(nil)
        ctx.concatenate(PageGeometry.displayTransform(box: crop, rotation: rotation).inverted())
        draw(Pen(ctx: ctx))
        ctx.endPDFPage(); ctx.closePDF()
        let document = PDFDocument(data: data as Data)!
        keep.append(document)
        let page = document.page(at: 0)!
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        return page
    }
    private static var keep: [PDFDocument] = []

    private static let a4 = CGSize(width: 595, height: 842)

    /// Ruled lines with labels left, then underscores, check boxes and boxes; laid out from the top of `size`.
    private static func german(_ p: Pen, _ size: CGSize) -> [Expect] {
        let top = size.height, x: CGFloat = 40
        var out: [Expect] = []
        p.text("Anmeldung zum Kurs", x, top - 40, 18, font: "Helvetica-Bold")
        for (i, row) in [("Vorname:", ContactKey.givenName), ("Name:", .familyName), ("Geburtsdatum:", .birthday), ("PLZ / Ort:", .postalCity)].enumerated() {
            let y = top - 80 - CGFloat(i) * 28
            p.text(row.0, x, y)
            p.line(x + 90, y - 2, x + 300, y - 2)
            out.append(Expect(label: String(row.0.dropLast()), key: row.1, kind: row.1 == .birthday ? .date : .text, at: CGPoint(x: x + 190, y: y + 4)))
        }
        let u = top - 196
        p.text("E-Mail: ______________________________", x, u)
        out.append(Expect(label: "E-Mail", key: .email, kind: .text, at: CGPoint(x: x + 140, y: u + 4)))
        p.text("Telefon: ", x, u - 26)
        p.line(x + 50, u - 28, x + 280, u - 28, width: 1, dash: [1, 2])
        out.append(Expect(label: "Telefon", key: .phone, kind: .text, at: CGPoint(x: x + 160, y: u - 22)))
        let c = u - 62
        p.box(x, c, 10, 10); p.text("Newsletter abonnieren", x + 16, c + 1)
        p.box(x + 180, c, 10, 10); p.text("Mitglied", x + 196, c + 1)
        out.append(Expect(label: "Newsletter abonnieren", key: nil, kind: .checkbox, at: CGPoint(x: x + 5, y: c + 5)))
        out.append(Expect(label: "Mitglied", key: nil, kind: .checkbox, at: CGPoint(x: x + 185, y: c + 5)))
        // grid with the label printed small in each cell
        let g = c - 60
        p.box(x, g, 320, 32); p.line(x + 220, g, x + 220, g + 32)
        p.text("Straße, Hausnummer", x + 3, g + 23, 7); p.text("Land", x + 223, g + 23, 7)
        out.append(Expect(label: "Straße, Hausnummer", key: .street, kind: .text, at: CGPoint(x: x + 100, y: g + 8)))
        out.append(Expect(label: "Land", key: .country, kind: .text, at: CGPoint(x: x + 260, y: g + 8)))
        // one box per character
        let k = g - 34
        p.text("Postleitzahl", x, k + 4)
        for i in 0..<5 { p.box(x + 90 + CGFloat(i) * 16, k, 16, 18) }
        out.append(Expect(label: "Postleitzahl", key: .postalCode, kind: .comb, at: CGPoint(x: x + 130, y: k + 9)))
        let b = k - 76
        p.text("Bemerkungen:", x, b + 56)
        p.box(x, b, 320, 50)
        out.append(Expect(label: "Bemerkungen", key: nil, kind: .multiline, at: CGPoint(x: x + 160, y: b + 25)))
        return out
    }

    /// Label under the line (German) and label above the line (English), signature.
    private static func stacked(_ p: Pen, _ size: CGSize) -> [Expect] {
        let top = size.height, x: CGFloat = 40
        var out: [Expect] = []
        for (i, row) in [("Name, Vorname", ContactKey.familyGiven), ("Anschrift", .fullAddress), ("Name des Kindes", nil), ("Ort, Datum", .placeDate)].enumerated() {
            let y = top - 80 - CGFloat(i) * 36
            p.line(x, y, x + 240, y)
            p.text(row.0, x, y - 9, 8)
            out.append(Expect(label: row.0, key: row.1, kind: row.1 == .placeDate ? .date : .text, at: CGPoint(x: x + 120, y: y + 6)))
        }
        for (i, row) in [("First name", ContactKey.givenName), ("Last name", .familyName), ("Name of employer", nil), ("Signature", nil)].enumerated() {
            let y = top - 270 - CGFloat(i) * 40
            p.text(row.0, x, y)
            p.line(x, y - 18, x + 240, y - 18)
            out.append(Expect(label: row.0, key: row.1, kind: row.0 == "Signature" ? .signature : .text, at: CGPoint(x: x + 120, y: y - 12)))
        }
        return out
    }

    private static func prose(_ p: Pen) {
        p.text("Annual report of the invented club", 60, 780, 20, font: "Helvetica-Bold")
        p.line(60, 772, 535, 772)
        p.text("An underlined subheading", 60, 740, 13); p.line(60, 737, 209, 737)
        for i in 0..<30 {
            p.text("The members met regularly and discussed the plans for the coming season in detail.", 60, 710 - CGFloat(i) * 16, 11, font: i % 2 == 0 ? "Times-Roman" : "Helvetica")
        }
        p.line(60, 215, 250, 215)
        p.text("1 A footnote that explains where the numbers above were taken from.", 60, 203, 8)
    }

    private static func invoice(_ p: Pen) {
        p.text("Invoice 2041", 50, 780, 18, font: "Helvetica-Bold")
        let columns: [CGFloat] = [50, 100, 340, 430, 540]
        for row in 0...8 { p.line(50, 700 - CGFloat(row) * 22, 540, 700 - CGFloat(row) * 22) }
        for c in columns { p.line(c, 700, c, 524) }
        for row in 0..<8 {
            let cells = row == 0 ? ["Pos", "Description", "Quantity", "Amount"] : ["\(row)", "Invented article number \(row)", "3", "\(row * 7),50"]
            for (i, s) in cells.enumerated() { p.text(s, columns[i] + 4, 685 - CGFloat(row) * 22) }
        }
        // a borderless table with separators
        for row in 0..<5 {
            let y = 460 - CGFloat(row) * 20
            p.text("Service \(row)", 50, y); p.text("12 hours", 250, y); p.text("480,00", 470, y)
            p.line(50, y - 5, 540, y - 5)
        }
        p.text("Total", 380, 340); p.text("1234,00", 470, 340); p.line(380, 336, 540, 336)
    }

    // MARK: Checks

    private static func shot(_ page: PDFPage, _ fields: [FormField], _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PAPYR_SHOTS"], let img = OCR.render(page, dpi: 110) else { return }
        let size = PageGeometry.displaySize(page)
        let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        ctx.scaleBy(x: CGFloat(img.width) / size.width, y: CGFloat(img.height) / size.height)
        // what the file itself shows on top: the text boxes written into it
        ctx.saveGState()
        ctx.setBlendMode(.multiply)
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
        for f in fields {
            ctx.setStrokeColor(NSColor.systemRed.cgColor); ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.15).cgColor)
            let r = PageGeometry.toDisplay(f.rect, on: page)
            ctx.fill(r); ctx.stroke(r)
        }
        try? NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    /// Every expected field found with label, key and kind; at most `extra` others.
    private static func verify(_ page: PDFPage, _ expected: [Expect], _ name: String, scan: Bool = false, extra: Int = 0, _ check: (Bool, String) -> Void) {
        let fields = FormDetector.detect(page)
        shot(page, fields, name.replacingOccurrences(of: " ", with: "-"))
        func words(_ s: String) -> String { ContactLabel.words(s).joined(separator: " ") }
        var wrong: [String] = [], matched = Set<Int>()
        for e in expected {
            let hit = fields.indices.first { PageGeometry.toDisplay(fields[$0].rect, on: page).insetBy(dx: -3, dy: -3).contains(e.at) && !matched.contains($0) }
            guard let i = hit else { wrong.append("missing \(e.label)"); continue }
            matched.insert(i)
            let f = fields[i]
            // recognised text may differ in a letter; keys must not
            if f.detail != e.key { wrong.append("\(e.label): key \(f.detail?.rawValue ?? "-") (label \(f.label))") }
            if f.kind != e.kind { wrong.append("\(e.label): kind \(f.kind)") }
            if !scan, words(f.label) != words(e.label) { wrong.append("\(e.label): label \(f.label)") }
        }
        let others = fields.indices.filter { !matched.contains($0) }.map { "\(fields[$0].label)@\(PageGeometry.toDisplay(fields[$0].rect, on: page).integral)" }
        if others.count > extra { wrong.append("extra \(others)") }
        check(wrong.isEmpty, "forms: \(name) (\(expected.count - wrong.filter { $0.hasPrefix("missing") }.count)/\(expected.count) found, \(others.count) extra) \(wrong.joined(separator: "; "))")
    }

    private static func scanned(_ page: PDFPage) -> PDFPage {
        let size = PageGeometry.displaySize(page)
        let src = OCR.render(page, dpi: 200)!
        let ctx = CGContext(data: nil, width: src.width, height: src.height, bitsPerComponent: 8, bytesPerRow: src.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: src.width, height: src.height))
        ctx.translateBy(x: CGFloat(src.width) / 2, y: CGFloat(src.height) / 2); ctx.rotate(by: 0.004)
        ctx.draw(src, in: CGRect(x: -src.width / 2, y: -src.height / 2, width: src.width, height: src.height))
        let p = ctx.data!.bindMemory(to: UInt8.self, capacity: src.width * src.height * 4)
        var seed: UInt64 = 7
        for i in 0..<(src.width * src.height) {
            seed = seed &* 6364136223846793005 &+ 1
            let noise = Int(seed >> 59) - 16                       // -16...15, plus rare specks
            for c in 0..<3 { p[i * 4 + c] = UInt8(clamping: Int(p[i * 4 + c]) - 8 + noise - (seed % 2000 == 0 ? 200 : 0)) }
        }
        let out = OCR.rasterPage(image: ctx.makeImage()!, size: size, lines: [])!
        return out
    }

    static func run(_ check: (Bool, String) -> Void) async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-selftest-forms-\(UUID().uuidString)")
        setenv("PAPYR_PROFILE_DIR", dir.path, 1)
        defer { unsetenv("PAPYR_PROFILE_DIR"); try? FileManager.default.removeItem(at: dir); keep = [] }
        labels(check)
        storage(dir, check)
        geometry(check)
        detection(check)
        await filling(check)
        await widgets(check)
        await swapping(check)
        await limits(check)
        await others(check)
    }

    private static func labels(_ check: (Bool, String) -> Void) {
        let table: [(String, ContactKey?)] = [
            ("Vorname", .givenName), ("Nachname:", .familyName), ("Familienname", .familyName), ("Name", .fullName), ("Name, Vorname", .familyGiven),
            ("Vor- und Nachname", .fullName), ("Vorname, Name", .fullName), ("Anschrift", .fullAddress), ("Straße, Hausnummer", .street), ("STRASSE", .street),
            ("Haus-Nr.", .houseNumber), ("PLZ", .postalCode), ("PLZ/Ort", .postalCity), ("PLZ, Wohnort *", .postalCity), ("Wohnort", .city), ("Land", .country),
            ("E-Mail-Adresse", .email), ("Telefon (tagsüber)", .phone), ("Mobil-Nr.", .mobile), ("Geburtsdatum", .birthday), ("Geb. am", .birthday),
            ("Datum", .today), ("Ort, Datum", .placeDate), ("Firma", .company), ("Beruf", .jobTitle), ("First Name", .givenName), ("Surname", .familyName),
            ("Full name", .fullName), ("Street address", .street), ("ZIP Code", .postalCode), ("City", .city), ("City, State, ZIP", .postalCity),
            ("Email address", .email), ("Phone number", .phone), ("Date of Birth", .birthday), ("Company name", .company), ("Job title", .jobTitle),
            ("Date", .today), ("Name of applicant", .fullName), ("Prénom", .givenName), ("Nom de famille", .familyName), ("Code postal", .postalCode),
            ("Apellidos", .familyName), ("Fecha de nacimiento", .birthday), ("Indirizzo", .fullAddress), ("Cognome", .familyName),
            ("Name des Kindes", nil), ("Name of employer", nil), ("Anschrift des Arbeitgebers", nil), ("Vorname der Mutter", nil), ("Child's name", nil),
            ("Name des Vereins", nil), ("Emergency contact phone", nil), ("Geburtsort", nil), ("Vor- und Familienname", .fullName), ("Name, Vornamen", .familyGiven),
            ("Surname, Given names", .familyGiven), ("First Name and Last Name", .fullName), ("Vorname(n)", .givenName), ("Telefon tagsüber (optional)", .phone),
            ("Straße, Hausnummer", .street), ("PLZ, Ort", .postalCity), ("Ort des Unfalls", nil), ("IP address", nil), ("Telefon Hausarzt", nil),
            ("Next of kin phone", nil), ("Anschrift der Krankenkasse", nil), ("Name des Kindes", nil), ("Unterschriftsdatum", .today), ("Company name", .company), ("Place of birth", nil), ("Kontonummer", nil),
            ("Betrag in Euro", nil), ("Bitte beschreiben Sie hier ausführlich den Hergang mit Datum und Ort", nil), ("Lastschrift", nil),
            // other people
            ("Vorname des Ehemanns", nil), ("Name der Ehefrau", nil), ("Name, Vorname (Sohn)", nil), ("Name der Tochter", nil),
            ("Lebenspartner: Vorname", nil), ("Wife's first name", nil), ("Husband's name", nil), ("Son's first name", nil),
            ("Daughter's name", nil), ("Telefon des Vaters", nil), ("Anschrift des Vermieters", nil), ("Name des Vertreters", nil),
            ("Vorname des Vormunds", nil), ("Telefon des Zeugen", nil), ("E-Mail Ansprechpartner", nil), ("Vorname der Ehegattin", nil),
            // the same words with another meaning
            ("Contact person phone", nil), ("Telefon der Frau", nil), ("Work address", nil), ("Anschrift der Firma", nil), ("Company address", nil),
            ("Maiden surname", nil), ("Work phone", nil), ("Contact phone", .phone), ("Telefon (privat/geschäftlich)", .phone), ("Home address", .fullAddress),
            ("Herr/Frau Nachname", .familyName), ("Name der Firma", .company), ("Vorname der Person", .givenName),
            // today and full name only when nothing else is asked
            ("Middle name", nil), ("Datum der Geburt", .birthday), ("Datum der Eheschließung", nil), ("Date of accident", nil),
            ("Expiry date", nil), ("Name of the product", nil), ("Datum (TT.MM.JJJJ)", .today), ("Date of signature", .today),
            ("Today's date", .today), ("Name (in Druckbuchstaben)", .fullName), ("Name des Antragstellers", .fullName), ("1. Name", .fullName),
        ]
        for (limit, text, fits, into) in [(5, "123456", false, nil), (5, "12345", true, "12345"), (8, "1.2.1990", true, "01021990"), (8, "01.02.1990", true, "01021990"),
                                          (8, "01.02.19", true, "01.02.19"), (8, "01.02.202", true, "0102202"), (6, "1.2.90", true, "1.2.90"), (6, "01.02.90", true, "010290"), (6, "01.02.1990", false, nil), (8, "1/5/2026", true, "01052026"), (8, "123456789", false, nil), (0, "anything at all", true, "anything at all")] as [(Int, String, Bool, String?)] {
            let f = FormField(rect: .zero, kind: .comb, label: "", detail: nil, source: .detected, cells: limit)
            let want = limit == 0 ? "anythingatall" : into
            check(FormFill.accepts(text, in: f) == fits && FormFill.fitted(text, into: f) == want, "forms: \"\(text)\" in \(limit) boxes (\(FormFill.fitted(text, into: f) ?? "-"))")
        }
        let wrong = table.filter { ContactLabel.match($0.0) != $0.1 }.map { "\($0.0)->\(ContactLabel.match($0.0)?.rawValue ?? "-")" }
        check(wrong.isEmpty, "forms: label matching, \(table.count) labels \(wrong)")
        check(me.value(for: .familyGiven) == "Beispiel, Erika" && me.value(for: .street) == "Musterweg 12a"
              && me.value(for: .street, separateNumber: true) == "Musterweg" && me.value(for: .postalCity) == "12345 Probstadt"
              && me.value(for: .fullAddress) == "Musterweg 12a, 12345 Probstadt" && ContactProfile().value(for: .placeDate) == nil,
              "forms: values are composed from the details")
        let split = ContactProfile.splitStreet("Alte Probe Str. 7 b")
        check(split.street == "Alte Probe Str." && split.number == "7 b", "forms: street and house number split")
    }

    private static func storage(_ dir: URL, _ check: (Bool, String) -> Void) {
        check(ContactProfile.defaultFolder.path == dir.path && ContactProfile.load().isEmpty, "forms: storage redirected, empty at first")
        try? me.save()
        let mode = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("MyDetails.json").path))?[.posixPermissions] as? Int
        check(mode == 0o600 && ContactProfile.load() == me, "forms: details stored for the owner only")
        try? ContactProfile().save()
        check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("MyDetails.json").path), "forms: empty details remove the file")
    }

    private static func geometry(_ check: (Bool, String) -> Void) {
        let r = CGRect(x: 100, y: 150, width: 80, height: 20)
        let ok = [0, 90, 180, 270].allSatisfy { rotation in
            let p = page(CGSize(width: 400, height: 600), rotation: rotation, offset: CGPoint(x: 30, y: 45)) { _ in }
            let back = PageGeometry.fromDisplay(PageGeometry.toDisplay(r, on: p), on: p)
            return abs(back.minX - r.minX) < 0.01 && abs(back.minY - r.minY) < 0.01 && abs(back.width - r.width) < 0.01
        }
        check(ok, "forms: display space and back, rotated and offset pages")
    }

    private static func detection(_ check: (Bool, String) -> Void) {
        var e: [Expect] = []
        let plain = page(a4) { e = german($0, a4) }
        verify(plain, e, "German form", check)
        var s: [Expect] = []
        let two = page(a4) { s = stacked($0, a4) }
        verify(two, s, "labels under and above the line", check)
        verify(scanned(plain), e, "noisy scan of the German form", scan: true, extra: 1, check)
        verify(scanned(two), s, "noisy scan with labels under and above", scan: true, extra: 1, check)
        for (name, size) in [("A4 landscape", CGSize(width: 842, height: 595)), ("A5", CGSize(width: 420, height: 595)), ("Letter", CGSize(width: 612, height: 792))] {
            var x: [Expect] = []
            let p = page(size) { x = german($0, size) }
            verify(p, x, name, check)
        }
        for rotation in [90, 180, 270] {
            var x: [Expect] = []
            let p = page(a4, rotation: rotation) { x = german($0, a4) }
            verify(p, x, "rotated \(rotation)", check)
        }
        var x: [Expect] = []
        let shifted = page(a4, offset: CGPoint(x: 55, y: 70)) { x = german($0, a4) }
        verify(shifted, x, "offset crop box", check)
        verify(page(a4) { prose($0) }, [], "plain text page has no fields", check)
        verify(page(a4) { invoice($0) }, [], "invoice and tables have no fields", extra: 1, check)
        verify(scanned(page(a4) { invoice($0) }), [], "scanned invoice", extra: 2, check)
    }

    private static func window(_ page: PDFPage) -> (Workspace, CanvasView, UndoManager) {
        let doc = PDFDocument(); doc.insert(page, at: 0)
        let file = PDFFile(document: doc)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let ws = Workspace(file: file)
        let view = CanvasView()
        view.workspace = ws; ws.canvas = view
        view.document = file.pdf
        view.configure()
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 900)
        view.layoutDocumentView()
        return (ws, view, um)
    }

    private static func filling(_ check: (Bool, String) -> Void) async {
        for rotation in [0, 90] {
            var e: [Expect] = []
            let p = page(a4, rotation: rotation) { e = german($0, a4) }
            let (ws, view, um) = window(p)
            let note = rotation == 0 ? "" : " (rotated page)"
            ws.tool = .fill
            ws.forms.typed = me
            await ws.forms.settle()
            check((ws.forms.fieldCount ?? 0) >= e.count, "forms: tool analyses the visible page\(note) (\(ws.forms.fieldCount ?? -1) fields)")
            um.beginUndoGrouping()
            let n = await ws.forms.fillAll()
            um.endUndoGrouping()
            let texts = p.annotations.compactMap(\.contents)
            let wanted = ["Erika", "Beispiel", "01.02.1980", "12345 Probstadt", "erika@example.org", "030 000000", "Musterweg 12a", "Germany", "12345"]
            check(n == wanted.count && Set(texts) == Set(wanted), "forms: fill all writes the matched fields\(note) (\(n): \(texts))")
            shot(p, ws.forms.fields(on: p) ?? [], "filled-\(rotation)")
            let inside = p.annotations.allSatisfy { a in
                (ws.forms.fields(on: p) ?? []).contains { $0.rect.insetBy(dx: -3, dy: -5).contains(CGPoint(x: a.bounds.midX, y: a.bounds.midY)) }
            }
            check(inside, "forms: filled text stands in its field\(note)")
            um.beginUndoGrouping()
            let again = await ws.forms.fillAll()
            um.endUndoGrouping()
            check(again == 0, "forms: filled fields count as filled\(note)")
            um.undo(); um.undo()
            check(p.annotations.isEmpty, "forms: one undo step removes everything\(note) (\(p.annotations.count) left)")
            um.redo()
            check(p.annotations.count == n, "forms: redo fills again\(note)")
            view.document = nil
        }

        var e: [Expect] = []
        let p = page(a4) { e = german($0, a4) }
        let (ws, view, um) = window(p)
        um.groupsByEvent = true
        ws.tool = .fill
        ws.forms.typed = me
        await ws.forms.settle()
        _ = e
        let fields = ws.forms.fields(on: p) ?? []
        guard let first = fields.first(where: { $0.detail == .givenName }) else { check(false, "forms: first name field"); return }
        check(ws.forms.click(CGPoint(x: first.rect.midX, y: first.rect.midY), on: p), "forms: click on a field opens it")
        let editor = view.subviews.compactMap { $0 as? InlineEditor }.first
        let popover = ws.forms.popover
        check(editor != nil && popover?.superview === view && (popover?.frame.width ?? 0) >= 200 && (popover?.frame.height ?? 0) > 10,
              "forms: editor and suggestions shown")
        check(ws.forms.suggestions(for: first, on: p).first?.value == "Erika", "forms: suggestion is the first name")
        editor?.string = "Erika"
        editor?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        check(p.annotations.contains { $0.contents == "Erika" }, "forms: typing writes a text box")
        let next = view.subviews.compactMap { $0 as? InlineEditor }.first
        check(next != nil && next !== editor, "forms: Tab goes to the next field")
        next?.string = "Probe"
        ws.file.markSaved()
        var stopped = false
        do { _ = try UpdateDocuments.lastLook([ws]) } catch { stopped = (error as? UpdateInstaller.Failure) == .unsavedChanges }
        check(stopped && ws.file.isDirty, "forms: text still being typed stops an update")
        ws.canvas?.commitEditor()
        check(p.annotations.contains { $0.contents == "Probe" } && view.subviews.allSatisfy { !($0 is InlineEditor) }, "forms: commit closes the editor")
        _ = ws.forms.click(CGPoint(x: first.rect.midX, y: first.rect.midY), on: p)
        let re = view.subviews.compactMap { $0 as? InlineEditor }.first
        check(re?.string == "Erika", "forms: a filled field reopens with its text")
        re?.string = "Max"
        ws.canvas?.commitEditor()
        check(p.annotations.compactMap(\.contents).sorted() == ["Max", "Probe"], "forms: editing replaces the text box")
        if let box = fields.first(where: { $0.kind == .checkbox }) {
            let c = CGPoint(x: box.rect.midX, y: box.rect.midY)
            _ = ws.forms.click(c, on: p)
            let ticked = ws.forms.isFilled(box, on: p)
            _ = ws.forms.click(c, on: p)
            check(ticked && !ws.forms.isFilled(box, on: p), "forms: check box ticks and unticks")
        } else { check(false, "forms: check box field") }
        check(!ws.forms.click(CGPoint(x: 560, y: 40), on: p), "forms: clicks elsewhere pass through")
        view.document = nil
    }

    private static func widgets(_ check: (Bool, String) -> Void) async {
        let p = page(a4) { pen in
            pen.text("First name", 50, 700); pen.text("Name", 50, 670); pen.text("Name of employer", 50, 640); pen.text("Subscribe", 190, 602)
        }
        func widget(_ type: PDFAnnotationWidgetSubtype, _ name: String, _ r: CGRect) {
            let a = PDFAnnotation(bounds: r, forType: .widget, withProperties: nil)
            a.widgetFieldType = type
            if type == .button { a.widgetControlType = .checkBoxControl }
            a.fieldName = name
            p.addAnnotation(a)
        }
        widget(.text, "f1", CGRect(x: 170, y: 696, width: 200, height: 18))
        widget(.text, "f2", CGRect(x: 170, y: 666, width: 200, height: 18))
        widget(.text, "employerName", CGRect(x: 170, y: 636, width: 200, height: 18))
        widget(.button, "news", CGRect(x: 170, y: 598, width: 14, height: 14))
        widget(.text, "email", CGRect(x: 170, y: 560, width: 200, height: 18))
        let found = FormDetector.detect(p)
        check(found.count == 5 && found.allSatisfy { $0.source == .widget }
              && found.map(\.detail) == [.givenName, .familyName, nil, nil, .email] && found[3].kind == .checkbox && found[3].label == "Subscribe",
              "forms: widgets with their labels (\(found.map { "\($0.label)=\($0.detail?.rawValue ?? "-")" }))")
        let (ws, view, um) = window(p)
        ws.tool = .fill
        ws.forms.typed = me
        await ws.forms.settle()
        um.beginUndoGrouping()
        let n = await ws.forms.fillAll()
        um.endUndoGrouping()
        if let box = ws.forms.fields(on: p)?.first(where: { $0.kind == .checkbox }) {
            um.beginUndoGrouping(); ws.forms.set("✓", in: box, on: p); um.endUndoGrouping()
        }
        let saved = SelfTest.roundTrip(ws.file.pdf).page(at: 0)!
        let values = Dictionary(saved.annotations.compactMap { a in a.fieldName.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        check(n == 3 && values["f1"]?.widgetStringValue == "Erika" && values["f2"]?.widgetStringValue == "Beispiel"
              && values["email"]?.widgetStringValue == "erika@example.org" && (values["employerName"]?.widgetStringValue ?? "").isEmpty
              && values["news"]?.buttonWidgetState == .onState, "forms: widget values survive save and reload (\(n))")
        um.undo(); um.undo()
        check(p.annotations.allSatisfy { ($0.widgetStringValue ?? "").isEmpty || $0.widgetFieldType == .button }
              && p.annotations.first { $0.fieldName == "news" }?.buttonWidgetState == .offState, "forms: undo empties the widgets")
        view.document = nil
    }

    // MARK: Pages swapped by auto OCR

    private static func contents(_ page: PDFPage?) -> [String] { page?.annotations.compactMap(\.contents) ?? [] }

    private static func swapping(_ check: (Bool, String) -> Void) async {
        let scan = scanned(page(a4) { _ = german($0, a4) })
        let data = PDFDocument()
        data.insert(scan, at: 0)
        let bytes = data.dataRepresentation()!
        // editor opened while the page is being recognized (type), and before the pass reaches it (leave unchanged)
        for typing in [true, false] {
            let document = PDFDocument(data: bytes)!
            keep.append(document)
            let p = document.page(at: 0)!
            let (ws, view, um) = window(p)
            um.groupsByEvent = true
            ws.tool = .fill
            ws.forms.typed = me
            await ws.forms.settle()
            guard let first = ws.forms.fields(on: p)?.first(where: { $0.detail == .givenName }) else { check(false, "forms: field on a scan"); return }
            let at = CGPoint(x: first.rect.midX, y: first.rect.midY)
            if typing {
                ws.startAutoOCR()
                for _ in 0..<1000 where ws.autoOCR?.startOrder.isEmpty != false { await Task.yield() }
            }
            _ = ws.forms.click(at, on: p)
            guard let editor = view.subviews.compactMap({ $0 as? InlineEditor }).first else { check(false, "forms: editor on a scan"); return }
            if typing {
                // the progress chip clears once the recognized page has been dealt with
                for _ in 0..<600 where ws.ocrProgress != nil { try? await Task.sleep(for: .milliseconds(50)) }
                check(ws.ocrProgress == nil && ws.file.pdf.page(at: 0) === p, "forms: a result arriving under an open editor is not swapped in")
                editor.string = "Typed"
                view.commitEditor()
                check(contents(ws.file.pdf.page(at: 0)).contains("Typed"), "forms: text typed during OCR reaches the document")
            } else {
                ws.startAutoOCR()
                await ws.autoOCR?.drain()
                check(ws.file.pdf.page(at: 0) === p, "forms: auto OCR leaves the page with an open editor alone")
                view.commitEditor()
                for _ in 0..<200 where ws.file.pdf.page(at: 0) === p { try? await Task.sleep(for: .milliseconds(50)) }
                let new = ws.file.pdf.page(at: 0)!
                await ws.forms.settle()
                check(new !== p && ws.forms.fields(on: new)?.isEmpty == false, "forms: the page is recognized once the editor closes and its fields are found again")
            }
            ws.stopAutoOCR()
            view.document = nil
        }

        let old = page(a4) { _ = german($0, a4) }, new = page(a4) { _ = german($0, a4) }
        let (ws, view, um) = window(old)
        um.groupsByEvent = true
        ws.forms.typed = me
        let run = Task { await ws.forms.fillAll() }
        for _ in 0..<1000 where !ws.forms.searching { await Task.yield() }
        let swapped = ws.forms.searching && ws.file.replaceSilently(old, with: new)
        let n = await run.value
        let written = contents(ws.file.pdf.page(at: 0)).count
        check(swapped && n > 0 && written == n && old.annotations.isEmpty,
              "forms: fill all follows a page swapped during the analysis (swapped \(swapped), \(written) of \(n) in the document)")
        view.document = nil
    }

    // MARK: Limited and foreign fields

    private static func widget(_ type: PDFAnnotationWidgetSubtype, _ name: String, _ r: CGRect, on page: PDFPage, _ set: (PDFAnnotation) -> Void = { _ in }) {
        let a = PDFAnnotation(bounds: r, forType: .widget, withProperties: nil)
        a.widgetFieldType = type
        a.fieldName = name
        set(a)
        page.addAnnotation(a)
    }

    /// Fill All on a fresh window; returns the count and the values written into widgets, by name.
    private static func fill(_ page: PDFPage) async -> (n: Int, values: [String: String], ws: Workspace, view: CanvasView) {
        let (ws, view, um) = window(page)
        um.groupsByEvent = true
        ws.forms.typed = me
        let n = await ws.forms.fillAll()
        let widgets = page.annotations.filter { $0.type == "Widget" }
        let values = Dictionary(widgets.compactMap { a in a.fieldName.map { ($0, a.widgetStringValue ?? "") } }, uniquingKeysWith: { a, _ in a })
        return (n, values, ws, view)
    }

    private static func limits(_ check: (Bool, String) -> Void) async {
        let p = page(a4) { pen in
            pen.text("Geburtsdatum", 50, 700); pen.text("City", 50, 670)
            pen.text("Geburtsdatum", 50, 604); for i in 0..<8 { pen.box(170 + CGFloat(i) * 16, 600, 16, 18) }
            pen.text("Wohnort", 50, 564); for i in 0..<4 { pen.box(170 + CGFloat(i) * 16, 560, 16, 18) }
        }
        widget(.text, "born", CGRect(x: 170, y: 696, width: 200, height: 18), on: p) { $0.maximumLength = 8 }
        widget(.text, "town", CGRect(x: 170, y: 666, width: 200, height: 18), on: p) { $0.maximumLength = 5 }
        let r = await fill(p)
        check(r.values["born"] == "01021980" && r.values["town"] == "", "forms: maxLength takes a date without dots and cuts nothing off (\(r.values))")
        let flat = p.annotations.filter { $0.type != "Widget" }.compactMap(\.contents)
        check(r.n == 2 && flat == ["01021980"], "forms: comb boxes take a date without dots and stay empty when too short (\(r.n): \(flat))")
        r.view.document = nil

        // drop-down lists take their own options only
        let c = page(a4) { pen in pen.text("Country", 50, 700); pen.text("Email", 50, 670) }
        widget(.choice, "country", CGRect(x: 170, y: 696, width: 200, height: 18), on: c) { $0.choices = ["France", "Spain"] }
        widget(.text, "email", CGRect(x: 170, y: 666, width: 200, height: 18), on: c)
        let l = await fill(c)
        check(l.n == 1 && l.values["country"] == "" && l.values["email"] == me.email, "forms: fill all leaves a drop-down list alone (\(l.n): \(l.values))")
        l.view.document = nil

        // read-only and hidden widgets are no blank lines either
        let h = page(a4) { pen in
            pen.text("Vorname:", 40, 700); pen.line(130, 698, 340, 698)
            pen.text("Nachname:", 40, 660); pen.line(130, 658, 340, 658)
        }
        check(FormDetector.detect(h).count == 2, "forms: two lines before the widgets cover them")
        widget(.text, "locked", CGRect(x: 130, y: 698, width: 210, height: 16), on: h) { $0.isReadOnly = true }
        widget(.text, "hidden", CGRect(x: 130, y: 658, width: 210, height: 16), on: h) { $0.shouldDisplay = false }
        let under = FormDetector.detect(h)
        check(under.isEmpty, "forms: nothing detected where read-only or hidden widgets sit (\(under.map(\.label)))")
    }

    private static func others(_ check: (Bool, String) -> Void) async {
        let p = page(a4) { pen in
            func row(_ label: String, _ y: CGFloat) { pen.text(label, 40, y); pen.line(140, y - 2, 350, y - 2) }
            func heading(_ s: String, _ y: CGFloat) { pen.text(s, 40, y, 14, font: "Helvetica-Bold") }
            pen.text("Anmeldung zum Kurs", 40, 800, 18, font: "Helvetica-Bold")
            row("Vorname:", 760)
            heading("Angaben zum Kind", 724); row("Vorname:", 696); row("Name:", 668)
            heading("Angaben zur Person", 632); row("Telefon:", 604)
            heading("Employer", 568); row("Street address", 540); row("City:", 512)
        }
        let r = await fill(p)
        let written = contents(p).sorted()
        check(written == ["030 000000", "Erika"], "forms: fill all skips sections about other people until the next heading (\(written))")
        let child = (r.ws.forms.fields(on: p) ?? []).filter { $0.detail == .givenName }
        check(child.count == 2 && r.ws.forms.suggestions(for: child[1], on: p).first?.value == "Erika",
              "forms: a field in such a section still offers its suggestion on click")
        r.view.document = nil

        // a long heading in plain size opens such a section too; the date of a signature is a date, "date, signature" one line for both
        let q = page(a4) { pen in
            func row(_ label: String, _ y: CGFloat) { pen.text(label, 40, y); pen.line(180, y - 2, 390, y - 2) }
            row("Nachname:", 760)
            pen.text("Angaben zum Kind, für das Kindergeld beantragt wird", 40, 724); row("Vorname:", 696)
        }
        let s = await fill(q)
        check(contents(q) == ["Beispiel"], "forms: a long heading about a child counts (\(contents(q)))")
        s.view.document = nil
        // a sentence about the form itself does not lead back to the user's own part
        for (n, sentence) in ["Ihre Angaben sind freiwillig.", "Ihre Angaben sind freiwillig und werden nur für den Kurs gespeichert"].enumerated() {
            let v = page(a4) { pen in
                func row(_ label: String, _ y: CGFloat) { pen.text(label, 40, y); pen.line(180, y - 2, 390, y - 2) }
                pen.text("Angaben des Vaters", 40, 760); row("Vorname:", 730)
                pen.text(sentence, 40, 700); row("Nachname:", 670)
                pen.text("Angaben zur Person", 40, 640); row("Telefon:", 610)
            }
            let t = await fill(v)
            check(contents(v) == ["030 000000"], "forms: a plain sentence closes no section about someone else, \(n) (\(contents(v)))")
            t.view.document = nil
        }
        let d = page(a4) { pen in
            for (i, l) in ["Date of signature:", "Datum der Unterschrift:", "Datum, Unterschrift:"].enumerated() { pen.text(l, 40, 700 - CGFloat(i) * 40); pen.line(180, 698 - CGFloat(i) * 40, 390, 698 - CGFloat(i) * 40) }
        }
        let kinds = FormDetector.detect(d).map(\.kind)
        check(kinds == [.date, .date, .signature], "forms: date of a signature against a signature line (\(kinds))")
    }
}
