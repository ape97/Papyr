import SwiftUI
import PDFKit
import Contacts

/// The Fill Form tool of one window: finds the fields page by page, draws them, edits them and offers own details.
@MainActor @Observable
final class FormFill: NSObject, NSTextViewDelegate {
    private static let contactsKey = "formsUseContactCard"
    private static let textFont = "Helvetica"
    private static let fillAllPages = 30

    @ObservationIgnored private weak var ws: Workspace?
    /// Bumped when an analysis finishes, so the bar counts again.
    private(set) var revision = 0
    private(set) var searching = false
    var typed = ContactProfile.load()
    private(set) var card = ContactProfile()
    /// Why the contact card could not be read.
    private(set) var notice: String?

    private struct Entry { let page: PDFPage; let rotation: Int; let box: CGRect; let fields: [FormField] }
    @ObservationIgnored private var cache: [ObjectIdentifier: Entry] = [:]
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var editing: (page: PDFPage, index: Int)?
    @ObservationIgnored private weak var editor: InlineEditor?
    @ObservationIgnored private(set) var popover: NSView?

    init(_ ws: Workspace) { self.ws = ws }

    var profile: ContactProfile { typed.filled(from: card) }

    // MARK: Analysis

    /// Cached fields of a page; nil until analysed (or after the page changed).
    func fields(on page: PDFPage) -> [FormField]? {
        guard let e = cache[ObjectIdentifier(page)], e.page === page, e.rotation == page.rotation, e.box == page.bounds(for: .cropBox) else { return nil }
        return e.fields
    }

    /// The visible page first, then its neighbours, in the background; a newer call drops what an older one still had queued.
    func analyze() {
        guard let ws else { return }
        readCard()
        let i = ws.currentPage
        let pages = [i, i + 1, i - 1].compactMap { $0 >= 0 && $0 < ws.file.pdf.pageCount ? ws.file.pdf.page(at: $0) : nil }
        let previous = queue
        previous?.cancel()
        queue = Task {
            await previous?.value
            for page in pages where !Task.isCancelled { await analyze(page) }
        }
    }

    func analyze(_ page: PDFPage) async {
        guard fields(on: page) == nil, ws?.file.pdf.isLocked == false, let input = FormDetector.input(page) else { return }
        let rotation = page.rotation, box = page.bounds(for: .cropBox)
        searching = true
        let found = await Task.detached(priority: .userInitiated) { Found(fields: FormDetector.analyze(input)) }.value.fields
        searching = false
        cache[ObjectIdentifier(page)] = Entry(page: page, rotation: rotation, box: box, fields: found)
        revision += 1
        ws?.canvas?.refresh()
    }

    private struct Found: @unchecked Sendable { let fields: [FormField] }

    /// Waits for queued analyses (tests).
    func settle() async { await queue?.value }

    func reset() {
        cache = [:]
        revision += 1
    }

    var fieldCount: Int? {
        _ = revision
        return ws.flatMap { $0.file.pdf.page(at: $0.currentPage) }.flatMap { fields(on: $0) }?.count
    }

    // MARK: State of a field

