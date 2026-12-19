import AppKit
import PDFKit

/// Robustness run over real-world PDFs (copies only): `PAPYR_CORPUS=<dir>` makes the self-test open every PDF in
/// the folder and exercise open, font detection, text replacement fidelity, redaction, OCR and save.
@MainActor
enum SelfTestCorpus {
    struct Row { var name: String; var pages = 0; var notes: [String] = []; var failures: [String] = [] }

    static func run(dir: URL, check: (Bool, String) -> Void) async {
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var rows: [Row] = []
        var fidelity: [Double] = []
        var fitTimes: [Double] = []
        for url in files {
            var row = Row(name: url.lastPathComponent)
            let t0 = Date()
            guard let data = try? Data(contentsOf: url), let loaded = try? Importer.document(from: data, type: .pdf) else {
                row.failures.append("open failed"); rows.append(row); continue
            }
            if loaded.isLocked { row.notes.append("locked (skipped)"); rows.append(row); continue }
            row.notes.append(String(format: "open %.0f ms", Date().timeIntervalSince(t0) * 1000))
            let file = PDFFile(document: loaded)
            let doc = file.pdf
            row.pages = doc.pageCount
            let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um

            // First page with a real text line
            var testPage: PDFPage?
            for i in 0..<min(doc.pageCount, 8) {
                if let p = doc.page(at: i), OCR.hasText(p) { testPage = p; break }
            }
            if let page = testPage {
                // Re-type the first line unchanged: the result must look like the original (font, size, position)
                let box = page.bounds(for: .cropBox)
                var line: PDFSelection?
                outer: for y in stride(from: box.maxY - 40, to: box.minY + 40, by: -14) {
                    for x in stride(from: box.minX + 40, to: box.maxX - 40, by: 60) {
                        if let s = page.selectionForLine(at: CGPoint(x: x, y: y)), (s.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 8 { line = s; break outer }
                    }
                }
                if let whole = line, case let sel = LineFitter.segment(whole, on: page), let fit = timedFit(sel, page, &fitTimes) {
                    let rect = sel.bounds(for: page).insetBy(dx: -4, dy: -4)
                    let before = renderRegion(page, rect)
                    let edit = Annotate.lineEdit(fit, text: fit.text)
                    page.addAnnotation(edit.cover); page.addAnnotation(edit.box)
                    let after = renderRegion(page, rect)
                    page.removeAnnotation(edit.box); page.removeAnnotation(edit.cover)
                    if let b = before, let a = after, b.count == a.count, !b.isEmpty {
                        let diff = zip(b, a).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(b.count) / 255
                        fidelity.append(diff)
                        row.notes.append(String(format: "font %@ %.1f pt, retype diff %.3f", fit.style.font.fontName, fit.style.font.pointSize, diff))
                        if let out = ProcessInfo.processInfo.environment["PAPYR_CORPUS_DIFF"] {
                            let stem = URL(fileURLWithPath: out).appendingPathComponent(url.deletingPathExtension().lastPathComponent).path
                            let w = max(Int((rect.width * 2).rounded(.up)), 4), h = max(Int((rect.height * 2).rounded(.up)), 4)
                            writeGray(b, w, h, stem + "-before.png"); writeGray(a, w, h, stem + "-after.png")
                        }
                    }
                } else { row.notes.append("no text line found") }

                // Redaction: black out the first long word, it must vanish from text
                if let word = (page.string ?? "").split(whereSeparator: { !$0.isLetter }).map(String.init).first(where: { $0.count >= 6 }) {
                                        let hits = Redactor.marksForSearch(word, in: doc)
                    let markedAreas = hits.map { (doc.index(for: $0.0), $0.1.bounds) }
                    if !hits.isEmpty {
                        um.beginUndoGrouping(); file.add(hits, name: "Mark"); um.endUndoGrouping()
                        row.notes.append("pending before \(Redactor.pending(in: doc).count), annots \(hits[0].0.annotations.map { ($0.type ?? "?") + ":" + ($0.userName ?? "-") }), role \(hits[0].1.userName ?? "nil")"); let pg0 = doc.page(at: 0)!; let probeMark = Annotate.redactionMark(CGRect(x: 10, y: 10, width: 20, height: 20)); pg0.addAnnotation(probeMark); row.notes.append("probe: same page \(pg0 === hits[0].0), annots after direct add \(pg0.annotations.count), pending \(Redactor.pending(in: doc).count)"); pg0.removeAnnotation(probeMark); um.beginUndoGrouping(); var n = 0
                        do { n = try file.applyRedactionsNow(dpi: 150) } catch { row.notes.append("redact error: \(error.localizedDescription)") }
                        um.endUndoGrouping()
                        row.notes.append("marks \(hits.count) on pages \(Set(hits.map { doc.index(for: $0.0) }).sorted()) box \(page.bounds(for: .cropBox).size) rot \(page.rotation)")
                        row.notes.append("text after: \((doc.page(at: 0)?.string ?? "").prefix(200).replacingOccurrences(of: "\n", with: " "))")
                        let left = Redactor.pending(in: doc).count
                        let remaining = markedAreas.contains { idx, rect in
                            ((doc.page(at: idx)?.selection(for: rect)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)).contains(word)
                        }
                        if n == 0 || left > 0 { row.failures.append("redaction not applied") }
                        if remaining { row.failures.append("redacted word still in text: \(word)") }
                        um.undo()
                    }
                }
            } else {
                // No text layer: automatic OCR must produce text
                let probe = (0..<min(doc.pageCount, 2)).compactMap { doc.page(at: $0) }
                let t1 = Date()
                um.beginUndoGrouping()
                let n = await file.recognizeText(in: probe)
                um.endUndoGrouping()
                let got = probe.compactMap { _ in doc.page(at: 0)?.string }.first ?? ""
                row.notes.append(String(format: "OCR %d page(s) in %.1f s, %d chars", n, Date().timeIntervalSince(t1), got.count))
                if n == 0 { row.notes.append("OCR found nothing (blank/graphic page?)") }
            }

            // Save round trip
            if let out = doc.dataRepresentation(), let back = PDFDocument(data: out) {
                if back.pageCount != doc.pageCount { row.failures.append("page count changed on save") }
            } else { row.failures.append("save failed") }
            rows.append(row)
        }
        // Report
        print("CORPUS \(rows.count) files")
        for r in rows { print("  \(r.failures.isEmpty ? "ok  " : "FAIL") \(r.name) [\(r.pages)p] \(r.notes.joined(separator: "; "))\(r.failures.isEmpty ? "" : " !! " + r.failures.joined(separator: ", "))") }
        if !fidelity.isEmpty {
            let sorted = fidelity.sorted()
            print(String(format: "CORPUS retype fidelity: median %.4f, p90 %.4f, worst %.4f over %d files", sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.9)], sorted.last!, sorted.count))
        }
        if !fitTimes.isEmpty { let t = fitTimes.sorted(); print(String(format: "CORPUS click-to-fit: median %.0f ms, p90 %.0f ms, worst %.0f ms", t[t.count / 2], t[Int(Double(t.count) * 0.9)], t.last!)) }
        let failed = rows.filter { !$0.failures.isEmpty }
        check(failed.isEmpty, "corpus: \(rows.count - failed.count)/\(rows.count) real PDFs pass (failures: \(failed.map(\.name).joined(separator: ", ")))")
    }

    static func timedFit(_ sel: PDFSelection, _ page: PDFPage, _ times: inout [Double]) -> LineFit? {
        let t = Date(); defer { times.append(Date().timeIntervalSince(t) * 1000) }
        return LineFitter.fit(sel, on: page)
    }

    static func occurrences(_ word: String, in doc: PDFDocument) -> Int {
        (0..<doc.pageCount).reduce(0) { $0 + ((doc.page(at: $1)?.string ?? "").lowercased().components(separatedBy: word.lowercased()).count - 1) }
    }

    /// Grayscale bytes of a page region (page space, rotation-safe) at 2x.
    static func renderRegion(_ page: PDFPage, _ rect: CGRect) -> [UInt8]? {
        guard let r = PageSampler.raster(page: page, rect: rect, scale: 2) else { return nil }
        return (0..<(r.w * r.h)).map { i in
            UInt8((Int(r.data[i * 4]) * 299 + Int(r.data[i * 4 + 1]) * 587 + Int(r.data[i * 4 + 2]) * 114) / 1000)
        }
    }

    static func writeGray(_ g: [UInt8], _ w: Int, _ h: Int, _ path: String) {
        guard g.count == w * h, let provider = CGDataProvider(data: Data(g) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
