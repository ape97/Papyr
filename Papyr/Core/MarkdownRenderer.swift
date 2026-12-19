import AppKit

/// Maps Markdown (Foundation's parser) onto an attributed string for the PDF layout. Colors are fixed: the PDF is always light.
enum MarkdownRenderer {
    private static let bodySize: CGFloat = 11
    private static let headerSizes: [CGFloat] = [22, 19, 16, 14, 12.5, 11.5]
    private static let codeBackground = NSColor(white: 0.93, alpha: 1)
    private static let quoteColor = NSColor(white: 0.35, alpha: 1)
    private static let linkColor = NSColor(calibratedRed: 0.0, green: 0.2, blue: 0.85, alpha: 1)

    /// One block-level element collected from the run stream.
    private struct Block {
        var components: [PresentationIntent.Kind]
        var text = NSMutableAttributedString()
        var lastCell: Int?
    }

    static func attributedString(from markdown: String) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return NSAttributedString(string: markdown, attributes: [.font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.black])
        }
        var blocks: [(key: Int, block: Block)] = []
        for run in parsed.runs {
            let comps = run.presentationIntent?.components ?? []
            let types = comps.map(\.kind)
            // Table rows form one block; cells are tab separated.
            var key = comps.first?.identity ?? -1
            var cell: Int?
            for c in comps {
                if case .tableRow = c.kind { key = c.identity }
                if case .tableCell = c.kind { cell = c.identity }
            }
            if blocks.last?.key != key || blocks.isEmpty { blocks.append((key, Block(components: types))) }
            var current = blocks.removeLast()
            if let cell, let last = current.block.lastCell, last != cell { current.block.text.append(NSAttributedString(string: "\t")) }
            if let cell { current.block.lastCell = cell }
            current.block.text.append(inline(String(parsed[run.range].characters), run: run, block: types))
            blocks.append(current)
        }
        let out = NSMutableAttributedString()
        for (_, block) in blocks { append(block, to: out) }
        return out
    }

    // MARK: Inline

    private static func inline(_ text: String, run: AttributedString.Runs.Run, block: [PresentationIntent.Kind]) -> NSAttributedString {
        var font = baseFont(for: block)
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: block.contains(.blockQuote) ? quoteColor : NSColor.black]
        let manager = NSFontManager.shared
        if let intent = run.inlinePresentationIntent {
            if intent.contains(.stronglyEmphasized) { font = manager.convert(font, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { font = manager.convert(font, toHaveTrait: .italicFontMask) }
            if intent.contains(.code) {
                font = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
                attrs[.backgroundColor] = codeBackground
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        }
        if let link = run.link {
            attrs[.link] = link
            attrs[.foregroundColor] = linkColor
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        attrs[.font] = font
        return NSAttributedString(string: text, attributes: attrs)
    }

    private static func baseFont(for block: [PresentationIntent.Kind]) -> NSFont {
        for kind in block {
            switch kind {
            case .header(let level):
                let size = headerSizes[min(max(level, 1), 6) - 1]
                return NSFont.systemFont(ofSize: size, weight: .bold)
            case .codeBlock:
                return NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
            default: break
            }
        }
        return NSFont.systemFont(ofSize: bodySize)
    }

    // MARK: Blocks

    private static func append(_ block: Block, to out: NSMutableAttributedString) {
        let kinds = block.components
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 7
        style.lineSpacing = 1.5
        var prefix = ""
        var text = block.text
        var isHeader = false, isRule = false, isCode = false

        // List depth and numbering come from the enclosing list items.
        var depth = 0
        var ordinal: Int?
        var ordered = false
        for kind in kinds {
            switch kind {
            case .orderedList: depth += 1; ordered = true
            case .unorderedList: depth += 1
            case .listItem(let o): if ordinal == nil { ordinal = o }
            case .header: isHeader = true
            case .thematicBreak: isRule = true
            case .codeBlock: isCode = true
            default: break
            }
        }
        // Items of nested lists report the outermost list kind last; use the innermost list for the marker.
        if let innermost = kinds.first(where: { if case .orderedList = $0 { return true }; if case .unorderedList = $0 { return true }; return false }) {
            if case .orderedList = innermost { ordered = true } else { ordered = false }
        }

        if isRule {
            text = NSMutableAttributedString(string: String(repeating: "\u{2500}", count: 56), attributes: [
                .font: NSFont.systemFont(ofSize: 8), .foregroundColor: NSColor(white: 0.6, alpha: 1),
            ])
            style.paragraphSpacing = 9
        }
        if isHeader {
            style.paragraphSpacing = 6
            style.paragraphSpacingBefore = 8
        }
        if isCode {
            style.paragraphSpacing = 9
            style.lineSpacing = 0
            style.firstLineHeadIndent = 6; style.headIndent = 6
            let whole = NSRange(location: 0, length: text.length)
            text.addAttribute(.backgroundColor, value: codeBackground, range: whole)
            if text.string.hasSuffix("\n") { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        }
        var indent: CGFloat = 0
        if depth > 0 {
            indent = 20 * CGFloat(depth)
            // En space instead of a tab: PDFKit drops repeated letters ("bullet" → "bulet") in text that follows a tab glyph.
            prefix = ordered ? "\(ordinal ?? 1).\u{2002}" : "\u{2022}\u{2002}"
            let markerWidth = (prefix as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
            style.firstLineHeadIndent = max(indent - markerWidth, 0)
            style.headIndent = indent
            style.paragraphSpacing = 3
        }
        if kinds.contains(.blockQuote) {
            let quoteIndent = 16 * CGFloat(kinds.filter { $0 == .blockQuote }.count)
            style.firstLineHeadIndent += quoteIndent
            style.headIndent += quoteIndent
        }
        if kinds.contains(where: { if case .tableRow = $0 { return true }; return false }) {
            style.tabStops = (1..<8).map { NSTextTab(textAlignment: .left, location: CGFloat($0) * 90) }
            style.paragraphSpacing = 2
        }

        let piece = NSMutableAttributedString()
        if !prefix.isEmpty {
            piece.append(NSAttributedString(string: prefix, attributes: [.font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.black]))
        }
        piece.append(text)
        piece.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.black]))
        piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
        out.append(piece)
    }
}
