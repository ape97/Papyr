import Foundation

/// What a small model needs to pick and call the right tool: the server instructions, "when (not) to use" notes and one
/// example call per tool. scripts/mcp_skills.py runs every example against generated files.
enum Guide {
    static let instructions = """
        Papyr reads and edits PDF files on this Mac.

        Basics
        - 'path' must be an absolute path (or start with ~/). Never invent file names; ask the user if unsure.
        - Pages are numbered from 1 (first page = 1).
        - Coordinates and sizes are PDF points (72 per inch), origin at the BOTTOM-LEFT of the unrotated page, y grows upwards. \
        A rect is [x, y, width, height]. Do not guess coordinates: take them from pdf_search, text_list_lines or pdf_info.
        - Input files are never changed. A writing tool creates a new file and returns its path in 'output'. Use that path for \
        the next step. Keep 'overwrite' false unless the user asked to replace a file.
        - A result with isError true says what to change; fix the arguments instead of repeating the same call.

        Workflows
        1. Understand a file: pdf_info, then pdf_get_text (scans are recognised automatically).
        2. Find something: pdf_search (returns page and rect).
        3. Change existing text: text_list_lines, then text_replace with 'match'.
        4. Remove secrets: redact with 'query', then pdf_search on the output must return 0 matches.
        5. Fill a form: form_list, then form_fill with the exact field names.
        6. Sign: signature_list, then signature_add.
        7. Combine, split, reorder: pages_merge, pdf_split, pages_move, pages_delete, pages_extract, pages_rotate.
        8. Check the result: pdf_info and pdf_render_page on the 'output' file.

        Safety
        - Only 'redact' removes content. text_replace, text_move, pages_crop, annotations and boxes only cover or hide it.
        - Passwords come from the user; never invent, store or repeat them.
        - After writing, verify before you report success.
        """

    /// When to use a tool and when another one fits better.
    static let notes: [String: String] = [
        "pdf_info": "Start here for an unknown file. It returns no page text; use pdf_get_text for that.",
        "pdf_get_text": "For reading. To find one word and its position use pdf_search.",
        "pdf_search": "Use before redact or annotate_add to see what will be hit. 'query' is plain text unless regex is true.",
        "pdf_render_page": "For looking at a page. It writes no file; use export_images to save pictures.",
        "pdf_ocr": "Only needed to save a searchable file; pdf_get_text already recognises scans on its own.",
        "text_replace": "Changes visible text but the old text stays in the file. To remove a secret use redact.",
        "text_move": "Moves one text line. For a picture or a whole block use region_move.",
        "region_move": "Moves an area as a picture. For one line of text use text_move.",
        "redact": "The only tool that really removes content. Cannot be undone in the output; the input stays unchanged.",
        "annotate_add": "Adds marks on top; covers nothing permanently. Not a way to remove text (use redact).",
        "image_add": "For pictures and logos. For a saved signature use signature_add.",
        "signature_add": "Needs a signature the user saved in the Papyr app; see signature_list.",
        "form_fill": "Only for real form fields (see form_list). Without fields use annotate_add kind text_box.",
        "pages_crop": "Hides the margins only; the content stays in the file.",
        "pages_extract": "Keeps the selected pages in one new file. For several files use pdf_split.",
        "pages_delete": "Lists the pages to remove, not the pages to keep (pages_extract keeps).",
        "pages_split": "Older and simpler; prefer pdf_split.",
        "pdf_split": "Pass exactly one of every, ranges, odd_even, max_mb, bookmarks.",
        "pages_merge": "Order of 'inputs' is the page order. To add pages in the middle use pages_insert.",
        "pdf_flatten": "Keeps text as text. pdf_rasterize turns pages into pictures.",
        "pdf_rasterize": "Makes pages into pictures (bigger files). To only lock form values use pdf_flatten.",
        "compare_pages": "Visual score for one page pair. For a whole document and word changes use pdf_compare.",
        "pdf_compare": "For two versions of a document. For one page pair use compare_pages.",
        "outline_generate": "Only proposes bookmarks and writes nothing; save them with outline_set.",
        "metadata_strip": "Removes document properties, not page content.",
        "reduce_size": "Helps with picture-heavy files; output is null when nothing would get smaller.",
    ]

