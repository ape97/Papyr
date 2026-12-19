import AppKit
import PDFKit
import Darwin

/// Headless-ish measurements (`PAPYR_BENCH=all|launch`), printed as `bench: key value` and written to bench.json.
/// Uses generated files only; the Spotlight timing reports a count, never paths.
@MainActor
enum Bench {
    static var results: [(String, Double)] = []

    static func report(_ key: String, _ value: Double) {
        results.append((key, value))
        print(String(format: "bench: %@ %.1f", key, value))
    }

    static func ms(_ t: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - t
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    /// Physical footprint in MB (what Activity Monitor shows as Memory).
    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Milliseconds since this process was started (kernel start time).
    static func sinceProcessStart() -> Double {
        var kp = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &kp, &size, nil, 0)
        let st = kp.kp_proc.p_un.__p_starttime
        let start = Double(st.tv_sec) + Double(st.tv_usec) / 1e6
        return (Date().timeIntervalSince1970 - start) * 1000
    }

    static func run() async throws {
        let mode = Demo.env["PAPYR_BENCH"] ?? "all"
        // First window on screen (the Welcome window appears at launch).
        _ = try await DemoScenes.wait("welcome") { DemoScenes.welcome?.isVisible == true ? true : nil }
        DemoScenes.welcome?.displayIfNeeded()
        report("launch_ms", sinceProcessStart())
        if mode == "launch" { try write(); return }
        DemoScenes.welcome?.orderOut(nil)
        report("rss_launch_mb", footprint())

        // 1500-page document
        let url = Demo.docsFolder.appendingPathComponent("Big Sample 1500.pdf")
        if !FileManager.default.fileExists(atPath: url.path) { try DemoDocs.big(pages: 1500).write(to: url) }
        Demo.docs["big"] = url
        var t = ContinuousClock.now
        let (w, ws) = try await DemoScenes.openDoc("big")
        w.displayIfNeeded()
        report("open_1500_ms", ms(t) - 400)   // openDoc settles 400 ms after the window appears
        await DemoRecorder.settle(1)
        report("rss_open_mb", footprint())

        // Scroll the whole document in steps, forcing a display each time.
        guard let canvas = ws.canvas, let doc = canvas.documentView, let sv = doc.enclosingScrollView else { throw DemoScenes.Timeout(what: "canvas") }
        canvas.autoScales = true
        await DemoRecorder.settle(0.3)
        let clip = sv.contentView, total = doc.bounds.height - clip.bounds.height
        let steps = 600
        var times: [Double] = []
        for i in 1...steps {
            let s = ContinuousClock.now
            clip.scroll(to: CGPoint(x: clip.bounds.origin.x, y: doc.isFlipped ? total * CGFloat(i) / CGFloat(steps) : total * (1 - CGFloat(i) / CGFloat(steps))))
            sv.reflectScrolledClipView(clip)
            w.displayIfNeeded()
            times.append(ms(s))
            if i % 20 == 0 { await Task.yield() }
        }
        times.sort()
        report("scroll_frame_median_ms", times[times.count / 2])
        report("scroll_frame_p95_ms", times[times.count * 95 / 100])
        await DemoRecorder.settle(1)
        report("rss_scrolled_mb", footprint())

        times = []
        for z in [0.5, 0.8, 1.2, 2.0, 3.0, 1.0, 0.7, 1.5] {
            let s = ContinuousClock.now
            canvas.scaleFactor = z
            w.displayIfNeeded()
            times.append(ms(s))
        }
        times.sort()
        report("zoom_step_median_ms", times[times.count / 2])
        report("zoom_step_max_ms", times.last ?? 0)

        // Page operations (until the window has redrawn: sidebar and canvas included).
        let f = ws.file
        func timed(_ key: String, _ op: () -> Void) async {
            let s = ContinuousClock.now
            op()
            w.displayIfNeeded()
            await Task.yield()
            w.displayIfNeeded()
            report(key, ms(s))
            await DemoRecorder.settle(0.3)
        }
        await timed("move_page_ms") { f.move([f.pdf.page(at: 1400)!], to: 0) }
        await timed("rotate_page_ms") { f.rotate([f.pdf.page(at: 10)!], by: 90) }
        await timed("rotate_100_pages_ms") { f.rotate((0..<100).compactMap { f.pdf.page(at: $0) }, by: 90) }
        await timed("delete_page_ms") { f.delete([f.pdf.page(at: 700)!]) }
        await timed("insert_blank_ms") { f.insertBlank(after: 50) }
        await timed("undo_ms") { f.history.undo() }

        // Save (raw PDFKit serialisation first, for comparison)
        t = ContinuousClock.now
        _ = f.pdf.dataRepresentation()
        report("pdfkit_serialize_1500_ms", ms(t))
        t = ContinuousClock.now
        let data = try f.saveData()
        let out = Demo.docsFolder.appendingPathComponent("Big Sample saved.pdf")
        try data.write(to: out)
        report("save_1500_ms", ms(t))
        report("save_1500_size_mb", Double(data.count) / 1_048_576)

        f.markSaved(); ws.dirty = false
        w.close()
        await DemoRecorder.settle(2)
        report("rss_closed_mb", footprint())

        // OCR throughput on image-only pages
        let scan = PDFDocument(data: DemoDocs.scan())!
        for _ in 0..<7 { scan.insert(scan.page(at: 0)!.copy() as! PDFPage, at: scan.pageCount) }
        let ocrFile = PDFFile(document: scan)
        var pageTimes: [Double] = []
        for i in 0..<scan.pageCount {
            guard let page = scan.page(at: i) else { continue }
            t = ContinuousClock.now
            _ = await ocrFile.recognizeText(in: [page], force: true)
            pageTimes.append(ms(t))
        }
        report("ocr_first_page_ms", pageTimes.first ?? 0)
        let rest = pageTimes.dropFirst()
        report("ocr_pages_per_s", Double(rest.count) / max(rest.reduce(0, +) / 1000, 0.001))

        // Spotlight: time to the first gathered results of all PDFs (count only).
        let q = NSMetadataQuery()
        q.predicate = NSPredicate(format: "kMDItemContentType == 'com.adobe.pdf'")
        q.searchScopes = [NSMetadataQueryLocalComputerScope]
        t = ContinuousClock.now
        var firstMs: Double?
        q.start()
        let end = Date().addingTimeInterval(30)
        while q.isGathering && Date() < end {
            if firstMs == nil, q.resultCount > 0 { firstMs = ms(t) }
            await DemoRecorder.settle(0.01)
        }
        report("library_first_results_ms", firstMs ?? ms(t))
        report("library_gathered_ms", ms(t))
        report("library_count", Double(q.resultCount))
        q.stop()
        try write()
    }

    static func write() throws {
        let dict = Dictionary(results, uniquingKeysWith: { _, b in b })
        let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: Demo.out, withIntermediateDirectories: true)
        try data.write(to: Demo.out.appendingPathComponent("bench-\(Demo.env["PAPYR_BENCH"] ?? "all").json"))
    }
}
