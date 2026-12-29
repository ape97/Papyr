---
name: papyr-scans
description: Read scanned PDFs, add a searchable text layer (OCR), straighten scans, convert documents and images to PDF, export pages as images and shrink files with the Papyr MCP server.
---

# Scans and conversion

## Read a scan

`pdf_get_text` recognises pages without text on its own:

```text
pdf_get_text {"path": "/path/to/scan.pdf"}
```

Expected: `pages` with `text` and `source` `ocr`. Recognised text can contain mistakes: compare important numbers with
`pdf_render_page`.

## Make a scan searchable

1. If the scan is tilted, check and straighten it first:

```text
pages_deskew {"path": "/path/to/scan.pdf", "dry_run": true}
```

   Run again without `dry_run` if a page is listed as tilted.

2. Add the text layer and check it:

```text
pdf_ocr {"path": "/path/to/scan.pdf"}
pdf_search {"path": "/path/to/scan (OCR).pdf", "query": "Invoice"}
```

   Expected: `recognized_pages` in the first answer, `count` greater than 0 in the second.

## Convert to PDF

Images, Word, ODT, RTF, HTML, Markdown, text, CSV, EPUB, PostScript, Pages/Numbers/Keynote:

```text
convert_to_pdf {"path": "/path/to/notes.md"}
convert_to_pdf {"path": "/path/to/photo.png"}
```

Expected: `output` (`<name>.pdf` beside the input) and `pages`. Pages, Numbers and Keynote files are converted from
their built-in preview, which may show only the first page: say so. To join several files directly use `pages_merge`.

## Pages as images, pictures out of a PDF

```text
export_images {"path": "/path/to/report.pdf", "pages": "1", "format": "png", "dpi": 150}
pdf_extract_images {"path": "/path/to/scan.pdf"}
```

Expected: `files` with their paths.

## Make a file smaller

```text
reduce_size {"path": "/path/to/scan.pdf"}
```

`output: null` means it would not get smaller and nothing was written. Tell the user; do not retry.