    /// Our (or the user's) text boxes standing in a field.
    private func entries(in f: FormField, on page: PDFPage) -> [PDFAnnotation] {
        let r = f.rect.insetBy(dx: -2, dy: -3)
        return page.annotations.filter { ["FreeText", "Stamp"].contains($0.type ?? "") && r.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)) }
    }

    func isFilled(_ f: FormField, on page: PDFPage) -> Bool {
        if let w = f.widget {
            return f.kind == .checkbox ? w.buttonWidgetState == .onState : !(w.widgetStringValue ?? "").isEmpty
        }
        return f.filled || !entries(in: f, on: page).isEmpty
    }

    private func value(for f: FormField, on page: PDFPage, key: ContactKey? = nil) -> String? {
        guard let key = key ?? f.detail else { return nil }
        return profile.value(for: key, separateNumber: fields(on: page)?.contains { $0.detail == .houseNumber } == true)
    }

    /// The text boxes a new entry replaces: the one being edited, never a stamp or signature; a check box loses all its marks.
    private func replaced(by f: FormField, on page: PDFPage) -> [PDFAnnotation] {
        let texts = entries(in: f, on: page).filter { $0.type == "FreeText" }
        return f.kind == .checkbox ? texts : Array(texts.prefix(1))
    }

    // MARK: Writing

    private struct Change { let redo: () -> Void; let undo: () -> Void }

    /// `text` as it goes into a field with a fixed number of characters (comb boxes, maxLength): a date may drop
    /// its dots or slashes (ddMMyyyy), also one that is still being typed. Nil when it still does not fit: better empty
    /// than cut off.
    static func fitted(_ text: String, into f: FormField) -> String? {
        guard f.kind != .checkbox else { return text }
        let limit = f.widget?.maximumLength ?? f.cells
        var out = f.widget == nil && f.kind == .comb ? text.filter { !$0.isWhitespace } : text
        // under ten characters dd.MM.yyyy cannot stand in full
        if limit > 0, limit < 10, let m = out.wholeMatch(of: /(\d{1,2})[.\/](\d{1,2})[.\/](\d{4})/) {
            out = [m.1, m.2].map { $0.count < 2 ? "0" + $0 : String($0) }.joined() + m.3
        }
        if limit > 0, out.count > limit, let m = out.wholeMatch(of: /(\d{1,2})[.\/](\d{1,2})[.\/](\d{0,3})/) {
            out = [m.1, m.2].map { $0.count < 2 ? "0" + $0 : String($0) }.joined() + m.3
        }
        return limit > 0 && out.count > limit ? nil : out
    }

    /// Puts `text` (checkbox: any non-empty text ticks it) into a field; nil when nothing would change.
    private func change(_ f: FormField, on page: PDFPage, to text: String) -> Change? {
        // a drop-down list takes its own options only, picked in PDFKit's menu
        guard f.widget?.widgetFieldType != .choice, let text = Self.fitted(text, into: f) else { return nil }
        if let w = f.widget {
            if f.kind == .checkbox {
                let old = w.buttonWidgetState, new: PDFWidgetCellState = text.isEmpty ? .offState : .onState
                return old == new ? nil : Change(redo: { w.buttonWidgetState = new }, undo: { w.buttonWidgetState = old })
            }
            let old = w.widgetStringValue ?? ""
            return old == text ? nil : Change(redo: { w.widgetStringValue = text }, undo: { w.widgetStringValue = old })
        }
        let old = replaced(by: f, on: page)
        if old.count == 1, f.kind != .checkbox, old[0].contents == text { return nil }
        let new = text.isEmpty ? nil : annotation(text, for: f, on: page)
        guard new != nil || !old.isEmpty else { return nil }
        guard let file = ws?.file else { return nil }
        return Change(redo: { [unowned file] in let p = file.current(page); old.forEach(p.removeAnnotation); if let new { p.addAnnotation(new) } },
                      undo: { [unowned file] in let p = file.current(page); if let new { p.removeAnnotation(new) }; old.forEach(p.addAnnotation) })
    }

    private func perform(_ changes: [(PDFPage, Change)], name: String) {
        guard !changes.isEmpty else { return }
        ws?.file.perform(name, redo: { changes.forEach { $0.1.redo() } }, undo: { changes.reversed().forEach { $0.1.undo() } })
    }

    func set(_ text: String, in f: FormField, on page: PDFPage) {
        if let c = change(f, on: page, to: text) { return perform([(page, c)], name: String(localized: "Fill Field")) }
        if Self.fitted(text, into: f) == nil { ws?.show(String(localized: "Too long for this field.")) }
        ws?.canvas?.refresh()
    }

    private func textSize(_ f: FormField, _ d: CGRect) -> CGFloat {
        min(12, f.textSize > 0 ? max(f.textSize, 8) : 11, max(6, d.height * 0.75))
    }

    /// A text box in the field: baseline a little above the line, upright for the reader on rotated pages.
    private func annotation(_ text: String, for f: FormField, on page: PDFPage) -> TextLineAnnotation {
        let d = PageGeometry.toDisplay(f.rect, on: page)
        var size = textSize(f, d), string = text, kern: CGFloat = 0, font: NSFont, x = d.minX + 3, y: CGFloat
        func width(_ s: String, _ f: NSFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: f]).width }
        switch f.kind {
        case .checkbox:
            size = min(d.width, d.height) * 0.95
            string = "✓"
            font = NSFont(name: "ZapfDingbatsITC", size: size) ?? .systemFont(ofSize: size)
            x = d.midX - width(string, font) / 2
            y = d.midY - size * 0.35
        case .comb where f.cells > 0:
            let pitch = d.width / CGFloat(f.cells)
            size = min(size + 1, pitch * 1.4)
            font = NSFont(name: "Menlo", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
            kern = pitch - width("0", font)
            x = d.minX + kern / 2
            y = d.minY + max(2.8, (d.height - size * 0.72) / 2)
        case .multiline:
            font = NSFont(name: Self.textFont, size: size)!
            var lines: [String] = []
            for paragraph in text.components(separatedBy: "\n") {
                var line = ""
                for word in paragraph.split(separator: " ") {
                    let next = line.isEmpty ? String(word) : line + " " + word
                    if width(next, font) > d.width - 6, !line.isEmpty { lines.append(line); line = String(word) } else { line = next }
                }
                lines.append(line)
            }
            string = lines.joined(separator: "\n")
            y = d.maxY - size - 2
        default:
            font = NSFont(name: Self.textFont, size: size)!
            let natural = width(text, font)
            if natural > d.width - 5 {
                size = max(5, size * (d.width - 5) / natural)
                font = NSFont(name: Self.textFont, size: size)!
            }
            y = d.minY + min(max(2.8, (d.height - size * 0.72) / 2), 5)
        }
        let origin = PageGeometry.fromDisplay(CGRect(x: x, y: y, width: 0, height: 0), on: page).origin
        return TextLineAnnotation(text: string, font: font, color: .black, kern: kern, baseline: origin, angle: page.rotation)
    }

    /// Fills every empty field whose label clearly asks for a known detail, as one undo step. Returns the count.
    @discardableResult
    func fillAll() async -> Int {
        guard let ws else { return 0 }
        ws.canvas?.commitEditor()
        readCard()
        func inRange() -> [PDFPage] { (0..<min(ws.file.pdf.pageCount, Self.fillAllPages)).compactMap { ws.file.pdf.page(at: $0) } }
        // auto OCR may swap pages while the analysis runs: look again until the pages now in the document were all seen
        var seen = Set<ObjectIdentifier>()
        while let page = inRange().first(where: { !seen.contains(ObjectIdentifier($0)) }) {
            seen.insert(ObjectIdentifier(page))
            await analyze(page)
        }
        // no await from here on, so these pages stay the ones in the document
        var changes: [(PDFPage, Change)] = []
        for page in inRange() {
            for f in fields(on: page) ?? [] where f.kind != .checkbox && f.kind != .signature && !f.otherPerson && !isFilled(f, on: page) {
                if let v = value(for: f, on: page), let c = change(f, on: page, to: v) { changes.append((page, c)) }
            }
        }
        perform(changes, name: String(localized: "Fill Form"))
        var message = changes.isEmpty ? String(localized: "No empty field matches your details.") : String(localized: "Filled \(plural(changes.count, "field")).")
        if ws.file.pdf.pageCount > Self.fillAllPages { message += " " + String(localized: "Only the first \(Self.fillAllPages) pages were checked.") }
        ws.show(message)
        return changes.count
    }

    // MARK: Canvas

    /// Fields the canvas marks on a page.
    func boxes(on page: PDFPage) -> [(rect: CGRect, filled: Bool)]? {
        fields(on: page).map { $0.map { ($0.rect, isFilled($0, on: page)) } }
    }

    /// True when the click hit a field this tool handles itself.
    func mouseDown(_ event: NSEvent, in canvas: CanvasView) -> Bool {
        let v = canvas.convert(event.locationInWindow, from: nil)
        guard let page = canvas.page(for: v, nearest: false) else { return false }
        return click(canvas.convert(v, to: page), on: page)
    }

    func click(_ p: CGPoint, on page: PDFPage) -> Bool {
        ws?.canvas?.commitEditor()
        guard let i = fields(on: page)?.firstIndex(where: { $0.rect.insetBy(dx: -2, dy: -2).contains(p) }) else { return false }
        return open(i, on: page)
    }

    @discardableResult
    private func open(_ index: Int, on page: PDFPage) -> Bool {
        guard let ws, let canvas = ws.canvas, let f = fields(on: page)?[index] else { return false }
        // drop-down lists, radio buttons and signature widgets stay PDFKit's
        if let w = f.widget, w.widgetFieldType == .choice || w.widgetFieldType == .signature || w.widgetControlType == .radioButtonControl { return false }
        canvas.window?.makeFirstResponder(canvas)
        switch f.kind {
        case .checkbox:
            set(isFilled(f, on: page) ? "" : "✓", in: f, on: page)
        case .signature:
            ws.tool = .sign
        default:
            edit(f, index: index, on: page, canvas: canvas)
        }
        return true
    }

    private func edit(_ f: FormField, index: Int, on page: PDFPage, canvas: CanvasView) {
        let old = f.widget?.widgetStringValue ?? replaced(by: f, on: page).first?.contents ?? ""
        let d = PageGeometry.toDisplay(f.rect, on: page)
        let size = textSize(f, d)
        var rect = d.insetBy(dx: 2, dy: 0)
        if f.kind != .multiline { rect.size.height = min(d.height, size * 1.45); rect.origin.y += max(0, min(2, d.height - rect.height)) }
        let ed = InlineEditor(text: old, font: NSFont(name: Self.textFont, size: size)!, color: .black,
                              background: f.widget != nil || !old.isEmpty ? .white : nil, multiline: f.kind == .multiline)
        ed.delegate = self
        let hidden = f.widget == nil ? replaced(by: f, on: page) : []
        hidden.forEach { $0.shouldDisplay = false }
        canvas.startEditor(ed, rect: PageGeometry.fromDisplay(rect, on: page), page: page) { [weak self] text in
            hidden.forEach { $0.shouldDisplay = true }
            guard let self else { return }
            popover?.removeFromSuperview(); popover = nil
            editing = nil
            if let text, text != old { set(text, in: f, on: page) } else { self.ws?.canvas?.refresh() }
        }
        editor = ed
        editing = (page, index)
        showSuggestions(for: f, on: page)
    }

    /// Whether typing may lead to `text`: no more than fits.
    static func accepts(_ text: String, in f: FormField) -> Bool { fitted(text, into: f) != nil }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString new: String?) -> Bool {
        guard let new, !new.isEmpty, let (page, index) = editing, let f = fields(on: page)?[index] else { return true }
        let text = (textView.string as NSString).replacingCharacters(in: range, with: new)
        if Self.accepts(text, in: f) { return true }
        Headless.beep()
        return false
    }

    /// Tab and Shift-Tab go to the next or previous field.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) else { return false }
        step(selector == #selector(NSResponder.insertTab(_:)) ? 1 : -1)
        return true
    }

    func step(_ delta: Int) {
        guard let (page, index) = editing, let fields = fields(on: page) else { return }
        ws?.canvas?.commitEditor()
        var i = index + delta
        while fields.indices.contains(i), [.checkbox, .signature].contains(fields[i].kind) { i += delta }
        guard fields.indices.contains(i), let canvas = ws?.canvas else { return }
        if !canvas.bounds.contains(canvas.convert(fields[i].rect, from: page)) { canvas.go(to: fields[i].rect.insetBy(dx: -20, dy: -80), on: page) }
        open(i, on: page)
    }

    /// What can go into a field, best first.
    func suggestions(for f: FormField, on page: PDFPage) -> [(key: ContactKey, value: String)] {
        guard let key = f.detail else { return [] }
        let related: [ContactKey] = switch key {
        case .fullName: [.givenName, .familyName]
        case .familyGiven: [.fullName]
        case .phone: [.mobile]
        case .mobile: [.phone]
        case .fullAddress: [.street, .postalCity]
        default: []
        }
        var seen = Set<String>()
        return ([key] + related).compactMap { k in value(for: f, on: page, key: k).map { (k, $0) } }.filter { seen.insert($0.1).inserted }
    }

    private func showSuggestions(for f: FormField, on page: PDFPage) {
        popover?.removeFromSuperview(); popover = nil
        guard let canvas = ws?.canvas, f.detail != nil else { return }
        let list = suggestions(for: f, on: page)
        guard !list.isEmpty || profile.isEmpty else { return }
        let view = PassiveHost(rootView: SuggestionList(items: list, notice: notice, pick: { [weak self] value in
            guard let self else { return }
            if let ed = editor { ed.string = value; ed.finish(apply: true) } else { set(value, in: f, on: page) }
        }, useCard: { [weak self] in
            Task { [weak self, weak opened = self?.editor] in
                await self?.useContactCard()
                // the answer may come late: only while the same field is still open
                guard let self, let opened, editor === opened, editing != nil else { return }
                showSuggestions(for: f, on: page)
            }
        }))
        let s = view.fittingSize
        let r = canvas.convert(f.rect, from: page)
        let below = canvas.isFlipped ? r.maxY + 4 : r.minY - s.height - 4
        let above = canvas.isFlipped ? r.minY - s.height - 4 : r.maxY + 4
        let y = below >= 0 && below + s.height <= canvas.bounds.height ? below : above
        view.frame = CGRect(x: min(max(r.minX, 4), max(canvas.bounds.width - s.width - 4, 4)), y: y, width: s.width, height: s.height)
        canvas.addSubview(view)
        popover = view
    }

    // MARK: Contact card

    /// Reads the card again when the user chose it before; never prompts.
    private func readCard() {
        // a redirected storage folder means a test run: never touch the real card then
        guard card.isEmpty, ProcessInfo.processInfo.environment["PAPYR_PROFILE_DIR"] == nil, UserDefaults.standard.bool(forKey: Self.contactsKey),
              CNContactStore.authorizationStatus(for: .contacts) == .authorized else { return }
        card = (try? Self.meCard()) ?? ContactProfile()
    }

    var usesCard: Bool { !card.isEmpty }

    /// The user asked for it: request access and read the "me" card into memory.
    func useContactCard() async {
        notice = nil
        guard (try? await CNContactStore().requestAccess(for: .contacts)) == true else {
            notice = String(localized: "Contacts access is off. Allow it in System Settings › Privacy & Security › Contacts, or type your details.")
            return
        }
        do {
            card = try Self.meCard()
            UserDefaults.standard.set(true, forKey: Self.contactsKey)
        } catch {
            notice = String(localized: "No card of your own found. In Contacts choose your card, then Card › Make This My Card.")
        }
    }

    func forgetCard() {
        card = ContactProfile()
        UserDefaults.standard.removeObject(forKey: Self.contactsKey)
    }

    private static func meCard() throws -> ContactProfile {
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactPostalAddressesKey, CNContactEmailAddressesKey,
                    CNContactPhoneNumbersKey, CNContactBirthdayKey, CNContactOrganizationNameKey, CNContactJobTitleKey] as [CNKeyDescriptor]
        let c = try CNContactStore().unifiedMeContactWithKeys(toFetch: keys)
        var p = ContactProfile()
        p.givenName = c.givenName; p.familyName = c.familyName; p.company = c.organizationName; p.jobTitle = c.jobTitle
        if let a = (c.postalAddresses.first { $0.label == CNLabelHome } ?? c.postalAddresses.first)?.value {
            (p.street, p.houseNumber) = ContactProfile.splitStreet(a.street.replacingOccurrences(of: "\n", with: " "))
            p.postalCode = a.postalCode; p.city = a.city; p.country = a.country
        }
        p.email = (c.emailAddresses.first?.value as String?) ?? ""
        let mobile = c.phoneNumbers.first { [CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone].contains($0.label) }
        p.mobile = mobile?.value.stringValue ?? ""
        p.phone = c.phoneNumbers.first { $0 !== mobile }?.value.stringValue ?? ""
        if let b = c.birthday, b.year != nil, let date = Calendar(identifier: .gregorian).date(from: b) {
            p.birthday = date.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year())
        }
        return p
    }
}