    /// One valid call per tool (arguments as JSON).
    static let examples: [String: String] = [
        "pdf_info": #"{"path": "/path/to/report.pdf"}"#,
        "pdf_get_text": #"{"path": "/path/to/report.pdf", "pages": "1-2"}"#,
        "pdf_search": #"{"path": "/path/to/report.pdf", "query": "Total"}"#,
        "pdf_render_page": #"{"path": "/path/to/report.pdf", "page": 1}"#,
        "pdf_ocr": #"{"path": "/path/to/scan.pdf"}"#,
        "text_list_lines": #"{"path": "/path/to/report.pdf", "page": 1}"#,
        "library_search": #"{"query": "invoice", "limit": 5}"#,
        "compare_pages": #"{"path": "/path/to/report.pdf", "page": 1, "other_path": "/path/to/report-v2.pdf"}"#,
        "pages_rotate": #"{"path": "/path/to/report.pdf", "pages": "2", "degrees": 90}"#,
        "pages_delete": #"{"path": "/path/to/report.pdf", "pages": "2"}"#,
        "pages_move": #"{"path": "/path/to/report.pdf", "pages": "3", "before": 1}"#,
        "pages_extract": #"{"path": "/path/to/report.pdf", "pages": "1-2"}"#,
        "pages_crop": #"{"path": "/path/to/report.pdf", "margins": {"top": 36, "bottom": 36}}"#,
        "pages_insert": #"{"path": "/path/to/report.pdf", "source": "/path/to/photo.png", "after": 0}"#,
        "pages_merge": #"{"inputs": ["/path/to/report.pdf", "/path/to/photo.png"]}"#,
        "pages_split": #"{"path": "/path/to/report.pdf", "every": 1}"#,
        "convert_to_pdf": #"{"path": "/path/to/notes.md"}"#,
        "export_images": #"{"path": "/path/to/report.pdf", "pages": "1", "format": "png"}"#,
        "reduce_size": #"{"path": "/path/to/scan.pdf"}"#,
        "pdf_page_sizes": #"{"path": "/path/to/report.pdf"}"#,
        "pages_resize": #"{"path": "/path/to/report.pdf", "size": "A4"}"#,
        "pages_stamp": #"{"path": "/path/to/report.pdf", "footer_center": "Page {page} of {pages}"}"#,
        "pdf_watermark": #"{"path": "/path/to/report.pdf", "text": "DRAFT", "opacity": 0.2}"#,
        "pages_nup": #"{"path": "/path/to/report.pdf", "per_sheet": 2}"#,
        "pages_booklet": #"{"path": "/path/to/report.pdf"}"#,
        "pages_halve": #"{"path": "/path/to/report.pdf", "cut": "vertical"}"#,
        "pages_remove_blank": #"{"path": "/path/to/report.pdf", "dry_run": true}"#,
        "pdf_split": #"{"path": "/path/to/report.pdf", "ranges": ["1", "2-"]}"#,
        "pdf_extract_images": #"{"path": "/path/to/scan.pdf"}"#,
        "annotate_add": #"{"path": "/path/to/report.pdf", "kind": "highlight", "page": 1, "match": "Total"}"#,
        "image_add": #"{"path": "/path/to/report.pdf", "image": "/path/to/photo.png", "page": 1, "center": [300, 200], "width": 120}"#,
        "text_replace": #"{"path": "/path/to/report.pdf", "page": 1, "match": "2025", "text": "2026"}"#,
        "text_move": #"{"path": "/path/to/report.pdf", "page": 1, "match": "Kind regards", "by": [0, -20]}"#,
        "region_move": #"{"path": "/path/to/report.pdf", "page": 1, "rect": [60, 600, 260, 50], "dx": 0, "dy": -250}"#,
        "redact": #"{"path": "/path/to/report.pdf", "query": "Jane Doe"}"#,
        "signature_list": #"{}"#,
        "signature_add": #"{"path": "/path/to/report.pdf", "name": "Signature", "page": 1, "center": [420, 120]}"#,
        "form_list": #"{"path": "/path/to/form.pdf"}"#,
        "form_fill": #"{"path": "/path/to/form.pdf", "values": {"full_name": "Ada Lovelace", "agree": true}}"#,
        "protect": #"{"path": "/path/to/report.pdf", "user_password": "correct-horse-42"}"#,
        "unprotect": #"{"path": "/path/to/locked.pdf", "password": "correct-horse-42"}"#,
        "metadata_get": #"{"path": "/path/to/report.pdf"}"#,
        "metadata_set": #"{"path": "/path/to/report.pdf", "title": "Q3 report"}"#,
        "metadata_strip": #"{"path": "/path/to/report.pdf"}"#,
        "pdf_compare": #"{"path": "/path/to/report.pdf", "other_path": "/path/to/report-v2.pdf"}"#,
        "outline_get": #"{"path": "/path/to/report.pdf"}"#,
        "outline_set": #"{"path": "/path/to/report.pdf", "entries": [{"title": "Intro", "page": 1}]}"#,
        "outline_generate": #"{"path": "/path/to/report.pdf"}"#,
        "pages_deskew": #"{"path": "/path/to/scan.pdf", "dry_run": true}"#,
        "pdf_colors": #"{"path": "/path/to/report.pdf", "mode": "grayscale"}"#,
        "pdf_flatten": #"{"path": "/path/to/form.pdf", "scope": "forms"}"#,
        "pdf_rasterize": #"{"path": "/path/to/report.pdf", "dpi": 100}"#,
        "pdf_overlay": #"{"path": "/path/to/report.pdf", "overlay_path": "/path/to/letterhead.pdf"}"#,
        "pages_poster": #"{"path": "/path/to/report.pdf", "page": 1, "columns": 2, "rows": 2}"#,
    ]

    static func describe(_ name: String, _ description: String) -> String {
        [description, notes[name], examples[name].map { "Example: " + $0 }].compactMap { $0 }.joined(separator: " ")
    }
}
