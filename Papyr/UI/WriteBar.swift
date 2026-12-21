import SwiftUI
import UniformTypeIdentifiers

/// Look of the text at the insertion point, as shown in the Write bar.
struct WriteStyle: Equatable {
    enum Mark { case bold, italic, underline }

    var font = NSFont.systemFont(ofSize: 12)
    var color = NSColor.black
    var underline = false, list = false
    var alignment = NSTextAlignment.natural

    init() {}

    @MainActor init(_ view: NSTextView) {
        let at = view.selectedRange()
        let attrs = at.length > 0 ? view.textStorage?.attributes(at: at.location, effectiveRange: nil) ?? [:] : view.typingAttributes
        font = attrs[.font] as? NSFont ?? font
        color = attrs[.foregroundColor] as? NSColor ?? .black
        underline = (attrs[.underlineStyle] as? Int ?? 0) != 0
        let p = attrs[.paragraphStyle] as? NSParagraphStyle
        alignment = p?.alignment ?? .natural
        list = p?.textLists.isEmpty == false
    }

    func has(_ mark: Mark) -> Bool {
        switch mark {
        case .bold: font.fontDescriptor.symbolicTraits.contains(.bold)
        case .italic: font.fontDescriptor.symbolicTraits.contains(.italic)
        case .underline: underline
        }
    }

    /// Paper of new documents (last choice; A4, or Letter where that is the norm).
    static let paperKey = "composerPaper"
    static var paper: PageTools.Paper {
        UserDefaults.standard.string(forKey: paperKey).flatMap(PageTools.Paper.named) ?? SizeMatch.defaultPaper
    }
}

/// Formatting of the selection, or of what is typed next. Every call is one undo step.
extension TextBody {
    private func restyle(_ change: ([NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any]) {
        let r = view.selectedRange()
        if r.length > 0, view.shouldChangeText(in: r, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttributes(in: r) { attrs, part, _ in storage.setAttributes(change(attrs), range: part) }
            storage.endEditing()
            view.didChangeText()
        }
        view.typingAttributes = change(view.typingAttributes)
        styleChanged()
        focus()
    }

    func setFont(_ convert: @escaping (NSFont) -> NSFont) {
        restyle { var a = $0; a[.font] = convert(a[.font] as? NSFont ?? .systemFont(ofSize: 12)); return a }
    }

    func setColor(_ c: NSColor) { restyle { var a = $0; a[.foregroundColor] = c; return a } }

    func toggle(_ mark: WriteStyle.Mark, on: Bool) {
        let fonts = NSFontManager.shared
        switch mark {
        case .bold: setFont { fonts.convert($0, toHaveTrait: on ? .boldFontMask : .unboldFontMask) }
        case .italic: setFont { fonts.convert($0, toHaveTrait: on ? .italicFontMask : .unitalicFontMask) }
        case .underline: restyle { var a = $0; a[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil; return a }
        }
    }

    private func paragraphStyle(_ change: @escaping (NSMutableParagraphStyle) -> Void) -> ([NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        { attrs in
            var a = attrs
            let p = ((a[.paragraphStyle] as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
            change(p)
            a[.paragraphStyle] = p
            return a
        }
    }

    func setAlignment(_ alignment: NSTextAlignment) {
        let style = paragraphStyle { $0.alignment = alignment }
        let r = (storage.string as NSString).paragraphRange(for: view.selectedRange())
        if r.length > 0, view.shouldChangeText(in: r, replacementString: nil) {
            storage.beginEditing()
            storage.enumerateAttributes(in: r) { attrs, part, _ in storage.setAttributes(style(attrs), range: part) }
            storage.endEditing()
            view.didChangeText()
        }
        view.typingAttributes = style(view.typingAttributes)
        styleChanged()
        focus()
    }

    private static let bullet = "\t•\t"

    /// Turns the selected paragraphs into a bulleted list or back. AppKit continues the list on Return.
    func toggleList(on: Bool) {
        let old = view.selectedRange()
        let r = (storage.string as NSString).paragraphRange(for: old)
        let disc = NSTextList(markerFormat: .disc, options: 0)
        let style = paragraphStyle {
            $0.textLists = on ? [disc] : []
            $0.headIndent = on ? 28 : 0
            $0.tabStops = on ? [NSTextTab(textAlignment: .left, location: 11), NSTextTab(textAlignment: .left, location: 28)] : NSParagraphStyle.default.tabStops
        }
        let text = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
        var starts: [Int] = r.length == 0 ? [0] : []
        (text.string as NSString).enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, part, _, _ in starts.append(part.location) }
        for at in starts.reversed() {
            let marked = (text.string as NSString).substring(from: at).hasPrefix(Self.bullet)
            if on, !marked { text.insert(NSAttributedString(string: Self.bullet, attributes: at < text.length ? text.attributes(at: at, effectiveRange: nil) : view.typingAttributes), at: at) }
            if !on, marked { text.deleteCharacters(in: NSRange(location: at, length: Self.bullet.utf16.count)) }
        }
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, part, _ in text.setAttributes(style(attrs), range: part) }
        guard view.shouldChangeText(in: r, replacementString: text.string) else { return }
        storage.replaceCharacters(in: r, with: text)
        view.didChangeText()
        let end = r.location + text.length - (text.string.hasSuffix("\n") ? 1 : 0)
        view.setSelectedRange(old.length == 0 ? NSRange(location: min(max(old.location + text.length - r.length, r.location), max(end, r.location)), length: 0)
                                              : NSRange(location: r.location, length: text.length))
        view.typingAttributes = style(view.typingAttributes)
        styleChanged()
        focus()
    }

    func openTextFile(failed: @escaping (Error) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rtf, .rtfd, .plainText, .html, UTType(filenameExtension: "docx"), UTType(filenameExtension: "doc")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let local = try await CloudFile.materialize(url)
                setText(try NSAttributedString(url: local, options: [:], documentAttributes: nil))
                focus()
            } catch { failed(error) }
        }
    }
}

/// Options of the Write tool.
struct WriteBar: View {
    let ws: Workspace
    @AppStorage(WriteStyle.paperKey) private var paper = SizeMatch.defaultPaper.name

