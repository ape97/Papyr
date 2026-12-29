import Foundation
import PDFKit

/// PDFKit (macOS 27) writes a check box or radio button whose state was changed with one flat appearance stream
/// instead of the /N state dictionary, /V as a string (or not at all) and a stale /AS: after reopening, the tick or
/// the selection is gone. `data(_:in:)` repairs those widgets in PDFKit's output with an incremental update. The
/// state appearances are the loaded ones, copied by `remember(_:)` before PDFKit changes its CGPDF objects in place
/// (it does while serializing); where there are none, they come from copies of the annotations in a scratch
/// document, which PDFKit writes correctly (but without colours, hence the source first). Copied pages share the
/// source's CGPDF page, which still holds the loaded values (and, once serialized, PDFKit's flat appearances), so
/// pages are copied with `copy(_:)`, which hands on what was remembered. A widget is told apart by
/// field type, full field name and rectangle (other annotations may share the rectangle); when that does not settle
/// it, or the source appearance is too large or too deeply nested to copy, the box stays as PDFKit wrote it.
enum CheckboxRepair {
    private typealias Value = PDFEncryptor.Value
    private typealias Object = PDFEncryptor.Object
    private typealias Entries = [(key: [UInt8], value: PDFEncryptor.Value)]

    static func isToggle(_ a: PDFAnnotation) -> Bool {
        a.type == "Widget" && a.widgetFieldType == .button && a.widgetControlType != .pushButtonControl
    }

    private struct Button { let an: PDFAnnotation; var on: Bool; let widget: Int; let field: Int; var name: String { an.fieldName ?? "" } }
    private struct States { let name: [UInt8]; let on: Value; let off: Value }

    /// The check boxes and radio buttons of each page with their states.
    typealias Snapshot = [[(button: PDFAnnotation, state: PDFWidgetCellState)]]

    /// Take before serializing: PDFKit switches radio buttons of copied pages off in memory while it writes them.
    static func snapshot(_ doc: PDFDocument) -> Snapshot {
        guard mayHaveBoxes(doc) else { return [] }
        return oneValue((0..<doc.pageCount).map { i in (doc.page(at: i).map { toggles(on: $0) } ?? []).map { ($0, $0.buttonWidgetState) } })
    }

    /// A field has one value. Where forms merged into one document disagree about it, the form with a box ticked since
    /// then wins, else the first one, also with a box it left empty (as PDFKit writes it); the others follow.
    private static func oneValue(_ snapshot: Snapshot) -> Snapshot {
        func file(_ a: PDFAnnotation) -> ObjectIdentifier? { source(of: a).map { ObjectIdentifier($0) } }
        func export(_ a: PDFAnnotation) -> [UInt8] { original(of: a)?.name ?? pdfName(a.buttonWidgetStateString) }
        let all = snapshot.joined().map { (a: $0.button, state: $0.state, field: $0.button.fieldName ?? "", file: file($0.button)) }
        guard let one = all.first?.file, all.contains(where: { $0.file != one }) else { return snapshot }
        var winner: [String: ObjectIdentifier?] = [:], on: [String: Set<[UInt8]>] = [:]
        for b in all where winner[b.field] == nil && b.state == .onState && !cameTicked(b.a) { winner[b.field] = .some(b.file) }
        for b in all where winner[b.field] == nil { winner[b.field] = .some(b.file) }
        for b in all where b.state == .onState && winner[b.field] == .some(b.file) { on[b.field, default: []].insert(export(b.a)) }
        return snapshot.map { list in
            list.map { button, state in
                let field = button.fieldName ?? ""
                if winner[field] == .some(file(button)) { return (button, state) }
                return (button, on[field]?.contains(export(button)) == true ? .onState : .offState)
            }
        }
    }

    /// Set once a box was copied: from then on any document may hold boxes that its file did not have.
    nonisolated(unsafe) private static var carried = false

    /// False when there is nothing to look after: the document's file lists no box and none was copied anywhere.
    /// Read through CGPDF, because creating PDFKit's pages alone takes longer than writing a long document; the page
    /// tree is walked here, as CGPDF's lookup by page number slows down with the square of the page count.
    private static func mayHaveBoxes(_ doc: PDFDocument) -> Bool {
        var pages: CGPDFDictionaryRef?
        guard !carried, let file = doc.documentRef, file.isUnlocked, let catalog = file.catalog,
              CGPDFDictionaryGetDictionary(catalog, "Pages", &pages), let pages else { return true }
        var left = 4 * file.numberOfPages + 1000             // a tree that loops or nests deeply: look at the pages
        func holds(_ node: CGPDFDictionaryRef, _ depth: Int) -> Bool {
            left -= 1
            if left < 0 || depth > 64 { return true }
            var kids: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(node, "Kids", &kids), let kids else { return fileToggles(node)?.isEmpty == false }
            return (0..<CGPDFArrayGetCount(kids)).contains { i in
                var kid: CGPDFDictionaryRef?
                return CGPDFArrayGetDictionary(kids, i, &kid) && kid.map { holds($0, depth + 1) } == true
            }
        }
        return holds(pages, 0)
    }

    /// The check boxes and radio buttons of a page. Asking PDFKit for the annotations creates them all, which takes
    /// seconds on documents full of links: a page whose file entry lists annotations, none of them such a box, is
    /// not asked. (Pages built or rebuilt in memory list none and are asked: they may have been given boxes.)
    private static func toggles(on page: PDFPage) -> [PDFAnnotation] {
        fileToggles(page.pageRef?.dictionary)?.isEmpty == true ? [] : page.annotations.filter(isToggle)
    }

