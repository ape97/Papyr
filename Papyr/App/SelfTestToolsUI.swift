import AppKit
import PDFKit

/// Page tools UI logic: tile descriptors, page scopes, the size offer after inserting pages (chip), form -> engine
/// options and the apply runner (same result as the engine, one undo step).
@MainActor
enum SelfTestToolsUI {
    typealias Check = (Bool, String) -> Void
    static let a4 = PageTools.Paper.a4.size, letter = PageTools.Paper.letter.size, a5 = PageTools.Paper.a5.size

    static func doc(_ sizes: [CGSize]) -> PDFDocument {
        SelfTestTools.make(sizes.map { s in (s, { ctx, size in
            ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1))
            ctx.fill(CGRect(x: 40, y: 40, width: size.width - 80, height: 60))
        }) })
    }

    static func sizes(_ d: PDFDocument) -> [CGSize] { PageTools.pages(of: d).map { PageGeometry.displaySize($0) } }
    static func same(_ a: [CGSize], _ b: [CGSize]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { PageTools.same($0, $1) } }
    static func mm(_ w: CGFloat, _ h: CGFloat) -> CGSize { PageTools.Paper.mm(w, h) }

    static func run(_ check: Check) async {
        descriptors(check)
        scopes(check)
        offers(check)
        forms(check)
        await runner(check)
        await large(check)
        await chip(check)
    }

    static func descriptors(_ check: Check) {
        let tools = PageToolInfo.all.map(\.tool)
        check(tools.count == PageTool.allCases.count && Set(tools) == Set(PageTool.allCases), "tools UI: one tile per tool (\(tools.count))")
        check(PageToolInfo.Group.allCases.allSatisfy { g in PageToolInfo.all.contains { $0.group == g } }, "tools UI: every group has tiles")
        check(PageToolInfo.all.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty && $0.detail.count <= 48 && NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil },
              "tools UI: titles, one-line descriptions and symbols present")
        check(PageToolInfo.all.filter { !$0.edits }.map(\.tool) == [.split, .extractImages], "tools UI: only split and extract write files")
        check(PageToolInfo.blocker(PDFFile(document: PDFDocument())) != nil && PageToolInfo.blocker(PDFFile(document: doc([a4]))) == nil,
              "tools UI: empty document blocks the tools")
    }

    static func scopes(_ check: Check) {
        check(PageScope.parseRange("1-3, 5, 7-", count: 8) == [0, 1, 2, 4, 6, 7], "scope: range 1-3, 5, 7-")
        check(PageScope.parseRange("-2;4–4", count: 8) == [0, 1, 3], "scope: open start, semicolon and en dash")
        check(["0", "9", "3-2", "a", "", " , ", "1-2-3"].allSatisfy { PageScope.parseRange($0, count: 8) == nil }, "scope: bad ranges refused")
        let all = try? PageScope.all.pages(range: "", current: 3, selected: [1], count: 8)
        check(all == .some(nil), "scope: all pages = nil")
        check((try? PageScope.current.pages(range: "", current: 3, selected: [1], count: 8)) == [3], "scope: this page")
        check((try? PageScope.selected.pages(range: "", current: 2, selected: [], count: 8)) == [2], "scope: no selection falls back to this page")
        check((try? PageScope.selected.pages(range: "", current: 2, selected: [5, 1], count: 8)) == [1, 5], "scope: selected pages sorted")
        var threw = false
        do { _ = try PageScope.range.pages(range: "12", current: 0, selected: [], count: 8) } catch { threw = !error.localizedDescription.isEmpty }
        check(threw, "scope: out-of-range page gives a plain message")
    }

    static func offers(_ check: Check) {
        func offer(_ base: [CGSize], _ add: [CGSize]) -> SizeMatch.Suggestion? {
            let d = doc(base + add)
            return SizeMatch.afterInsert(d, inserted: Array(PageTools.pages(of: d).suffix(add.count)))
        }
        let o = offer([a4, a4, a4], [letter])
        check(o?.label == "A4" && o?.pages.count == 1 && o?.images == false, "size offer: Letter into A4 -> match to A4")
        check(offer([a4, a4], [CGSize(width: a4.height, height: a4.width)]) == nil, "size offer: A4 landscape counts as A4")
        check(offer([a4, a4], [mm(210.6, 297.6)]) == nil, "size offer: within 1 mm no offer")
        check(offer([a4, a4], [mm(212.5, 297)]) != nil, "size offer: 2.5 mm off -> offer")
        check(offer([a4, letter, letter], [a4, a4])?.label == "Letter", "size offer: majority of the other pages wins")
        check(offer([mm(200, 200), mm(200, 200)], [a4])?.label == "200 × 200 mm", "size offer: custom majority size")
        check(offer([], [letter, a4]) == nil, "size offer: nothing to compare with -> none")
        let img = doc([CGSize(width: 400, height: 300), a4])
        let io = SizeMatch.forImages(img)
        check(io?.images == true && io?.pages.count == 2 && io?.label == SizeMatch.defaultPaper.name, "size offer: picture pages fit on the default paper")
        check(SizeMatch.forImages(doc([a4, letter])) == nil, "size offer: pictures already on paper sizes -> none")
        if let io {
            let opts = SizeMatch.options(io, in: img, paper: .a5)
            check(opts.onlyDiffering && opts.pages == nil && abs(opts.margin - 10 * PageTools.mm) < 0.01 && opts.target == .paper(.a5),
                  "size offer: picture options (margin, chosen paper, only differing)")
        }
    }

    static func forms(_ check: Check) {
        let d = doc([letter, letter, a4])
        var f = PageSizeForm(suggested: PageTools.suggestTarget(for: d))
        check(f.paper == "Letter" && f.target == .paper(.letter), "page size form: preselects the suggested paper")
        f.paper = PageSizeForm.custom; f.width = 8; f.height = 10; f.inches = true; f.margin = 10
        let o = f.options(pages: [1])
        check(o.target == .size(CGSize(width: 576, height: 720)) && abs(o.margin - 10 * PageTools.mm) < 0.01 && o.pages == [1],
              "page size form: custom inches and margin in mm")
        let p = try? PageSizeForm.preview(doc([a4, letter, a5, a4]), list: [0, 1, 2, 3], PageSizeForm().options(pages: nil))
        check(p?.affected == 2 && p?.images.count == 2, "page size form: counts differing pages, before/after preview")
        let none = try? PageSizeForm.preview(doc([a4, a4]), list: [0, 1], PageSizeForm().options(pages: nil))
        check(none?.affected == 0 && none?.images.count == 1, "page size form: nothing to change shows the page only")
        var s = StampForm(); s.header = "Report {date}"
        check(s.options(pages: nil).entries.count == 2, "stamp form: numbers and header")
        s.numbers = false
        check(s.options(pages: nil).entries.map(\.position) == [.topCenter], "stamp form: header only")
        check(NUpForm(perSheet: 2, paper: "Letter").options(pages: [0, 1]).sheet == letter, "n-up form: paper")
    }

    static func runner(_ check: Check) async {
        let src = doc([a4, letter, a5, a4])
        let expected = sizes((try? PageTools.resize(src, PageSizeForm().options(pages: nil))) ?? PDFDocument())
        let file = PDFFile(document: doc([a4, letter, a5, a4]))
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        um.beginUndoGrouping()
        let n = (try? await PageToolRunner.run(file, name: "Resize Pages") { try PageTools.resizePlan($0, PageSizeForm().options(pages: nil)) }) ?? -1
        um.endUndoGrouping()
        check(n == 2 && same(sizes(file.pdf), expected) && sizes(file.pdf).allSatisfy { PageTools.same($0, a4) },
              "runner: page size result equals the engine (\(n) pages)")
        um.undo()
        check(same(sizes(file.pdf), [a4, letter, a5, a4]) && !um.canUndo, "runner: one undo step restores the sizes")
        var nothing = false
        do { _ = try await PageToolRunner.run(file, name: "x") { _ in PageTools.Plan(order: [], moves: [], changed: 0) } }
        catch { nothing = (error as? PageTools.Failure) == .nothingToDo }
        check(nothing && !um.canUndo, "runner: nothing to change -> message, no undo step")
    }

    /// Big documents: no rendered preview, planning only for the first page, all within 1 s.
    static func large(_ check: Check) async {
        let big = doc(Array(repeating: a4, count: 400))
        let ws = Workspace(file: PDFFile(document: big))
        let st = ToolSheetState()
        let t0 = Date()
        let list = st.list(ws)
        var rendered = false
        await st.preview { rendered = true; return ([], nil) }
        var one = PageTools.HalveOptions(cut: .vertical, reverse: false); one.pages = [0]
        let halved = try? PageTools.halvePlan(big, one)
        let p = try? PageSizeForm.preview(big, list: list, PageSizeForm().options(pages: nil), render: false)
        check(list.count == 400 && st.previewSkipped && !rendered && st.caption == "Preview skipped for large documents",
              "large doc: preview skipped with a note, no rendering")
        check(halved?.changed == 2 && p != nil && p?.images.isEmpty == true && Date().timeIntervalSince(t0) < 1,
              "large doc (400 pages): sheet state + plan for the first page in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        let small = ToolSheetState()
        _ = small.list(Workspace(file: PDFFile(document: doc(Array(repeating: a4, count: 300)))))
        check(!small.previewSkipped, "large doc: 300 pages still preview")
    }

    static func chip(_ check: Check) async {
        let file = PDFFile(document: doc([a4, a4, a4]))
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let ws = Workspace(file: file)
        let other = doc([letter])
        um.beginUndoGrouping(); file.insertPages(of: other, after: 0); um.endUndoGrouping()
        for _ in 0..<20 where ws.sizeHint == nil { try? await Task.sleep(for: .milliseconds(10)) }
        check(ws.sizeHint?.label == "A4" && ws.sizeHint?.pages.count == 1, "chip: shown after inserting a Letter page")
        um.beginUndoGrouping()
        ws.matchSizes()
        for _ in 0..<200 where ws.toolRunning || ws.sizeHint != nil { try? await Task.sleep(for: .milliseconds(10)) }
        um.endUndoGrouping()
        check(ws.sizeHint == nil && sizes(file.pdf).allSatisfy { PageTools.same($0, a4) } && file.pdf.pageCount == 4, "chip: Match resizes the page")
        um.undo()
        check(file.pdf.pageCount == 4 && PageTools.same(sizes(file.pdf)[1], letter), "chip: one undo step, the insert stays")
        um.undo()
        check(file.pdf.pageCount == 3, "chip: next undo removes the insert")
        um.beginUndoGrouping(); file.duplicate([file.pdf.page(at: 0)!]); um.endUndoGrouping()
        try? await Task.sleep(for: .milliseconds(30))
        check(ws.sizeHint == nil, "chip: not shown for duplicates or same-size pages")
    }
}