    private var style: WriteStyle { ws.writeStyle }

    var body: some View {
        WrapRow(spacing: 10) {
            Menu {
                ForEach(ContextBar.textFamilies(style.font), id: \.self) { fam in
                    Button(fam) { ws.body?.setFont { NSFontManager.shared.convert($0, toFamily: fam) } }
                }
                Divider()
                Button("Show Fonts…") { ws.body?.focus(); NSFontManager.shared.orderFrontFontPanel(nil) }
            } label: { Text(familyName).lineLimit(1) }
                .menuStyle(.borderlessButton).fixedSize().help("Font")
            HStack(spacing: 4) {
                Text("\(Int(style.font.pointSize.rounded()))").font(.callout).monospacedDigit().frame(minWidth: 20, alignment: .trailing)
                Stepper("Size", value: Binding(get: { style.font.pointSize }, set: { v in ws.body?.setFont { NSFontManager.shared.convert($0, toSize: v) } }), in: 4...144)
                    .labelsHidden().help("Size")
            }
            HStack(spacing: 2) {
                mark(.bold, "bold", "Bold"); mark(.italic, "italic", "Italic"); mark(.underline, "underline", "Underline")
            }
            ColorPicker("Text Color", selection: Binding(get: { Color(nsColor: style.color) }, set: { ws.body?.setColor(NSColor($0)) }), supportsOpacity: false)
                .labelsHidden().help("Text Color")
            Picker("Alignment", selection: Binding(get: { style.alignment == .natural ? .left : style.alignment }, set: { ws.body?.setAlignment($0) })) {
                Image(systemName: "text.alignleft").accessibilityLabel("Align Left").tag(NSTextAlignment.left)
                Image(systemName: "text.aligncenter").accessibilityLabel("Center").tag(NSTextAlignment.center)
                Image(systemName: "text.alignright").accessibilityLabel("Align Right").tag(NSTextAlignment.right)
                Image(systemName: "text.justify").accessibilityLabel("Justify").tag(NSTextAlignment.justified)
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden().help("Alignment")
            Toggle(isOn: Binding(get: { style.list }, set: { ws.body?.toggleList(on: $0) })) { Image(systemName: "list.bullet") }
                .toggleStyle(.button).controlSize(.small).help("Bulleted List").accessibilityLabel("Bulleted List")
            Picker("Page Size", selection: Binding(get: { ws.body?.paper.name ?? paper }, set: { name in
                paper = name
                if let p = PageTools.Paper.named(name) { ws.body?.setPaper(p) }
            })) {
                ForEach(SizeMatch.papers, id: \.name) { Text($0.name).tag($0.name) }
            }
            .pickerStyle(.menu).fixedSize().labelsHidden().help("Page Size")
            Button { ws.body?.openTextFile { ws.show($0.localizedDescription) } } label: { Image(systemName: "doc.text") }
                .buttonStyle(.borderless).help("Open Text File…").accessibilityLabel("Open Text File…")
            if ws.hasSelectedAnnotation {
                Button("Delete", systemImage: "trash", role: .destructive) { ws.canvas?.deleteSelection() }
            }
        }
        .contextGlass()
    }

    /// The system font hides behind a private family name.
    private var familyName: String {
        let name = style.font.familyName ?? style.font.fontName
        return name.hasPrefix(".") ? String(localized: "System") : name
    }

    private func mark(_ m: WriteStyle.Mark, _ symbol: String, _ title: LocalizedStringKey) -> some View {
        Toggle(isOn: Binding(get: { style.has(m) }, set: { ws.body?.toggle(m, on: $0) })) { Image(systemName: symbol) }
            .toggleStyle(.button).controlSize(.small).help(title).accessibilityLabel(title)
    }
}
