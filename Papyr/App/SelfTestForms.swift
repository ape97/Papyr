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
        buttons(check)
        buttonTraps(check)
        buttonCopies(check)
        buttonsAcrossPages(check)
        buttonLimits(check)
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

    // MARK: Check boxes and radio buttons

    /// A PDF from object bodies, numbered from 4; `annots` are on page 1, `second` on a page 2, `fields` in the form.
    private static func handmade(annots: String, second: String? = nil, fields: String, _ objects: [String]) -> Data {
        let page = { (annots: String) in "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Annots[\(annots)]>>" }
        let kids = second == nil ? "3 0 R" : "3 0 R \(objects.count + 4) 0 R"
        let all = ["<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[\(fields)]>>>>", "<</Type/Pages/Kids[\(kids)]/Count \(second == nil ? 1 : 2)>>",
                   page(annots)] + objects + (second.map { [page($0)] } ?? [])
        var s = "%PDF-1.7\n", at: [Int] = []
        for (i, o) in all.enumerated() { at.append(s.utf8.count); s += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let xref = s.utf8.count
        s += "xref\n0 \(all.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined()
        s += "trailer<</Size \(all.count + 1)/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF"
        return Data(s.utf8)
    }

    private static func stateForm(_ content: String) -> String {
        "<</Type/XObject/Subtype/Form/BBox[0 0 16 16]/Length \(content.utf8.count)>>stream\n\(content)\nendstream"
    }
    /// A red cross when on, a dot in the corner when off.
    private static let crossForm = stateForm("1 0 0 RG 2 w 3 3 m 13 13 l S 3 13 m 13 3 l S"), dotForm = stateForm("0 g 0 0 1 1 re f")

    private static func checkBox(_ entries: String) -> Data {
        handmade(annots: "4 0 R", fields: "4 0 R", ["<</Type/Annot/Subtype/Widget/FT/Btn/T(a)/F 4/P 3 0 R/Rect[20 20 36 36]\(entries)>>", crossForm, dotForm])
    }
    private static func checkBox(state: String, value: String) -> Data { checkBox("/V/\(value)/AS/\(value)/AP<</N<</\(state) 5 0 R/Off 6 0 R>>>>") }

    private struct Written { var v: String?, state: String?, parent: String?; var names: [String] = []; var onContent = "" }

    /// The widgets of a page as written, read without PDFKit.
    private static func written(_ data: Data, password: String = "", page number: Int = 1) -> [Written] {
        guard let provider = CGDataProvider(data: data as CFData), let cg = CGPDFDocument(provider) else { return [] }
        if cg.isEncrypted, !cg.unlockWithPassword(password) { return [] }
        var annots: CGPDFArrayRef?
        guard let page = cg.page(at: number)?.dictionary, CGPDFDictionaryGetArray(page, "Annots", &annots), let annots else { return [] }
        func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
            var p: UnsafePointer<CChar>?
            return CGPDFDictionaryGetName(d, key, &p) ? p.map { String(cString: $0) } : nil
        }
        return (0..<CGPDFArrayGetCount(annots)).compactMap { i in
            var w: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?, ap: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &w), let w else { return nil }
            var out = Written(v: name(w, "V"), state: name(w, "AS"))
            if CGPDFDictionaryGetDictionary(w, "Parent", &parent), let parent { out.parent = name(parent, "V") }
            guard CGPDFDictionaryGetDictionary(w, "AP", &ap), let ap, CGPDFDictionaryGetDictionary(ap, "N", &states), let states else { return out }
            var keys: [String] = [], content = ""
            CGPDFDictionaryApplyBlock(states, { key, object, _ in
                let n = String(cString: key)
                keys.append(n)
                var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
                if n != "Off", CGPDFObjectGetValue(object, .stream, &stream), let stream, let bytes = CGPDFStreamCopyData(stream, &format) {
                    content = String(decoding: bytes as Data, as: UTF8.self)
                }
                return true
            }, nil)
            out.names = keys.sorted(); out.onContent = content
            return out
        }
    }

    /// Dark pixels PDFKit draws inside widget `i` of page 1, its border left out.
    private static func ink(_ file: PDFFile, _ i: Int = 0) -> Int {
        let page = file.pdf.page(at: 0)!, r = page.annotations[i].bounds.insetBy(dx: 2, dy: 2), side = 48
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.scaleBy(x: CGFloat(side) / r.width, y: CGFloat(side) / r.height)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        page.draw(with: .mediaBox, to: ctx)
        let p = ctx.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
        return (0..<side * side).filter { Int(p[$0 * 4]) + Int(p[$0 * 4 + 1]) + Int(p[$0 * 4 + 2]) < 384 }.count
    }

    private static func buttons(_ check: (Bool, String) -> Void) {
        func open(_ data: Data) -> PDFFile { PDFFile(document: PDFDocument(data: data) ?? PDFDocument()) }
        func set(_ file: PDFFile, _ on: Bool, _ i: Int = 0) { file.pdf.page(at: 0)!.annotations[i].buttonWidgetState = on ? .onState : .offState }
        func isOn(_ file: PDFFile, _ i: Int = 0) -> Bool { file.pdf.page(at: 0)!.annotations[i].buttonWidgetState == .onState }
        func save(_ file: PDFFile, protect: PDFFile.Protection? = nil) -> Data { (try? file.saveData(protect: protect)) ?? Data() }
        func ticked(_ w: Written?, _ name: String) -> Bool { w?.v == name && w?.state == name && w?.names == ["Off", name].sorted() }
        func unticked(_ w: Written?) -> Bool { w?.v == "Off" && w?.state == "Off" && w?.names.count == 2 }
        func say(_ w: [Written]) -> String { w.map { "V=\($0.v ?? "-") AS=\($0.state ?? "-") N=\($0.names)" }.joined(separator: "; ") }

        for (name, state) in [("Yes", "Yes"), ("On", "On"), ("1", "1"), ("Ja bitte", "Ja#20bitte")] {
            let file = open(checkBox(state: state, value: "Off"))
            set(file, true)
            let first = save(file), second = save(file), reloaded = open(second)
            check([first, second].allSatisfy { ticked(written($0).first, name) && written($0).first?.onContent.contains("1 0 0 RG") == true }
                  && isOn(reloaded) && ink(reloaded) > 100, "forms: a ticked box stays ticked with its own look, state \(name) (\(say(written(second))), \(ink(reloaded)))")
            set(file, false)
            let same = save(file)
            set(reloaded, false)
            let off = save(reloaded), back = open(off)
            check(unticked(written(same).first) && unticked(written(off).first) && !isOn(back) && ink(back) < 20,
                  "forms: and can be unticked and saved again, state \(name) (\(say(written(off))), \(ink(back)))")
            set(back, true)
            check(ticked(written(save(back)).first, name), "forms: ticked a second time, state \(name)")
        }

        let secret = open(checkBox(state: "On", value: "Off"))
        set(secret, true)
        let locked = save(secret, protect: .init(password: "pw", permissions: .all))
        check(PDFDocument(data: locked)?.isLocked == true && ticked(written(locked, password: "pw").first, "On"),
              "forms: a ticked box in a password-protected save (\(say(written(locked, password: "pw"))))")
        let bare = open(checkBox(state: "On", value: "Off"))
        bare.metaStripped = true
        set(bare, true)
        check(ticked(written(save(bare)).first, "On"), "forms: a ticked box in a save without metadata")

        // saved by a build without the repair: one flat stream, /V a string, a stale /AS
        let damaged = open(checkBox("/V(On)/AS/Off/AP<</N 5 0 R>>"))
        let healed = open(save(damaged))
        let fine = ticked(written(save(healed)).first, "Yes") || ticked(written(save(healed)).first, "On")
        set(healed, false)
        check(fine && ink(open(save(healed))) < 20, "forms: a box damaged by an earlier save is repaired (\(say(written(save(damaged)))))")

        let kid = { (state: String, y: Int) in
            "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Parent 4 0 R/Rect[20 \(y) 36 \(y + 16)]/AS/Off/AP<</N<</\(state) 5 0 R/Off 6 0 R>>>>>>"
        }
        let group = open(handmade(annots: "7 0 R 8 0 R", fields: "4 0 R",
                                  ["<</FT/Btn/Ff 49152/T(r)/V/Off/Kids[7 0 R 8 0 R]>>", crossForm, dotForm, kid("A", 20), kid("Ja#20bitte", 60)]))
        set(group, true, 1)
        let b = save(group), chosen = open(b)
        check(written(b).map(\.parent) == ["Ja bitte", "Ja bitte"] && written(b).map(\.state) == ["Off", "Ja bitte"]
              && !isOn(chosen, 0) && isOn(chosen, 1) && ink(chosen, 1) > 100 && ink(chosen, 0) < 20,
              "forms: a radio choice survives save and reload (\(say(written(b))))")
        set(chosen, true, 0)
        let a = save(chosen), other = open(a)
        check(written(a).map(\.parent) == ["A", "A"] && written(a).map(\.state) == ["A", "Off"] && isOn(other, 0) && !isOn(other, 1),
              "forms: the radio choice can be changed (\(say(written(a))))")

        // the same damage on a radio group: the on names are gone, so neither button may be guessed at
        let lost = { (value: String, y: Int) in
            "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Parent 4 0 R/Rect[20 \(y) 36 \(y + 16)]/V(\(value))/AS/Off/AP<</N 5 0 R>>>>"
        }
        let dead = open(handmade(annots: "6 0 R 7 0 R", fields: "4 0 R",
                                 ["<</FT/Btn/Ff 49152/T(r)/V(A)/Kids[6 0 R 7 0 R]>>", crossForm, lost("A", 20), lost("Off", 60)]))
        let still = open(save(dead))
        check([dead, still].allSatisfy { !isOn($0, 0) && !isOn($0, 1) }, "forms: a damaged radio group is not turned on as a whole")

        // PDFKit's own new boxes, as on the demo order form: the tick shows on screen and in the file
        let demo = open(DemoDocs.form())
        let i = demo.pdf.page(at: 0)!.annotations.firstIndex { $0.fieldName == "express" }!
        set(demo, true, i)
        let onScreen = ink(demo, i)
        let ordered = save(demo), again = open(ordered)
        check(onScreen > 100 && isOn(again, i) && ink(again, i) > 100 && written(ordered)[i].names == ["Off", "Yes"],
              "forms: a new box shows its tick at once and after reload (\(onScreen), \(ink(again, i)))")
        set(again, false, i)
        check(ink(again, i) < 20 && ink(open(save(again)), i) < 20, "forms: and loses it again")
    }

    /// V (text or name), AS, and the normal appearance (state names with their content) of each widget of page 1.
    private static func buttonValues(_ data: Data) -> [String] {
        guard let provider = CGDataProvider(data: data as CFData), let cg = CGPDFDocument(provider) else { return [] }
        var annots: CGPDFArrayRef?
        guard let page = cg.page(at: 1)?.dictionary, CGPDFDictionaryGetArray(page, "Annots", &annots), let annots else { return [] }
        func content(_ s: CGPDFStreamRef) -> String {
            var format = CGPDFDataFormat.raw
            return String(decoding: CGPDFStreamCopyData(s, &format) as Data? ?? Data(), as: UTF8.self)
        }
        return (0..<CGPDFArrayGetCount(annots)).map { i in
            var w: CGPDFDictionaryRef?, ap: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?, flat: CGPDFStreamRef?, parent: CGPDFDictionaryRef?
            var name: UnsafePointer<CChar>?, string: CGPDFStringRef?
            guard CGPDFArrayGetDictionary(annots, i, &w), let w else { return "-" }
            var node = w
            var object: CGPDFObjectRef?
            if !CGPDFDictionaryGetObject(w, "V", &object), CGPDFDictionaryGetDictionary(w, "Parent", &parent), let parent { node = parent }
            var v = "-", state = "-", look = "-"
            if CGPDFDictionaryGetName(node, "V", &name), let name { v = "/" + String(cString: name) }
            else if CGPDFDictionaryGetString(node, "V", &string), let string { v = CGPDFStringCopyTextString(string) as String? ?? "?" }
            if CGPDFDictionaryGetName(w, "AS", &name), let name { state = String(cString: name) }
            if CGPDFDictionaryGetDictionary(w, "AP", &ap), let ap {
                if CGPDFDictionaryGetStream(ap, "N", &flat), let flat { look = content(flat) }
                else if CGPDFDictionaryGetDictionary(ap, "N", &states), let states {
                    var parts: [String] = []
                    CGPDFDictionaryApplyBlock(states, { key, object, _ in
                        var stream: CGPDFStreamRef?
                        if CGPDFObjectGetValue(object, .stream, &stream), let stream { parts.append(String(cString: key) + "=" + content(stream)) }
                        return true
                    }, nil)
                    look = parts.sorted().joined(separator: ",")
                }
            }
            return "V \(v) AS \(state) N \(look.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// Cases where repairing check boxes must leave things alone, or must not fall over.
    private static func buttonTraps(_ check: (Bool, String) -> Void) {
        func open(_ data: Data) -> PDFFile { PDFFile(document: PDFDocument(data: data) ?? PDFDocument()) }
        func save(_ file: PDFFile) -> Data { (try? file.saveData()) ?? Data() }
        let widget = "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Rect[20 20 36 36]"
        let states = "/AP<</N<</Yes 6 0 R/Off 7 0 R>>>>"

        // a text field in the same place as a check box, both orders
        for textFirst in [true, false] {
            let textField = widget + "/FT/Tx/T(t)/DA(/Helv 8 Tf 0 g)/V(hello)/AP<</N 8 0 R>>>>"
            let box = widget + "/FT/Btn/T(a)/V/Off/AS/Off" + states + ">>"
            let data = handmade(annots: textFirst ? "4 0 R 5 0 R" : "5 0 R 4 0 R", fields: "4 0 R 5 0 R",
                                [textField, box, crossForm, dotForm, stateForm("0 0 1 rg 1 1 4 4 re f")])
            let text = textFirst ? 0 : 1, other = 1 - text
            let before = buttonValues(data), file = open(data), after = buttonValues(save(file))
            check(after.count == 2 && after[text] == before[text],
                  "forms: a text field sharing a check box's place keeps value and look (\(after))")
            file.pdf.page(at: 0)!.annotations[other].buttonWidgetState = .onState
            let ticked = buttonValues(save(file))
            check(ticked.count == 2 && ticked[text] == before[text] && ticked[other].hasPrefix("V /Yes AS Yes N Off=0 g"),
                  "forms: and ticking that box repairs only the box (\(ticked))")
        }

        // coordinates far outside anything a page can have
        let huge = handmade(annots: "4 0 R", fields: "4 0 R",
                            ["<</Type/Annot/Subtype/Widget/FT/Btn/T(a)/Rect[0 0 100000000000000000000 16]/AP<</N 5 0 R>>>>", crossForm])
        check(!save(open(huge)).isEmpty, "forms: a box with a huge rectangle opens and saves")

        // appearances that refer to themselves or nest without end: not copied, never a crash or a hang
        func timed(_ data: Data) -> (bytes: Int, seconds: Double) {
            let start = Date()
            let file = open(data)
            file.pdf.page(at: 0)?.annotations.first?.buttonWidgetState = .onState
            return (save(file).count, Date().timeIntervalSince(start))
        }
        let box = widget + "/FT/Btn/T(a)/V/Off/AS/Off/AP<</N<</Yes 5 0 R/Off 6 0 R>>>>>>"
        func form(_ resources: String) -> String {
            "<</Type/XObject/Subtype/Form/BBox[0 0 16 16]/Resources \(resources)/Length 0>>stream\n\nendstream"
        }
        let itself = handmade(annots: "4 0 R", fields: "4 0 R",
                              [box, form("7 0 R"), dotForm, "<</A 7 0 R/B 7 0 R/C 7 0 R/D 7 0 R>>"])
        // 40 dictionaries, each naming the next one twice: a trillion copies when followed without a budget
        let branching = handmade(annots: "4 0 R", fields: "4 0 R",
                                 [box, form("7 0 R"), dotForm] + (7..<47).map { "<</A \($0 + 1) 0 R/B \($0 + 1) 0 R>>" } + ["<<>>"])
        let looped = timed(itself), wide = timed(branching)
        check(looped.bytes > 0 && wide.bytes > 0 && looped.seconds + wide.seconds < 20,
              "forms: appearances referring to themselves are bounded (\(looped), \(wide))")
        let links = 200_000
        let chain = handmade(annots: "4 0 R", fields: "4 0 R",
                             [box, form("<</XObject<</F 7 0 R>>>>"), dotForm]
                             + (7..<(7 + links)).map { form("<</XObject<</F \($0 + 1) 0 R>>>>") } + [form("<<>>")])
        let deep = timed(chain)
        check(deep.bytes > 0 && deep.seconds < 30, "forms: a chain of \(links) nested forms is bounded (\(deep))")

        // copies of the pages keep the second radio choice (serializing switches it off in memory)
        let kid = { (name: String, y: Int) in
            "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Parent 4 0 R/Rect[20 \(y) 36 \(y + 16)]/AS/\(name == "B" ? name : "Off")/AP<</N<</\(name) 7 0 R/Off 8 0 R>>>>>>"
        }
        let radio = handmade(annots: "5 0 R 6 0 R", fields: "4 0 R",
                             ["<</FT/Btn/Ff 49152/T(r)/V/B/Kids[5 0 R 6 0 R]>>", kid("A", 20), kid("B", 60), crossForm, dotForm])
        let source = open(radio)
        let pages = [source.pdf.page(at: 0)!]
        let merged = PDFDocument()
        for doc in [source.pdf, PDFDocument(data: checkBox(state: "Yes", value: "Off"))!] {
            merged.insert(doc.page(at: 0)!.copy() as! PDFPage, at: merged.pageCount)
        }
        let copies: [(String, Data?)] = [
            ("split", (try? source.exportSplit(.every(1)))?.first?.data),
            ("extract", try? source.exportData(pages: pages)),
            ("extracted document", OutlineWriter.data(source.extract(pages))),
            ("merge", OutlineWriter.data(merged))]
        for (how, data) in copies {
            let out = data.map { written($0) } ?? [], back = open(data ?? Data()).pdf.page(at: 0)?.annotations ?? []
            check(out.map(\.state) == ["Off", "B"] && back.map(\.buttonWidgetState) == [.offState, .onState],
                  "forms: \(how) keeps the second radio choice (\(out.map { "\($0.v ?? "-")/\($0.state ?? "-")" }))")
        }
        check(source.pdf.page(at: 0)!.annotations.map(\.buttonWidgetState) == [.offState, .onState],
              "forms: and the source keeps it on screen")

        // /V as a string beside a state named otherwise: the shown state counts
        let shown = open(checkBox("/V(Yes)/AS/On/AP<</N<</On 5 0 R/Off 6 0 R>>>>"))
        let kept = written(save(shown)).first
        check(kept?.v == "On" && kept?.state == "On", "forms: a shown tick survives a mismatching value (\(kept?.v ?? "-")/\(kept?.state ?? "-"))")

        // a healthy form: ticked and empty box, radio choice, inherited type, names with dots and umlauts
        let at = { (x: Int) in "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Rect[\(x) 20 \(x + 16) 36]" }
        let healthy = handmade(annots: "4 0 R 5 0 R 8 0 R 9 0 R", fields: "4 0 R 5 0 R 6 0 R", [
            at(20) + "/FT/Btn/T(Zustimmung f\\374r \\304)/V/Yes/AS/Yes/AP<</N<</Yes 10 0 R/Off 11 0 R>>>>>>",
            at(40) + "/FT/Btn/T(empty)/V/Off/AS/Off/AP<</N<</Yes 10 0 R/Off 11 0 R>>>>>>",
            "<</T(top)/Kids[7 0 R]>>",
            "<</FT/Btn/Ff 49152/T(r)/V/B/Parent 6 0 R/Kids[8 0 R 9 0 R]>>",
            at(60) + "/Parent 7 0 R/AS/Off/AP<</N<</A 10 0 R/Off 11 0 R>>>>>>",
            at(80) + "/Parent 7 0 R/AS/B/AP<</N<</B 10 0 R/Off 11 0 R>>>>>>",
            crossForm, dotForm])
        let before = buttonValues(healthy), after = buttonValues(save(open(healthy)))
        check(before.count == 4 && after == before, "forms: opening and saving leaves a healthy form as it is (\(after))")
    }

    /// Two radio buttons of one field, `on` chosen.
    private static func radioGroup(_ on: String) -> Data {
        let kid = { (name: String, y: Int) in
            "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Parent 4 0 R/Rect[20 \(y) 36 \(y + 16)]/AS/\(name == on ? name : "Off")/AP<</N<</\(name) 7 0 R/Off 8 0 R>>>>>>"
        }
        return handmade(annots: "5 0 R 6 0 R", fields: "4 0 R",
                        ["<</FT/Btn/Ff 49152/T(r)/V/\(on)/Kids[5 0 R 6 0 R]>>", kid("A", 20), kid("B", 60), crossForm, dotForm])
    }

    /// One radio group with a button on each of two pages: copying one page must not touch the other one.
    private static func buttonsAcrossPages(_ check: (Bool, String) -> Void) {
        func form(_ on: String) -> PDFFile {
            let kid = { (name: String, page: Int) in
                "<</Type/Annot/Subtype/Widget/F 4/P \(page) 0 R/Parent 4 0 R/Rect[20 20 36 36]/AS/\(name == on ? name : "Off")/AP<</N<</\(name) 7 0 R/Off 8 0 R>>>>>>"
            }
            let data = handmade(annots: "5 0 R", second: "6 0 R", fields: "4 0 R",
                                ["<</FT/Btn/Ff 49152/T(r)/V/\(on)/Kids[5 0 R 6 0 R]>>", kid("A", 3), kid("B", 9), crossForm, dotForm])
            return PDFFile(document: PDFDocument(data: data) ?? PDFDocument())
        }
        func states(_ doc: PDFDocument?) -> [String] {
            (0..<(doc?.pageCount ?? 0)).map { i in
                doc?.page(at: i)?.annotations.first?.buttonWidgetState == .onState ? (i == 0 ? "A" : "B") : "Off"
            }
        }
        let ways: [(name: String, pages: [Int])] = [
            ("extract 1", [0]), ("extract 2", [1]), ("extract both", [0, 1]), ("export 1", [0]), ("export both", [0, 1]),
            ("protected export", [0, 1]), ("split", [0]), ("split by size", [0, 1]), ("duplicate 1", [0]), ("duplicate 2", [1])]
        for (loaded, chosen) in [("A", 1), ("B", 0), ("Off", 1)] {
            let shown = [chosen == 0 ? "A" : "Off", chosen == 1 ? "B" : "Off"]
            for saved in [false, true] {
                var wrong: [String] = []
                for (how, numbers) in ways {
                    let file = form(loaded)
                    file.pdf.page(at: chosen)?.annotations.first?.buttonWidgetState = .onState
                    if saved { _ = try? file.saveData() }
                    if states(file.pdf) != shown { wrong.append("\(how): start \(states(file.pdf))") }
                    let pages = numbers.compactMap { file.pdf.page(at: $0) }
                    let password = how == "protected export" ? "pw" : ""
                    let data: Data?
                    switch how {
                    case "protected export": data = try? file.exportData(pages: pages, protect: .init(password: "pw", permissions: .all))
                    case "split": data = (try? file.exportSplit(.every(1)))?.first?.data
                    case "split by size": data = (try? file.exportSplit(.maxBytes(10_000)))?.first?.data       // the smallest limit: both pages fit
                    case _ where how.hasPrefix("extract"): data = OutlineWriter.data(file.extract(pages))
                    case _ where how.hasPrefix("export"): data = try? file.exportData(pages: pages)
                    default:
                        file.duplicate(pages)       // the copy stands right behind its page
                        let copy = file.pdf.page(at: numbers[0] + 1)?.annotations.first?.buttonWidgetState == .onState
                        if copy != (shown[numbers[0]] != "Off") { wrong.append("\(how): copy on screen \(copy)") }
                        file.pdf.removePage(at: numbers[0] + 1)
                        data = nil
                    }
                    if !how.hasPrefix("duplicate") {
                        let out = numbers.indices.flatMap { written(data ?? Data(), password: password, page: $0 + 1) }.map { $0.state ?? "-" }
                        if out != numbers.map({ shown[$0] }) { wrong.append("\(how): copy \(out)") }
                    }
                    if states(file.pdf) != shown { wrong.append("\(how): source on screen \(states(file.pdf))") }
                    let after = (try? file.saveData()) ?? Data()
                    let kept = (written(after) + written(after, page: 2)).map { $0.state ?? "-" }
                    if kept != shown { wrong.append("\(how): source saved \(kept)") }
                }
                check(wrong.isEmpty, "forms: a radio group across pages keeps its choice (\(loaded) loaded)\(saved ? " after a save" : "") (\(wrong.joined(separator: ", ")))")
            }
        }
    }

    /// Everything that leaves through a copy of the pages carries the state on screen, not the loaded one.
    private static func buttonCopies(_ check: (Bool, String) -> Void) {
        func open(_ data: Data) -> PDFFile { PDFFile(document: PDFDocument(data: data) ?? PDFDocument()) }
        func states(_ doc: PDFDocument?) -> [Bool] { doc?.page(at: 0)?.annotations.map { $0.buttonWidgetState == .onState } ?? [] }
        /// Sets a box, or like a click only the chosen radio button (`every`: the others as well, before it).
        func set(_ file: PDFFile, _ on: [Bool], every: Bool = false) {
            for (a, state) in zip(file.pdf.page(at: 0)!.annotations, on) where state || on.count == 1 || every {
                a.buttonWidgetState = state ? .onState : .offState
            }
        }
        let secret = (try? open(radioGroup("A")).saveData(protect: .init(password: "pw", permissions: .all))) ?? Data()
        func unlocked() -> PDFFile {
            let file = open(secret)
            _ = file.pdf.unlock(withPassword: "pw")
            file.unlockPassword = "pw"
            file.liftRestrictionsAfterUnlock()
            return file
        }
        let cases: [(name: String, make: () -> PDFFile, on: [Bool], shown: [String], password: String)] = [
            ("an unticked box", { open(checkBox(state: "Yes", value: "Yes")) }, [false], ["Off"], ""),
            ("a ticked box", { open(checkBox(state: "Yes", value: "Off")) }, [true], ["Yes"], ""),
            ("a changed radio choice", { open(radioGroup("A")) }, [false, true], ["Off", "B"], ""),
            ("a changed choice in a protected file", unlocked, [false, true], ["Off", "B"], "pw")]
        for c in cases {
            for (saved, every) in [(false, false), (true, false), (false, true), (true, true)] where !every || c.on.count > 1 {
                var wrong: [String] = []
                for how in ["export of pages", "split", "extract", "export", "image copy", "compression copy", "duplicate"] {
                    let file = c.make()
                    set(file, c.on, every: every)
                    if saved { _ = try? file.saveData() }
                    let pages = [file.pdf.page(at: 0)!]
                    let data: Data?
                    switch how {
                    case "export of pages": data = try? file.exportData(pages: pages)
                    case "split": data = (try? file.exportSplit(.every(1)))?.first?.data
                    case "extract": data = OutlineWriter.data(file.extract(pages))
                    case "export": data = try? file.exportData()
                    case "image copy":
                        let copy = try? file.detachedCopy(pages: pages)
                        if states(copy?.pdf) != c.on { wrong.append("image copy on screen") }
                        data = copy.flatMap { OutlineWriter.data($0.pdf) }
                    case "compression copy": data = try? file.detachedCopy().saveData(clear: true)
                    default:
                        file.duplicate(pages)
                        data = try? file.exportData(pages: [file.pdf.page(at: 1)!])
                    }
                    let out = written(data ?? Data(), password: c.password)
                    let back = PDFDocument(data: data ?? Data())
                    if back?.isLocked == true { _ = back?.unlock(withPassword: c.password) }
                    let radio = c.on.count > 1
                    let fine = out.map(\.state) == c.shown && out.allSatisfy { ($0.v ?? $0.parent) == (radio ? "B" : c.shown[0]) } && states(back) == c.on
                    if !fine { wrong.append("\(how) \(out.map { "\($0.v ?? $0.parent ?? "-")/\($0.state ?? "-")" })") }
                    if states(file.pdf) != c.on { wrong.append("\(how) changed the source") }
                }
                check(wrong.isEmpty, "forms: copies keep \(c.name)\(saved ? " after a save" : "")\(every ? ", all set" : "") (\(wrong.joined(separator: ", ")))")
            }
        }

        // two forms with the same field names merged: one field has one value, and no widget contradicts it
        for (name, first, second) in [("radio groups", radioGroup("A"), radioGroup("B")),
                                      ("boxes", checkBox(state: "Yes", value: "Yes"), checkBox(state: "Yes", value: "Off")),
                                      ("boxes, the ticked one last", checkBox(state: "Yes", value: "Off"), checkBox(state: "Yes", value: "Yes"))] {
            let merged = PDFDocument()
            for source in [open(first), open(second)] {
                merged.insert(CheckboxRepair.copy(source.pdf.page(at: 0)!)!, at: merged.pageCount)
            }
            _ = OutlineWriter.data(merged)
            let data = OutlineWriter.data(merged) ?? Data()      // the first writing must not change anything on screen
            let out = written(data) + written(data, page: 2)
            let values = Set(out.compactMap { $0.parent ?? $0.v }), shown = out.compactMap(\.state).filter { $0 != "Off" }
            let alone = written((try? open(first).saveData()) ?? Data()).map(\.state)
            check(values.count <= 1 && shown.allSatisfy(values.contains) && Array(out.map(\.state).prefix(alone.count)) == alone,
                  "forms: merged \(name) agree with their value and the first form stays as it was (\(out.map { "\($0.parent ?? $0.v ?? "-")/\($0.state ?? "-")" }))")
        }

        // a box ticked after merging is kept, also in a copy of the merged document
        for copied in [false, true] {
            let merged = open(checkBox(state: "Yes", value: "Off")), second = open(checkBox(state: "Yes", value: "Off"))
            merged.pdf.insert(CheckboxRepair.copy(second.pdf.page(at: 0)!)!, at: 1)
            merged.pdf.page(at: 1)!.annotations[0].buttonWidgetState = .onState
            let data = (copied ? OutlineWriter.data(merged.extract([merged.pdf.page(at: 0)!, merged.pdf.page(at: 1)!])) : try? merged.saveData()) ?? Data()
            let out = (written(data) + written(data, page: 2)).map { "\($0.v ?? $0.parent ?? "-")/\($0.state ?? "-")" }
            check(out == ["Yes/Yes", "Yes/Yes"], "forms: a box ticked after merging is kept\(copied ? " in a copy" : "") (\(out))")
        }

        // radio buttons sharing one export value without RadiosInUnison: PDFKit reports both on, one shows
        for flags in [49152, 49152 + (1 << 25)] {
            for (a, b) in [("Yes", "Off"), ("Off", "Yes")] {
                let kid = { (state: String, y: Int) in
                    "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/Parent 4 0 R/Rect[20 \(y) 36 \(y + 16)]/AS/\(state)/AP<</N<</Yes 7 0 R/Off 8 0 R>>>>>>"
                }
                let data = handmade(annots: "5 0 R 6 0 R", fields: "4 0 R",
                                    ["<</FT/Btn/Ff \(flags)/T(r)/V/Yes/Kids[5 0 R 6 0 R]>>", kid(a, 20), kid(b, 60), crossForm, dotForm])
                let out = written((try? open(data).saveData()) ?? Data())
                check(out.map(\.state) == [a, b], "forms: twin radio buttons stay as they were, flags \(flags) (\(out.map { $0.state ?? "-" }))")
            }
        }

        // field and state names outside Latin-1 (PDFDocEncoding), state names that are not UTF-8
        let entries = { (field: String, state: String) in "/T(\(field))/V/Off/AS/Off/AP<</N<</\(state) 5 0 R/Off 6 0 R>>>>" }
        let named = { (field: String, state: String) in
            handmade(annots: "4 0 R", fields: "4 0 R", ["<</Type/Annot/Subtype/Widget/FT/Btn/F 4/P 3 0 R/Rect[20 20 36 36]\(entries(field, state))>>", crossForm, dotForm])
        }
        for (field, state) in [("A\\240B", "Yes"), ("A\\200B", "Yes"), ("A\\205B", "Yes"), ("A\\234B", "Yes"), ("a", "#A0"), ("a", "#E2#82#AC"), ("a", "#E9")] {
            let file = open(named(field, state))
            set(file, [true])
            let data = (try? file.saveData()) ?? Data()
            let text = String(decoding: data, as: UTF8.self)
            check(text.contains("/V /\(state)") && text.contains("/AS /\(state)") && states(open(data).pdf) == [true],
                  "forms: the tick of a box named \(field) \(state) is kept")
        }
    }

    /// What the repair copies is bounded per box: a box that is too large stays as PDFKit wrote it, the next one does not.
    private static func buttonLimits(_ check: (Bool, String) -> Void) {
        /// Box a has `first` as its on appearance (object 8), box b a small one.
        func pair(_ first: Data) -> Data {
            let widget = { (name: String, y: Int, on: Int) in
                "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/FT/Btn/T(\(name))/Rect[20 \(y) 36 \(y + 16)]/V/Off/AS/Off/AP<</N<</Yes \(on) 0 R/Off 7 0 R>>>>>>"
            }
            let objects = ["<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields[4 0 R 5 0 R]>>>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
                           "<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]/Annots[4 0 R 5 0 R]>>",
                           widget("a", 20, 8), widget("b", 60, 6), crossForm, dotForm].map { Data($0.utf8) } + [first]
            var data = Data("%PDF-1.7\n".utf8), at: [Int] = []
            for (i, object) in objects.enumerated() {
                at.append(data.count)
                data += Data("\(i + 1) 0 obj\n".utf8) + object + Data("\nendobj\n".utf8)
            }
            let xref = data.count
            data += Data(("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined()
                          + "trailer<</Size \(objects.count + 1)/Root 1 0 R>>\nstartxref\n\(xref)\n%%EOF").utf8)
            return data
        }
        func packed(_ plain: Data) -> Data {
            var out = Data([0x78, 0x9C]) + ((try? (plain as NSData).compressed(using: .zlib) as Data) ?? Data())
            var a: UInt32 = 1, b: UInt32 = 0
            for byte in plain { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
            withUnsafeBytes(of: (b << 16 | a).bigEndian) { out.append(contentsOf: $0) }
            return Data("<</Type/XObject/Subtype/Form/BBox[0 0 16 16]/Filter/FlateDecode/Length \(out.count)>>stream\n".utf8)
                + out + Data("\nendstream".utf8)
        }
        var seed: UInt32 = 1
        let noise = Data((0..<400_000).map { _ in seed = seed &* 1_103_515_245 &+ 12345; return UInt8(truncatingIfNeeded: seed >> 16) })
        for (name, first) in [("unpacks to more than a box may take", packed(Data(repeating: 32, count: 17 << 20))),
                              ("is too long to be unpacked at all", packed(noise))] {
            let data = pair(first)
            let file = PDFFile(document: PDFDocument(data: data) ?? PDFDocument())
            file.pdf.page(at: 0)?.annotations.reversed().forEach { $0.buttonWidgetState = .onState }
            let out = written((try? file.saveData()) ?? Data())
            check(out.count == 2 && out[0].names.isEmpty && out[1].v == "Yes" && out[1].state == "Yes",
                  "forms: an appearance that \(name) is left, the next box is still repaired (\(out.map { "\($0.state ?? "-") \($0.names)" }))")
        }

        // a thousand copies of a dictionary with a long key count with their keys
        let key = String(repeating: "k", count: 100_000)
        let box = "<</Type/Annot/Subtype/Widget/F 4/P 3 0 R/FT/Btn/T(a)/Rect[20 20 36 36]/V/Off/AS/Off/AP<</N<</Yes 5 0 R/Off 6 0 R>>>>>>"
        let form = "<</Type/XObject/Subtype/Form/BBox[0 0 16 16]/Resources 7 0 R/Length 0>>stream\n\nendstream"
        let data = handmade(annots: "4 0 R", fields: "4 0 R",
                            [box, form, dotForm] + (7..<17).map { "<</A \($0 + 1) 0 R/B \($0 + 1) 0 R>>" } + ["<</\(key) 1>>"])
        let file = PDFFile(document: PDFDocument(data: data) ?? PDFDocument())
        file.pdf.page(at: 0)?.annotations.first?.buttonWidgetState = .onState
        let size = (try? file.saveData())?.count ?? 0
        check(size > 0 && size < 2_000_000, "forms: long dictionary keys are bounded (\(data.count) bytes in, \(size) out)")
    }
}
