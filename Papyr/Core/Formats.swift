import Foundation
import UniformTypeIdentifiers

/// Every file kind Papyr opens, in one place (open panel, drops, Info.plist mirror in project.yml).
enum Formats {
    enum Kind { case pdf, svg, postScript, table, epub, iwork(IWork), rtfd, image, text }

    static let identifiers = [
        "com.adobe.postscript", "com.adobe.encapsulated-postscript", "public.svg-image", "org.idpf.epub-container",
        "public.comma-separated-values-text", "public.tab-separated-values-text",
        "com.apple.iwork.pages.sffpages", "com.apple.iwork.numbers.sffnumbers", "com.apple.iwork.keynote.sffkey",
        "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "org.oasis-open.opendocument.text",
        "net.daringfireball.markdown", "public.rtfd", "com.apple.rtfd", "org.webmproject.webp", "public.avif",
        "public.heic", "public.heif", "com.microsoft.bmp", "com.compuserve.gif", "public.tiff", "public.jpeg", "public.png",
    ]
    static let extensions = ["md", "markdown", "pages", "numbers", "key", "csv", "tsv", "epub", "svg", "rtfd", "eps", "ps",
                             "webp", "avif", "heic", "bmp", "gif", "tif", "tiff", "docx", "doc", "odt"]

    /// What the open panels accept.
    static var readable: [UTType] {
        var t: [UTType] = [.pdf, .image, .rtf, .rtfd, .plainText, .html, .commaSeparatedText, .tabSeparatedText, .svg, .epub]
        t += identifiers.compactMap { UTType($0) }
        t += extensions.compactMap { UTType(filenameExtension: $0) }
        var seen = Set<String>()
        return t.filter { seen.insert($0.identifier).inserted }
    }

    static func kind(of type: UTType) -> Kind {
        let ext = type.preferredFilenameExtension?.lowercased() ?? ""
        if type.conforms(to: .pdf) { return .pdf }
        if type.identifier == "public.svg-image" || ext == "svg" || ext == "svgz" { return .svg }
        let postScript = ["com.adobe.postscript", "com.adobe.encapsulated-postscript"].compactMap { UTType($0) }
        if postScript.contains(where: { type.conforms(to: $0) }) || ["ps", "eps"].contains(ext) { return .postScript }
        if type.conforms(to: .commaSeparatedText) || type.conforms(to: .tabSeparatedText) || ["csv", "tsv"].contains(ext) { return .table }
        if type.conforms(to: .epub) || ext == "epub" { return .epub }
        switch type.identifier {
        case "com.apple.iwork.numbers.sffnumbers": return .iwork(.numbers)
        case "com.apple.iwork.keynote.sffkey": return .iwork(.keynote)
        case "com.apple.iwork.pages.sffpages": return .iwork(.pages)
        default: break
        }
        switch ext {
        case "numbers": return .iwork(.numbers)
        case "key": return .iwork(.keynote)
        case "pages": return .iwork(.pages)
        default: break
        }
        if type.conforms(to: .rtfd) { return .rtfd }
        if type.conforms(to: .image) { return .image }
        return .text
    }
}
