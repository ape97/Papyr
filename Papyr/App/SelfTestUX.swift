import AppKit
import PDFKit

/// Checks for everyday features: reduced copies, filled shapes, form fields, outline, navigation, undo state.
@MainActor
enum SelfTestUX {
    /// A page that holds a photo-like (noisy gradient) JPEG-backed image: large on disk, much smaller when downsampled.
    static func makePhotoPDF() -> PDFDocument? {
        let w = 2400, h = 1800
        guard let bmp = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let px = bmp.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var rng = SystemRandomNumberGenerator()
        for y in 0..<h {
            for x in 0..<w {
                let o = y * bmp.bytesPerRow + x * 4
                px[o] = UInt8(x * 200 / w) &+ UInt8.random(in: 0...50, using: &rng)
                px[o + 1] = UInt8(y * 200 / h) &+ UInt8.random(in: 0...50, using: &rng)
                px[o + 2] = UInt8((x + y) * 100 / (w + h)) &+ UInt8.random(in: 0...50, using: &rng)
                px[o + 3] = 255
            }
        }
        guard let raw = bmp.makeImage() else { return nil }
        let jpeg = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, raw, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest),
              let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let out = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: CGRect(x: 40, y: 200, width: 515, height: 386))
        ctx.endPDFPage(); ctx.closePDF()
        return PDFDocument(data: out as Data)
    }

    static func run(_ check: (Bool, String) -> Void) {
        // Reduced copy gets smaller
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-ux-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        if let photo = makePhotoPDF() {
            let outcome = Compression.writeReducedCopy(of: photo, to: dir.appendingPathComponent("small.pdf"))
            check(outcome != nil && outcome!.after < outcome!.before * 7 / 10,
                  "reduced copy is smaller (\(outcome.map { "\(Compression.describe($0.before)) -> \(Compression.describe($0.after))" } ?? "failed"))")
            if let o = outcome, o.after < o.before { check(PDFDocument(url: dir.appendingPathComponent("small.pdf"))?.pageCount == 1, "reduced copy opens") }
        } else { check(false, "photo fixture") }

        // Filled shape survives save/reload and renders its fill
        let fillDoc = SelfTest.makeSamplePDF()
        let fp = fillDoc.page(at: 0)!
        fp.addAnnotation(Annotate.shape(.rectangle, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 400, y: 380), color: .blue, width: 2, fill: .red))
        let fback = SelfTest.roundTrip(fillDoc).page(at: 0)!
        let c = SelfTest.pixel(fback, at: CGPoint(x: 350, y: 340))
        check(c.redComponent > 0.8 && c.blueComponent < 0.3, "filled rectangle renders its fill at the centre")

        // Form field value survives save/reload
        let formDoc = SelfTest.makeSamplePDF()
        let field = PDFAnnotation(bounds: CGRect(x: 100, y: 300, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        field.widgetStringValue = "Alice Example"
        formDoc.page(at: 0)!.addAnnotation(field)
        let formBack = SelfTest.roundTrip(formDoc).page(at: 0)!
        let widget = formBack.annotations.first { $0.type == "Widget" }
        check(widget?.widgetStringValue == "Alice Example", "filled form field keeps its value (\(widget?.widgetStringValue ?? "none"))")
        let wsForm = Workspace(file: PDFFile(document: roundTripDoc(formDoc)))
        check(wsForm.hasForm, "document with form fields is detected")
        check(!Workspace(file: PDFFile(document: SelfTest.makeSamplePDF())).hasForm, "plain document has no form hint")

        // Outline tree
        let outDoc = Importer.blankDocument()
        outDoc.insert(Importer.blankPage(size: CGSize(width: 200, height: 200)), at: 1)
        let root = PDFOutline()
        let chapter = PDFOutline(); chapter.label = "Chapter"; chapter.destination = PDFDestination(page: outDoc.page(at: 0)!, at: .zero)
        let section = PDFOutline(); section.label = "Section"; section.destination = PDFDestination(page: outDoc.page(at: 1)!, at: .zero)
        chapter.insertChild(section, at: 0); root.insertChild(chapter, at: 0)
        outDoc.outlineRoot = root
        check(OutlineNode.tree(of: outDoc.outlineRoot).count == 1, "outline tree (in memory, nested \(outDoc.outlineRoot?.child(at: 0)?.numberOfChildren ?? -1))")
        let reloaded = SelfTest.roundTrip(outDoc)   // keep alive: outlines read lazily from it
        let tree = OutlineNode.tree(of: reloaded.outlineRoot)
        check(tree.count == 1 && tree[0].title == "Chapter" && tree[0].children?.first?.title == "Section", "outline tree is read with nesting (\(tree.map { "\($0.title):\($0.children?.count ?? 0)" }))")

        // Navigation, undo state, snapshots
        let file = PDFFile(document: outDoc)
        let ws = Workspace(file: file)
        ws.goTo(pageNumber: 99)
        check(ws.currentPage == 1, "go to page clamps to the last page")
        check(!ws.canUndo, "nothing to undo in a fresh document")
        file.history.groupsByEvent = false
        file.history.beginUndoGrouping(); file.insertBlank(after: 0); file.history.endUndoGrouping()
        check(ws.canUndo && !ws.canRedo, "undo becomes available after an edit")
        let snap = Snapshot.copy(of: file)
        check(snap?.pageCount == file.pdf.pageCount && snap !== file.pdf, "snapshot copies pending edits, not the document")
        check(plural(1, "page") == "1 page" && plural(3, "match", "matches") == "3 matches", "plural wording")

        // Library filter
        let home = NSHomeDirectory()
        check(!PDFLibrary.isRelevant(home + "/Library/Mail/x.pdf", includeSystem: false), "library hides the real ~/Library")
        check(PDFLibrary.isRelevant(home + "/Documents/Library/x.pdf", includeSystem: false), "library keeps folders merely named Library")
        check(PDFLibrary.isRelevant(home + "/Documents/build/x.pdf", includeSystem: false), "library keeps folders named build")
        check(!PDFLibrary.isRelevant(home + "/p/node_modules/x.pdf", includeSystem: false), "library hides node_modules")

        // Draft with unreadable content is kept
        let draftDir = dir.appendingPathComponent("draft")
        try? FileManager.default.createDirectory(at: draftDir, withIntermediateDirectories: true)
        let draft = ComposerDraft(folder: draftDir)
        try? Data([0xFF, 0xFE, 0x00, 0x01]).write(to: draft.file)
        check(draft.load() == nil && FileManager.default.fileExists(atPath: draftDir.appendingPathComponent("draft.corrupt.rtf").path), "unreadable draft is kept as draft.corrupt.rtf")
    }

    private static func roundTripDoc(_ d: PDFDocument) -> PDFDocument { SelfTest.roundTrip(d) }
}