/// Lives on the canvas and never takes the keyboard away from the field being typed in.
private final class PassiveHost<Content: View>: NSHostingView<Content> {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct SuggestionList: View {
    let items: [(key: ContactKey, value: String)]
    let notice: String?
    let pick: (String) -> Void
    let useCard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items, id: \.key) { item in
                Button { pick(item.value) } label: {
                    HStack(spacing: 14) {
                        Text(item.value).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(LocalizedStringKey(item.key.title)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if items.isEmpty {
                Button("Use My Contact Card", systemImage: "person.crop.circle", action: useCard).buttonStyle(.borderless).padding(.horizontal, 8)
                if let notice { Text(notice).font(.caption).foregroundStyle(.secondary).frame(width: 220, alignment: .leading).padding(.horizontal, 8) }
            }
        }
        .padding(6)
        .frame(minWidth: 200, maxWidth: 320, alignment: .leading)
        .panelGlass(in: .rect(cornerRadius: 12))
        .fixedSize()
    }
}

/// Context bar of the Fill Form tool.
struct FillBar: View {
    let ws: Workspace
    @State private var showDetails = false

    var body: some View {
        let forms = ws.forms
        HStack(spacing: 12) {
            Group {
                if let n = forms.fieldCount { Text(n == 0 ? "No fields on this page" : "\(plural(n, "field"))") }
                else { Text("Looking for fields…") }
            }
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button("Fill All From My Details", systemImage: "wand.and.sparkles") {
                if forms.profile.isEmpty { showDetails = true } else { Task { await forms.fillAll() } }
            }
            Button("My Details…", systemImage: "person.crop.circle") { showDetails = true }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .panelGlass(in: .capsule)
        .onAppear { forms.analyze() }
        .sheet(isPresented: $showDetails) { DetailsSheet(forms: forms) }
    }
}

struct DetailsSheet: View {
    let forms: FormFill
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ContactProfile()
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("My Details").font(.headline)
            Text("Used to fill forms. What you type is stored on this Mac only; your contact card is never copied to disk.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(ContactProfile.fields, id: \.1) { path, title in
                    GridRow {
                        Text(LocalizedStringKey(title)).gridColumnAlignment(.trailing)
                        TextField(title, text: $draft[dynamicMember: path], prompt: Text(forms.card[keyPath: path]))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                }
            }
            if let text = error ?? forms.notice { Text(text).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if forms.usesCard { Button("Stop Using Contact Card") { forms.forgetCard() } }
                else { Button("Use My Contact Card", systemImage: "person.crop.circle") { Task { await forms.useContactCard() } } }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    do { try draft.save(); forms.typed = draft; dismiss() }
                    catch { self.error = String(localized: "Your details could not be saved.") }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 420)
        .onAppear { draft = forms.typed }
    }
}
