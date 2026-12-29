---
name: papyr-pages
description: Combine, split, extract, delete, reorder, rotate, resize, number and compare PDF pages with the Papyr MCP server. Use when the task is about whole pages or two versions of a document.
---

# Pages, combine, compare

Page numbers start at 1. `pages` is a range string like `"1-3,5,8-"` or a list like `[1, 4]`. Every step writes a new
file; use its `output` for the next step. After any change check the page count with `pdf_info`.

## Combine

```text
pages_merge {"inputs": ["/path/to/report.pdf", "/path/to/photo.png"], "output": "/path/to/all.pdf"}
pdf_info {"path": "/path/to/all.pdf"}
```

The order of `inputs` is the order of the pages. To put a file between existing pages use `pages_insert`
(`after` 0 means in front of page 1).

## Take apart

```text
pages_extract {"path": "/path/to/report.pdf", "pages": "1-2"}
pdf_split {"path": "/path/to/report.pdf", "ranges": ["1", "2-"]}
```

`pages_extract` makes one file with those pages. `pdf_split` makes several; give exactly one of `every`, `ranges`,
`odd_even`, `max_mb`, `bookmarks`.

## Delete, move, rotate

```text
pages_delete {"path": "/path/to/report.pdf", "pages": "2", "output": "/path/to/without 2.pdf"}
pages_move {"path": "/path/to/report.pdf", "pages": "3", "before": 1, "output": "/path/to/reordered.pdf"}
pages_rotate {"path": "/path/to/reordered.pdf", "pages": "1", "degrees": 90, "output": "/path/to/rotated.pdf"}
```

`degrees` turns clockwise; use -90 for counter-clockwise.

## Same size, page numbers, watermark

```text
pdf_page_sizes {"path": "/path/to/report.pdf"}
pages_resize {"path": "/path/to/report.pdf", "size": "A4"}
pages_stamp {"path": "/path/to/report (resized).pdf", "footer_center": "Page {page} of {pages}"}
pdf_watermark {"path": "/path/to/report.pdf", "text": "DRAFT", "opacity": 0.2}
```

## Compare two versions

```text
pdf_compare {"path": "/path/to/report.pdf", "other_path": "/path/to/report-v2.pdf"}
```

Expected: `identical`, a `summary` and per page `added` / `removed` words. `path` is the old version, `other_path` the
new one. Pages are compared by position (1 with 1), so an inserted page makes all later pages differ: say so.

## Bookmarks

```text
outline_get {"path": "/path/to/report.pdf"}
outline_set {"path": "/path/to/report.pdf", "entries": [{"title": "Invoice", "page": 1}, {"title": "Terms", "page": 3}]}
```

`outline_set` replaces all bookmarks. `outline_generate` suggests entries from the headings.
