import AppKit
import PDFKit

/// Checks for the writing window's pure logic (pagination, draft storage).
@MainActor
enum SelfTestComposer {
    static func run(_ check: (Bool, String) -> Void) {
        let long = NSAttributedString(string: String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 600),
                                      attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let doc = TextPaginator.document(from: long)
        check(doc.pageCount > 1, "paginator: long text spans several pages (\(doc.pageCount))")
        check(doc.string?.contains("quick brown fox") == true, "paginator: text is extractable")
        check(TextPaginator.document(from: NSAttributedString()).pageCount == 1, "paginator: empty text gives one blank page")

        let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let attachment = NSTextAttachment()
        attachment.image = image
        let mixed = NSMutableAttributedString(string: "Before image\n")
        mixed.append(NSAttributedString(attachment: attachment))
        mixed.append(NSAttributedString(string: "\nAfter image"))
        check(TextPaginator.document(from: mixed).pageCount >= 1, "paginator: image attachment yields a page")

        let big = NSAttributedString(string: String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 10800),
                                     attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let start = Date()
        let bigDoc = TextPaginator.document(from: big)
        let seconds = Date().timeIntervalSince(start)
        check(bigDoc.pageCount >= 150 && seconds < 3, "paginator: \(bigDoc.pageCount) pages in \(String(format: "%.2f", seconds)) s")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = ComposerDraft(folder: folder)
        check(draft.load() == nil, "draft: nothing stored initially")
        let rich = NSMutableAttributedString(string: "Draft text ", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        rich.append(NSAttributedString(string: "bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        draft.save(rich)
        let loaded = draft.load()
        check(loaded?.string == "Draft text bold", "draft: text round trip")
        check((loaded?.attribute(.font, at: 11, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true, "draft: formatting round trip")
        draft.clear()
        check(draft.load() == nil, "draft: cleared")
    }
}