    /// The box widgets the page's file entry lists; nil when it lists no annotations at all.
    private static func fileToggles(_ page: CGPDFDictionaryRef?) -> [(name: String, box: CGRect, widget: CGPDFDictionaryRef)]? {
        var annots: CGPDFArrayRef?
        guard let dict = page, CGPDFDictionaryGetArray(dict, "Annots", &annots), let annots,
              CGPDFArrayGetCount(annots) > 0 else { return nil }
        return (0..<CGPDFArrayGetCount(annots)).compactMap { k in
            var w: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, k, &w), let w, let name = toggleName(w), let box = rect(w) else { return nil }
            return (name, box, w)
        }
    }

    // MARK: Copies

    /// A copy of `page` whose boxes keep the current state and what was loaded for them.
    static func copy(_ page: PDFPage) -> PDFPage? {
        remember(page, Pool())                              // before anything serializes the copy
        guard let copy = page.copy() as? PDFPage else { return nil }
        let old = toggles(on: page), new = toggles(on: copy)
        guard old.count == new.count else { return copy }
        zip(old, new).forEach { carry($0, to: $1) }
        restore([zip(old, new).map { ($1, $0.buttonWidgetState) }])
        settleRadios(zip(old, new).map { ($0, $1) })
        return copy
    }

    /// Once a copy is in a document, PDFKit reads the loaded state again for every radio button that was not set
    /// itself, also when it already shows the right one: in a group whose choice changed, all are set.
    /// Setting one also switches the group in the document the page was copied from, on all its pages: put back after.
    private static func settleRadios(_ pairs: [(old: PDFAnnotation, new: PDFAnnotation)]) {
        let radios = pairs.filter { $0.old.widgetControlType == .radioButtonControl }
        let changed = Set(radios.filter { ($0.old.buttonWidgetState == .onState) != (original(of: $0.old)?.ticked == true) }
            .map { $0.old.fieldName ?? "" })
        guard !changed.isEmpty else { return }
        let states = radios.filter { changed.contains($0.old.fieldName ?? "") }.map { ($0.new, $0.old.buttonWidgetState) }
        let source = radios.first?.old.page?.document
        let before = (0..<(source?.pageCount ?? 0)).map { i in
            (source?.page(at: i).map { toggles(on: $0) } ?? []).filter { changed.contains($0.fieldName ?? "") }.map { ($0, $0.buttonWidgetState) }
        }
        for on in [false, true] {
            for (a, state) in states where (state == .onState) == on { a.buttonWidgetState = state }
        }
        restore(before)
    }

    /// `copy`, made from the annotation `a`, stands for the same loaded box.
    static func carry(_ a: PDFAnnotation, to copy: PDFAnnotation) {
        guard let found = original(of: a) else { return }
        carried = true
        objc_setAssociatedObject(copy, &originalKey, found, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let came = objc_getAssociatedObject(a, &cameKey) as? Bool ?? (a.buttonWidgetState == .onState)
        objc_setAssociatedObject(copy, &cameKey, came, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(copy, &sourceKey, source(of: a), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Stands for the document a box comes from: the one its page was first copied from, else the one it is in. A
    /// mark of its own, because a page does not keep its document alive.
    private static func source(of a: PDFAnnotation) -> NSObject? {
        if let handed = objc_getAssociatedObject(a, &sourceKey) as? NSObject { return handed }
        guard let doc = a.page?.document else { return nil }
        if let mark = objc_getAssociatedObject(doc, &sourceKey) as? NSObject { return mark }
        let mark = NSObject()
        objc_setAssociatedObject(doc, &sourceKey, mark, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return mark
    }

    /// Whether the box was ticked when its page came into this document (or when the file was opened).
    private static func cameTicked(_ a: PDFAnnotation) -> Bool {
        objc_getAssociatedObject(a, &cameKey) as? Bool ?? (original(of: a)?.ticked == true)
    }

    /// Puts back what serializing switched; the off ones first, so a radio group ends with its choice.
    static func restore(_ snapshot: Snapshot) {
        for on in [false, true] {
            for (a, state) in snapshot.joined() where (state == .onState) == on && a.buttonWidgetState != state {
                a.buttonWidgetState = state
            }
        }
    }

    /// `data` is what PDFKit wrote for `doc`, `snapshot` its states from before; returned unchanged when nothing in it
    /// needs repair (or it is encrypted).
    static func data(_ data: Data, in doc: PDFDocument, _ snapshot: Snapshot) -> Data {
        guard data.range(of: Data("/Btn".utf8)) != nil else { return data }
        guard snapshot.contains(where: { !$0.isEmpty }), let file = parse(data), file.trailer.value(for: "Encrypt") == nil,
              let root = file.trailer.value(for: "Root") else { return data }
        func resolve(_ v: Value?) -> Value? {
            if case .ref(let n, _)? = v { return file.objects[n]?.value }
            return v
        }
        // page dictionaries in order
        var pages: [Value] = [], seen = Set<Int>()
        func walk(_ v: Value) {
            if case .ref(let n, _) = v, !seen.insert(n).inserted { return }
            guard let node = resolve(v) else { return }
            if case .array(let kids)? = resolve(node.value(for: "Kids")) { kids.forEach(walk) } else { pages.append(node) }
        }
        if let top = resolve(root)?.value(for: "Pages") { walk(top) }
        guard pages.count == snapshot.count else { return data }

        var buttons: [Button] = [], used = Set<Int>(), unsure = Set<String>()
        for (i, list) in snapshot.enumerated() where !list.isEmpty {
            var widgets: [(name: String, box: CGRect, widget: Int)] = []
            if case .array(let refs)? = resolve(pages[i].value(for: "Annots")) {
                for case .ref(let n, _) in refs where !used.contains(n) {
                    guard let w = file.objects[n]?.value, let name = toggleName(w, resolve),
                          let box = rect(w.value(for: "Rect"), resolve) else { continue }
                    widgets.append((name, box, n))
                }
            }
            let matched = pair(list.map(\.button), widgets)
            unsure.formUnion(matched.unsure)
            for (k, n) in matched.pairs {
                var field = n
                if let w = file.objects[n]?.value, w.value(for: "T") == nil, case .ref(let p, _)? = w.value(for: "Parent"),
                   file.objects[p] != nil { field = p }
                used.insert(n)
                buttons.append(Button(an: list[k].button, on: list[k].state == .onState, widget: n, field: field))
            }
        }
        // PDFKit reports all radio buttons of one export value as on once one of them is (without RadiosInUnison
        // only one shows): where the loaded one still is among them, it alone counts
        func export(_ b: Button) -> [UInt8]? {
            guard b.on, b.an.widgetControlType == .radioButtonControl, let name = original(of: b.an)?.name else { return nil }
            return Array(b.name.utf8) + [0] + name
        }
        let loaded = Set(buttons.filter { original(of: $0.an)?.ticked == true }.compactMap(export))
        for i in buttons.indices where original(of: buttons[i].an)?.ticked != true {
            if let value = export(buttons[i]), loaded.contains(value) { buttons[i].on = false }
        }
        // a field with one box that cannot be told or copied stays as a whole: its value depends on all of them
        for list in snapshot {
            for (a, _) in list where original(of: a)?.skip == true { unsure.insert(a.fieldName ?? "") }
        }
        buttons.removeAll { unsure.contains($0.name) }

        func appearances(_ n: Int) -> Value? { resolve(file.objects[n]?.value.value(for: "AP")) }
        func hasStates(_ n: Int) -> Bool {
            let normal = appearances(n)?.value(for: "N")
            if case .ref(let s, _)? = normal, file.objects[s]?.stream != nil { return false }
            if case .dict? = resolve(normal) { return true }
            return false
        }
        func isString(_ n: Int) -> Bool { if case .str? = resolve(file.objects[n]?.value.value(for: "V")) { return true }; return false }
        // PDFKit leaves widgets it did not touch as they were; one that never had an appearance stays that way,
        // one whose flat appearance `prepare` dropped gets it back
        func missing(_ b: Button) -> Bool {
            guard appearances(b.widget)?.value(for: "N") == nil else { return !hasStates(b.widget) }
            return original(of: b.an)?.flat == true
        }
        // a radio button loaded with a flat appearance has lost its on name: the group stays as PDFKit wrote it
        let nameless = buttons.filter {
            $0.an.widgetControlType == .radioButtonControl && original(of: $0.an)?.flat == true
        }
        // a choice PDFKit switched off while writing (copied radio buttons)
        func lost(_ b: Button) -> Bool {
            let shown = resolve(file.objects[b.widget]?.value.value(for: "AS"))
            return b.on && (shown == nil || isName(shown, "/Off"))
        }
        let broken = Set(buttons.filter { missing($0) || lost($0) || isString($0.widget) || isString($0.field) }.map(\.name))
            .subtracting(nameless.map(\.name))
        guard !broken.isEmpty else { return data }
        let targets = buttons.filter { broken.contains($0.name) }

        var size = (file.objects.keys.max() ?? 0) + 1
        var added: [Int: Object] = [:], changed: [Int: Value] = [:]
        let redraw = targets.filter { !hasStates($0.widget) }
        let drawn = states(redraw.map(\.an), size: &size, added: &added)
        var names: [Int: [UInt8]] = [:]            // widget → on state
        // by name, not by object: in copied pages PDFKit writes each radio button as its own field of the same name
        var selected: [String: [UInt8]] = [:]      // field name → on state of its checked widget
        for (k, b) in redraw.enumerated() {
            guard let s = drawn[k] else { continue }
            names[b.widget] = s.name
        }
        for b in targets {
            if names[b.widget] == nil, case .dict(let n)? = resolve(appearances(b.widget)?.value(for: "N")) {
                names[b.widget] = n.first { $0.key != off }?.key
            }
            if b.on, selected[b.name] == nil, let name = names[b.widget] { selected[b.name] = name }
        }

        for b in targets {
            guard let name = names[b.widget], case .dict(var w)? = file.objects[b.widget]?.value else { continue }
            if let k = redraw.firstIndex(where: { $0.widget == b.widget }), let s = drawn[k] {
                var ap: Entries = []
                if case .dict(let old)? = appearances(b.widget) { ap = old }
                set(&ap, "/N", .dict([(s.name, s.on), (off, s.off)]))
                set(&w, "/AP", .dict(ap))
            }
            // check boxes of one value are checked together
            let shown = selected[b.name] == name && (b.on || b.an.widgetControlType == .checkBoxControl)
            set(&w, "/AS", .raw(shown ? name : off))
            set(&w, "/V", b.widget == b.field ? .raw(selected[b.name] ?? off) : nil)
            changed[b.widget] = .dict(w)
        }
        for b in targets where b.widget != b.field && names[b.widget] != nil {
            guard case .dict(var f)? = changed[b.field] ?? file.objects[b.field]?.value else { continue }
            set(&f, "/V", .raw(selected[b.name] ?? off))
            changed[b.field] = .dict(f)
        }
        for (n, v) in changed { added[n] = Object(gen: file.objects[n]?.gen ?? 0, value: v, stream: nil) }
        return append(added, to: data, trailer: file.trailer, size: size) ?? data
    }

    // MARK: Appearances

    private static let off = Array("/Off".utf8)

    /// On and off appearance of each annotation, as objects numbered from `size` (added to `added`).
    private static func states(_ annotations: [PDFAnnotation], size: inout Int, added: inout [Int: Object]) -> [Int: States] {
        var result: [Int: States] = [:]
        var pending: [(index: Int, ticked: Bool)] = []
        var fromPool: [ObjectIdentifier: [Int: Int]] = [:]
        for (i, a) in annotations.enumerated() {
            let found = original(of: a)
            func take(_ v: Value) -> Value {
                guard let pool = found?.pool else { return v }
                return transplant(v, from: pool.objects, moved: &fromPool[ObjectIdentifier(pool), default: [:]], size: &size, added: &added)
            }
            if let name = found?.name, let on = found?.on {
                let empty = found?.off.map(take) ?? form("", box: a.bounds.size, resources: [], size: &size, added: &added)
                result[i] = States(name: name, on: take(on), off: empty)
            } else if let flat = found?.off {
                // an unticked flat box needs no scratch drawing
                let off = take(flat), state = a.buttonWidgetStateString
                result[i] = States(name: pdfName(state.isEmpty || state == "Off" ? "Yes" : state),
                                   on: tick(over: off, box: a.bounds.size, size: &size, added: &added), off: off)
            } else {
                pending.append((i, found?.ticked ?? false))
            }
        }
        guard !pending.isEmpty else { return result }

        let scratch = PDFDocument()
        for p in pending {
            guard let copy = annotations[p.index].copy() as? PDFAnnotation else { return result }
            // a flat source appearance that shows the tick is no "off" look: let PDFKit draw both
            if p.ticked { copy.removeValue(forAnnotationKey: .appearanceDictionary) }
            let page = PDFPage()
            page.addAnnotation(copy)
            scratch.insert(page, at: scratch.pageCount)
        }
        guard let bytes = scratch.dataRepresentation(), let file = parse(bytes) else { return result }
        func resolve(_ v: Value?) -> Value? {
            if case .ref(let n, _)? = v { return file.objects[n]?.value }
            return v
        }
        var pages: [Value] = []
        func walk(_ v: Value, depth: Int) {
            guard depth < 64, let node = resolve(v) else { return }
            if case .array(let kids)? = resolve(node.value(for: "Kids")) { kids.forEach { walk($0, depth: depth + 1) } } else { pages.append(node) }
        }
        if let top = resolve(file.trailer.value(for: "Root"))?.value(for: "Pages") { walk(top, depth: 0) }
        guard pages.count == pending.count else { return result }

        var moved: [Int: Int] = [:]
        func move(_ v: Value) -> Value { transplant(v, from: file.objects, moved: &moved, size: &size, added: &added) }
        /// Content and resources with references followed: equal for two states that look the same.
        func fingerprint(_ v: Value, depth: Int, into out: inout [UInt8]) {
            guard depth < 8, out.count < 1_000_000 else { return }   // self-references would branch without end
            switch v {
            case .raw(let r), .str(let r): out += r + [32]
            case .ref(let n, _):
                guard let o = file.objects[n] else { return }
                fingerprint(o.value, depth: depth + 1, into: &out)
                if let s = o.stream { out += s }
            case .array(let items): for i in items { fingerprint(i, depth: depth + 1, into: &out) }
            case .dict(let entries):
                for e in entries.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) { out += e.key; fingerprint(e.value, depth: depth + 1, into: &out) }
            }
        }

        for (k, page) in pages.enumerated() {
            guard case .array(let refs)? = resolve(page.value(for: "Annots")), let widget = resolve(refs.first),
                  case .dict(let normal)? = resolve(resolve(widget.value(for: "AP"))?.value(for: "N")),
                  let on = normal.first(where: { $0.key != off }) else { continue }
            let i = pending[k].index
            var a: [UInt8] = [], b: [UInt8] = []
            let none = normal.first { $0.key == off }
            fingerprint(on.value, depth: 0, into: &a)
            if let none { fingerprint(none.value, depth: 0, into: &b) }
            let box = annotations[i].bounds.size
            let empty = none.map { move($0.value) } ?? form("", box: box, resources: [], size: &size, added: &added)
            // PDFKit's copy of a flat appearance gives the same picture twice: a tick goes on top
            let ticked = a == b ? tick(over: empty, box: box, size: &size, added: &added) : move(on.value)
            result[i] = States(name: on.key, on: ticked, off: empty)
        }
        return result
    }

    // MARK: Loaded appearances

    /// What the loaded page had for one box: both state streams, or one flat stream (in `off` unless it was ticked).
    /// `ticked`: it showed a tick. `skip`: too large or too deep to copy, so it is not repaired.
    private final class Original {
        let pool: Pool
        var name: [UInt8]?, on: Value?, off: Value?, flat = false, ticked = false, skip = false
        init(_ pool: Pool) { self.pool = pool }
    }

    nonisolated(unsafe) private static var originalKey: UInt8 = 0
    nonisolated(unsafe) private static var cameKey: UInt8 = 0       // copies: ticked when first copied
    nonisolated(unsafe) private static var sourceKey: UInt8 = 0     // copies and documents: see `source(of:)`

    private static func original(of a: PDFAnnotation) -> Original? { objc_getAssociatedObject(a, &originalKey) as? Original }

    /// Call on a loaded document and again before serializing (pages inserted since); the first copy per box counts.
    /// Returns the newly remembered boxes.
    @discardableResult static func remember(_ doc: PDFDocument) -> [(PDFAnnotation, ticked: Bool, flat: Bool)] {
        guard mayHaveBoxes(doc) else { return [] }
        let pool = Pool()
        return (0..<doc.pageCount).flatMap { i in doc.page(at: i).map { remember($0, pool) } ?? [] }
    }

    @discardableResult private static func remember(_ page: PDFPage, _ pool: Pool) -> [(PDFAnnotation, ticked: Bool, flat: Bool)] {
        guard let widgets = fileToggles(page.pageRef?.dictionary), !widgets.isEmpty else { return [] }
        var new: [(PDFAnnotation, ticked: Bool, flat: Bool)] = []
        let toggles = page.annotations.filter(isToggle)
        for (k, w) in pair(toggles, widgets).pairs where original(of: toggles[k]) == nil {
            let found = copyOriginal(w, pool)
            objc_setAssociatedObject(toggles[k], &originalKey, found, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            new.append((toggles[k], found.ticked && !found.skip, found.flat && !found.skip))
        }
        return new
    }

    /// Which widget of the file is which annotation of the page (index into `annotations`): same full field name and
    /// rectangle, in order when several share both. A name for which the numbers differ is `unsure` and not paired.
    private static func pair<W>(_ annotations: [PDFAnnotation], _ widgets: [(name: String, box: CGRect, widget: W)])
        -> (pairs: [(Int, W)], unsure: Set<String>) {
        let named = Dictionary(grouping: annotations.indices, by: { annotations[$0].fieldName ?? "" })
        let inFile = Dictionary(grouping: widgets.indices, by: { widgets[$0].name })
        var pairs: [(Int, W)] = [], unsure = Set<String>()
        for (name, indices) in named {
            var open = indices, free = inFile[name] ?? []
            while let first = open.first {
                let box = annotations[first].bounds
                let mine = open.filter { near(annotations[$0].bounds, box) }, theirs = free.filter { near(widgets[$0].box, box) }
                // bounds that are not numbers are near nothing, not even themselves
                guard !mine.isEmpty, mine.count == theirs.count else { unsure.insert(name); break }
                pairs += zip(mine, theirs).map { ($0, widgets[$1].widget) }
                open.removeAll { mine.contains($0) }
                free.removeAll { theirs.contains($0) }
            }
        }
        return (pairs.sorted { $0.0 < $1.0 }, unsure)
    }

    /// Full field name of a check box or radio button widget (parents' /T joined with "."); nil for anything else.
    /// Field type and flags may be inherited from a parent.
    private static func toggleName(_ widget: CGPDFDictionaryRef) -> String? {
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(widget, "Subtype", &subtype), let subtype, strcmp(subtype, "Widget") == 0 else { return nil }
        var node: CGPDFDictionaryRef? = widget, type: String?, flags: CGPDFInteger?, names: [String] = []
        for _ in 0..<32 {                                  // a parent chain may loop
            guard let current = node else { break }
            var name: UnsafePointer<CChar>?, number: CGPDFInteger = 0, string: CGPDFStringRef?, parent: CGPDFDictionaryRef?
            if type == nil, CGPDFDictionaryGetName(current, "FT", &name), let name { type = String(cString: name) }
            if flags == nil, CGPDFDictionaryGetInteger(current, "Ff", &number) { flags = number }
            if CGPDFDictionaryGetString(current, "T", &string), let string, let text = CGPDFStringCopyTextString(string) as String? {
                names.append(text)
            }
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        guard type == "Btn", (flags ?? 0) & pushButton == 0 else { return nil }
        return names.reversed().joined(separator: ".")
    }

    /// The same for a widget of the written file.
    private static func toggleName(_ widget: Value, _ resolve: (Value?) -> Value?) -> String? {
        guard isName(widget.value(for: "Subtype"), "/Widget") else { return nil }
        var node: Value? = widget, type: Value?, flags: Int?, names: [String] = []
        for _ in 0..<32 {
            guard let current = node else { break }
            if type == nil { type = resolve(current.value(for: "FT")) }
            if flags == nil, case .raw(let r)? = resolve(current.value(for: "Ff")) { flags = Int(String(decoding: r, as: UTF8.self)) }
            if case .str(let bytes)? = resolve(current.value(for: "T")) { names.append(text(bytes)) }
            node = resolve(current.value(for: "Parent"))
        }
        guard isName(type, "/Btn"), (flags ?? 0) & pushButton == 0 else { return nil }
        return names.reversed().joined(separator: ".")
    }

    private static let pushButton = 1 << 16      // /Ff bit 17

    /// Where PDFDocEncoding differs from Latin-1: 0x18...0x1F, 0x80...0x9E and 0xA0.
    private static let lowDoc = Array("˘ˇˆ˙˝˛˚˜".unicodeScalars), highDoc = Array("•†‡…—–ƒ⁄‹›−‰„“”‘’‚™ﬁﬂŁŒŠŸŽıłœšž".unicodeScalars)

    /// A PDF text string: UTF-16 or UTF-8 by its mark, else PDFDocEncoding.
    private static func text(_ bytes: [UInt8]) -> String {
        if bytes.starts(with: [0xFE, 0xFF]) { return String(decoding: stride(from: 2, to: bytes.count - 1, by: 2)
            .map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }, as: UTF16.self) }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        return String(String.UnicodeScalarView(bytes.map { byte in
            switch byte {
            case 0x18...0x1F: lowDoc[Int(byte) - 0x18]
            case 0x80...0x9E: highDoc[Int(byte) - 0x80]
            case 0xA0: "€"
            default: Unicode.Scalar(byte)
            }
        }))
    }

    private static func copyOriginal(_ w: CGPDFDictionaryRef, _ pool: Pool) -> Original {
        let found = Original(pool)
        var ap: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?, flat: CGPDFStreamRef?
        guard CGPDFDictionaryGetDictionary(w, "AP", &ap), let ap else { return found }
        pool.startBox()
        if CGPDFDictionaryGetStream(ap, "N", &flat), let flat {
            found.flat = true
            if isTicked(w) { found.ticked = true } else { found.off = pool.stream(flat) }
        } else if CGPDFDictionaryGetDictionary(ap, "N", &states), let states {
            // the state the widget shows (/AS) counts, whatever /V says: viewers draw that one
            var state: UnsafePointer<CChar>?
            let shown = CGPDFDictionaryGetName(w, "AS", &state) ? state.map { pdfName($0) } : nil
            for (key, object) in entries(states) {
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream else { continue }
                if key == off { found.off = pool.stream(stream); continue }
                if key == shown { found.ticked = true }
                if found.on == nil || key == shown { found.name = key; found.on = pool.stream(stream) }
            }
        }
        found.skip = pool.exceeded
        return found
    }

    /// /V of the widget (or of its field) names a state other than /Off.
    private static func isTicked(_ widget: CGPDFDictionaryRef) -> Bool {
        var parent: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?, string: CGPDFStringRef?
        var node = widget
        var object: CGPDFObjectRef?
        if !CGPDFDictionaryGetObject(node, "V", &object), CGPDFDictionaryGetDictionary(node, "Parent", &parent), let parent { node = parent }
        if CGPDFDictionaryGetName(node, "V", &name), let name { return String(cString: name) != "Off" }
        if CGPDFDictionaryGetString(node, "V", &string), let string, let text = CGPDFStringCopyTextString(string) as String? {
            return !text.isEmpty && text != "Off"
        }
        return false
    }

    private static func rect(_ widget: CGPDFDictionaryRef) -> CGRect? {
        var box: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(widget, "Rect", &box), let box else { return nil }
        var n = [CGFloat](repeating: 0, count: 4)
        for k in 0..<4 where !CGPDFArrayGetNumber(box, k, &n[k]) { return nil }
        guard n.allSatisfy(isSane) else { return nil }
        return CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1]))
    }

    /// Entries of a source dictionary, keys as PDF names ("/Yes", "/Ja#20bitte").
    private static func entries(_ dict: CGPDFDictionaryRef) -> [(key: [UInt8], object: CGPDFObjectRef)] {
        var out: [(key: [UInt8], object: CGPDFObjectRef)] = []
        CGPDFDictionaryApplyBlock(dict, { key, object, _ in out.append((pdfName(key), object)); return true }, nil)
        return out.sorted { $0.key.lexicographicallyPrecedes($1.key) }
    }

    /// A name of the source as CGPDF hands it out: its bytes, in whatever encoding.
    private static func pdfName(_ name: UnsafePointer<CChar>) -> [UInt8] {
        pdfName(UnsafeRawBufferPointer(start: name, count: strlen(name)))
    }

    private static func pdfName(_ name: String) -> [UInt8] { pdfName(Array(name.utf8)) }

    private static func pdfName(_ name: some Sequence<UInt8>) -> [UInt8] {
        var out = Array("/".utf8)
        for byte in name {
            if byte > 32, byte < 127, !"()<>[]{}/%#".utf8.contains(byte) { out.append(byte) } else { out += Array(String(format: "#%02X", byte).utf8) }
        }
        return out
    }

    /// Copies of source objects, numbered on their own: streams (decoded) become objects, identical ones once
    /// (PDFKit repeats the colour profile for every box). A source may refer to itself, nest without end or unpack
    /// to gigabytes, so nodes and bytes (per box and per file), depth and packed stream size are limited; `exceeded`
    /// then marks the current box as incompletely copied.
    private final class Pool {
        var objects: [Int: Object] = [:]
        private(set) var exceeded = false
        private var nodes = 500_000, bytes = 64 << 20          // per file
        private var boxNodes = 20_000, boxBytes = 16 << 20     // left for the current box
        private var tooLarge = Set<CGPDFStreamRef>()
        /// Compressed streams longer than this are not read: Flate unpacks to about 1000 times its size.
        private static let maxPacked = 256 << 10
        private var seen: [CGPDFStreamRef: (value: Value, height: Int)] = [:]
        private var same: [Data: Int] = [:]
        private var arrays = Set<CGPDFArrayRef>(), dictionaries = Set<CGPDFDictionaryRef>()   // being copied
        private var reach = 0                          // deepest level of the stream being copied
        private static let maxDepth = 64
        private static let null = Value.raw(Array("null".utf8))

        func startBox() { exceeded = false; boxNodes = 20_000; boxBytes = 16 << 20 }

        private var freeNodes: Int { min(nodes, boxNodes) }

        private func spend(nodes n: Int = 0, bytes b: Int = 0) -> Bool {
            if n > freeNodes || b > min(bytes, boxBytes) { exceeded = true; return false }
            nodes -= n; bytes -= b; boxNodes -= n; boxBytes -= b
            return true
        }

        /// CGPDF only hands out a stream unpacked (DCT and JPX excepted), so what the stream declares decides before
        /// it is read. (A file that declares less than it holds is read as far as CGPDF finds the stream.)
        private func readable(_ dict: CGPDFDictionaryRef) -> Bool {
            var length: CGPDFInteger = 0, single: UnsafePointer<CChar>?, list: CGPDFArrayRef?
            guard CGPDFDictionaryGetInteger(dict, "Length", &length), length >= 0 else { return false }
            var filters: [String] = []
            if CGPDFDictionaryGetName(dict, "Filter", &single), let single { filters = [String(cString: single)] }
            else if CGPDFDictionaryGetArray(dict, "Filter", &list), let list {
                guard CGPDFArrayGetCount(list) <= 4 else { return false }
                for i in 0..<CGPDFArrayGetCount(list) {
                    var name: UnsafePointer<CChar>?
                    guard CGPDFArrayGetName(list, i, &name), let name else { return false }
                    filters.append(String(cString: name))
                }
            }
            let harmless = ["DCTDecode", "DCT", "JPXDecode", "ASCII85Decode", "A85", "ASCIIHexDecode", "AHx"]
            switch filters.filter({ !harmless.contains($0) }).count {
            case 0: return length <= min(bytes, boxBytes)
            case 1: return length <= Self.maxPacked
            default: return false                                // packed twice: no bound on what comes out
            }
        }

        private func enter(_ depth: Int) -> Bool {
            if depth >= Self.maxDepth { exceeded = true }
            reach = max(reach, depth)
            return !exceeded
        }

        func stream(_ s: CGPDFStreamRef, depth: Int = 0) -> Value {
            guard enter(depth), spend(nodes: 1) else { return Self.null }
            if let known = seen[s] { return enter(depth + known.height) ? known.value : Self.null }
            guard !tooLarge.contains(s), let dict = CGPDFStreamGetDictionary(s), readable(dict) else { exceeded = true; return Self.null }
            seen[s] = (Self.null, 0)                   // a stream that contains itself
            let outer = reach
            reach = depth
            var format = CGPDFDataFormat.raw
            let data = CGPDFStreamCopyData(s, &format) as Data? ?? Data()
            var out: Entries = []
            if data.count > boxBytes { tooLarge.insert(s) }
            if spend(bytes: data.count) {
                for (key, object) in CheckboxRepair.entries(dict) where !["/Length", "/Filter", "/DecodeParms"].contains(String(decoding: key, as: UTF8.self)) {
                    guard spend(bytes: key.count) else { break }
                    out.append((key, value(object, depth: depth + 1)))
                }
            }
            let height = reach - depth
            reach = max(outer, reach)
            guard !exceeded else { seen[s] = nil; return Self.null }
            if format != .raw { out.append((Array("/Filter".utf8), .raw(Array((format == .jpegEncoded ? "/DCTDecode" : "/JPXDecode").utf8)))) }
            out.append((Array("/Length".utf8), .raw(Array(String(data.count).utf8))))
            var writer = PDFEncryptor.Writer(key: [])
            try? writer.emit(.dict(out), encrypt: false)
            let n = same[Data(writer.out) + data] ?? objects.count + 1
            if objects[n] == nil {
                same[Data(writer.out) + data] = n
                objects[n] = Object(gen: 0, value: .dict(out), stream: Array(data)[...])
            }
            seen[s] = (.ref(n, 0), height)
            return .ref(n, 0)
        }

        private func value(_ object: CGPDFObjectRef, depth: Int) -> Value {
            let null = Self.null
            guard enter(depth), spend(nodes: 1) else { return null }
            switch CGPDFObjectGetType(object) {
            case .boolean:
                var v: CGPDFBoolean = 0
                CGPDFObjectGetValue(object, .boolean, &v)
                return .raw(Array((v == 0 ? "false" : "true").utf8))
            case .integer:
                var v: CGPDFInteger = 0
                CGPDFObjectGetValue(object, .integer, &v)
                return .raw(Array(String(v).utf8))
            case .real:
                var v: CGPDFReal = 0
                CGPDFObjectGetValue(object, .real, &v)
                return .raw(Array(String(format: "%.6f", v).utf8))
            case .name:
                var v: UnsafePointer<CChar>?
                guard CGPDFObjectGetValue(object, .name, &v), let v, spend(bytes: strlen(v)) else { return null }
                return .raw(CheckboxRepair.pdfName(v))
            case .string:
                var v: CGPDFStringRef?
                guard CGPDFObjectGetValue(object, .string, &v), let v, spend(bytes: CGPDFStringGetLength(v)),
                      let bytes = CGPDFStringGetBytePtr(v) else { return null }
                return .str(Array(UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(v))))
            case .array:
                var v: CGPDFArrayRef?
                guard CGPDFObjectGetValue(object, .array, &v), let v, arrays.insert(v).inserted else { return null }
                defer { arrays.remove(v) }
                if CGPDFArrayGetCount(v) > freeNodes { exceeded = true; return null }   // before allocating it
                return .array((0..<CGPDFArrayGetCount(v)).map { i in
                    var item: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(v, i, &item), let item else { return null }
                    return value(item, depth: depth + 1)
                })
            case .dictionary:
                var v: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(object, .dictionary, &v), let v, dictionaries.insert(v).inserted else { return null }
                defer { dictionaries.remove(v) }
                if CGPDFDictionaryGetCount(v) > freeNodes { exceeded = true; return null }
                let entries = CheckboxRepair.entries(v).filter { $0.key != Array("/Parent".utf8) }
                guard spend(bytes: entries.reduce(0) { $0 + $1.key.count }) else { return null }
                return .dict(entries.map { ($0.key, value($0.object, depth: depth + 1)) })
            case .stream:
                var v: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &v), let v else { return null }
                return stream(v, depth: depth + 1)
            default:
                return null
            }
        }
    }

    /// `v` with the objects it refers to (in `source`) renumbered into the update.
    private static func transplant(_ v: Value, from source: [Int: Object], moved: inout [Int: Int],
                                   size: inout Int, added: inout [Int: Object], depth: Int = 0) -> Value {
        guard depth < 256 else { return .raw(Array("null".utf8)) }   // a chain of references would use up the stack
        func next(_ v: Value) -> Value { transplant(v, from: source, moved: &moved, size: &size, added: &added, depth: depth + 1) }
        switch v {
        case .ref(let n, _):
            if let m = moved[n] { return .ref(m, 0) }
            guard let o = source[n] else { return .raw(Array("null".utf8)) }
            let m = size
            size += 1; moved[n] = m
            var value = next(o.value)
            if let stream = o.stream, case .dict(var d) = value {
                set(&d, "/Length", .raw(Array(String(stream.count).utf8)))
                value = .dict(d)
            }
            added[m] = Object(gen: 0, value: value, stream: o.stream)
            return .ref(m, 0)
        case .array(let items): return .array(items.map { next($0) })
        case .dict(let entries): return .dict(entries.map { ($0.key, next($0.value)) })
        default: return v
        }
    }

    /// A form that draws `base` with a plain tick on top.
    private static func tick(over base: Value, box: CGSize, size: inout Int, added: inout [Int: Object]) -> Value {
        let w = box.width, h = box.height
        let content = String(format: "q /Box Do Q q 0 G %.2f w 1 J 1 j %.2f %.2f m %.2f %.2f l %.2f %.2f l S Q",
                             min(w, h) * 0.12, w * 0.22, h * 0.52, w * 0.42, h * 0.28, w * 0.79, h * 0.74)
        return form(content, box: box, resources: [(Array("/XObject".utf8), .dict([(Array("/Box".utf8), base)]))], size: &size, added: &added)
    }

    private static func form(_ content: String, box: CGSize, resources: Entries, size: inout Int, added: inout [Int: Object]) -> Value {
        let bytes = Array(content.utf8)
        let dict = "[0 0 \(Double(box.width)) \(Double(box.height))]"
        added[size] = Object(gen: 0, value: .dict([(Array("/Type".utf8), .raw(Array("/XObject".utf8))),
                                                   (Array("/Subtype".utf8), .raw(Array("/Form".utf8))),
                                                   (Array("/BBox".utf8), .raw(Array(dict.utf8))),
                                                   (Array("/Resources".utf8), .dict(resources)),
                                                   (Array("/Length".utf8), .raw(Array(String(bytes.count).utf8)))]), stream: bytes[...])
        size += 1
        return .ref(size - 1, 0)
    }

    // MARK: PDF bytes

    private static func parse(_ data: Data) -> PDFEncryptor.File? {
        var parser = PDFEncryptor.Parser(Array(data))
        return try? parser.parse()
    }

    private static func isName(_ v: Value?, _ name: String) -> Bool {
        if case .raw(let r)? = v { return r == Array(name.utf8) }
        return false
    }

    private static func rect(_ v: Value?, _ resolve: (Value?) -> Value?) -> CGRect? {
        guard case .array(let items)? = resolve(v) else { return nil }
        let n = items.compactMap { item -> Double? in
            if case .raw(let r)? = resolve(item) { return Double(String(decoding: r, as: UTF8.self)) }
            return nil
        }
        guard n.count == 4, n.allSatisfy({ isSane($0) }) else { return nil }
        return CGRect(x: min(n[0], n[2]), y: min(n[1], n[3]), width: abs(n[2] - n[0]), height: abs(n[3] - n[1]))
    }

    /// A coordinate a page can have; a hostile file may name any number, and Int(…) traps on a huge one.
    private static func isSane(_ n: CGFloat) -> Bool { n.isFinite && abs(n) < 1e6 }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    private static func set(_ entries: inout Entries, _ key: String, _ value: Value?) {
        let k = Array(key.utf8)
        entries.removeAll { $0.key == k }
        if let value { entries.append((k, value)) }
    }

    /// Incremental update: the new and replaced objects, their cross-reference sections and a trailer.
    private static func append(_ objects: [Int: Object], to data: Data, trailer: Value, size: Int) -> Data? {
        guard let at = data.range(of: Data("startxref".utf8), options: .backwards),
              let prev = String(decoding: data[at.upperBound...].prefix(32), as: UTF8.self)
                .split(whereSeparator: \.isWhitespace).first.flatMap({ Int($0) }) else { return nil }
        var w = PDFEncryptor.Writer(key: [])
        var offsets: [Int: Int] = [:]
        let numbers = objects.keys.sorted()
        do {
            w.raw("\n")
            for n in numbers {
                let o = objects[n]!
                offsets[n] = data.count + w.out.count
                w.raw("\(n) \(o.gen) obj\n")
                try w.emit(o.value, encrypt: false)
                if let s = o.stream { w.raw("\nstream\r\n"); w.raw(Array(s)); w.raw("\nendstream") }
                w.raw("\nendobj\n")
            }
            let xref = data.count + w.out.count
            w.raw("xref\n")
            var i = 0
            while i < numbers.count {
                var j = i + 1
                while j < numbers.count, numbers[j] == numbers[j - 1] + 1 { j += 1 }
                w.raw("\(numbers[i]) \(j - i)\n")
                for n in numbers[i..<j] { w.raw(String(format: "%010d %05d n\r\n", offsets[n]!, objects[n]!.gen)) }
                i = j
            }
            var entries: Entries = [(Array("/Size".utf8), .raw(Array(String(size).utf8))), (Array("/Prev".utf8), .raw(Array(String(prev).utf8)))]
            for key in ["Root", "Info", "ID"] {
                if let v = trailer.value(for: key) { entries.append((Array("/\(key)".utf8), v)) }
            }
            w.raw("trailer\n")
            try w.emit(.dict(entries), encrypt: false)
            w.raw("\nstartxref\n\(xref)\n%%EOF\n")
        } catch { return nil }
        return data + Data(w.out)
    }

    // MARK: Screen

    /// Call on a freshly loaded (or unlocked) document, before anything copies its pages: keeps the loaded appearances,
    /// and drops the flat one of check boxes (PDFKit writes new boxes so), which shows no tick when clicked. PDFKit
    /// then draws the box itself; done only where the box then looks the same, or showed nothing. A box that showed a
    /// tick PDFKit reads as off (/V not matching /AS, or saved so by an earlier build) is ticked again (not radio
    /// buttons with a flat appearance: their names are lost).
    static func prepare(_ doc: PDFDocument) {
        guard !doc.isLocked else { return }
        let new = remember(doc)
        for (a, ticked, flat) in new where ticked && a.buttonWidgetState != .onState
            && (a.widgetControlType == .checkBoxControl || !flat) {
            a.buttonWidgetState = .onState
        }
        for (a, _, flat) in new where flat && a.widgetControlType == .checkBoxControl {
            guard let bare = a.copy() as? PDFAnnotation else { continue }
            bare.removeValue(forAnnotationKey: .appearanceDictionary)
            if sameLook(a, bare) { a.removeValue(forAnnotationKey: .appearanceDictionary) }
        }
    }

    /// True when `original` draws nothing, or both draw (almost) the same pixels.
    private static func sameLook(_ original: PDFAnnotation, _ other: PDFAnnotation) -> Bool {
        let box = original.bounds
        guard [box.minX, box.minY, box.width, box.height].allSatisfy(isSane), box.width > 0, box.height > 0 else { return false }
        let w = Int(min(max(box.width * 3, 1), 300)), h = Int(min(max(box.height * 3, 1), 300))
        func pixels(_ a: PDFAnnotation) -> [UInt8]? {
            var out = [UInt8](repeating: 255, count: w * h * 4)
            let ok = out.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                ctx.scaleBy(x: CGFloat(w) / box.width, y: CGFloat(h) / box.height)
                ctx.translateBy(x: -box.minX, y: -box.minY)
                a.draw(with: .mediaBox, in: ctx)
                return true
            }
            return ok ? out : nil
        }
        guard let first = pixels(original), let second = pixels(other) else { return false }
        if first.allSatisfy({ $0 == 255 }) { return true }
        let different = stride(from: 0, to: first.count, by: 4).filter { i in
            (0..<3).contains { abs(Int(first[i + $0]) - Int(second[i + $0])) > 40 }
        }.count
        return different * 50 < w * h
    }
}
