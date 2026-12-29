---
name: papyr
description: Work with PDF files through the Papyr MCP server (tools such as pdf_info, pdf_get_text, text_replace, redact). Use for any task that reads, changes, signs, fills, combines, scans or converts a PDF. Start here.
---

# Papyr PDF tools

## Before you start

1. Check that the tools of the `papyr` MCP server are available (for example `pdf_info`). If not, tell the user to
   install the server (project README, section "For AI agents"). Do not try another way of editing the PDF.
2. You need the absolute path of the file (or `~/…`). If you do not know it, ask the user, or search:

```text
library_search {"query": "invoice", "limit": 5}
```

3. Look at the file first:

```text
pdf_info {"path": "/path/to/report.pdf"}
```

   Expected: `pages`, `encrypted`, `locked`, `form`, `outline`. If `locked` is true, ask the user for the password and
   pass it as `password` in every call.

## Pick the tool

| Task | Tool | Details |
|---|---|---|
| Read text | `pdf_get_text` | scans are recognised automatically |
| Find a word and its position | `pdf_search` | |
| Look at a page | `pdf_render_page` | returns a picture |
| Change words that are on the page | `text_list_lines`, then `text_replace` | skill `papyr-edit` |
| Add text, highlight, draw | `annotate_add` | skill `papyr-edit` |
| Fill a form | `form_list`, then `form_fill` | skill `papyr-edit` |
| Sign | `signature_list`, then `signature_add` | skill `papyr-edit` |
| Remove secrets for good | `redact` | skill `papyr-redact` |
| Scans, OCR, convert to or from PDF | `pdf_ocr`, `convert_to_pdf`, `export_images` | skill `papyr-scans` |
| Combine, split, reorder, rotate, compare | `pages_merge`, `pdf_split`, `pdf_compare` | skill `papyr-pages` |
| Set or remove a password | `protect`, `unprotect` | below |
| Title, author and other properties | `metadata_get`, `metadata_set`, `metadata_strip` | below |

## Rules

1. Pages are numbered from 1.
2. Coordinates are points, origin bottom-left, y grows upwards. A rect is `[x, y, width, height]`. Never guess them:
   copy them from `pdf_search` or `text_list_lines`.
3. The input file is never changed. Every writing tool returns the new file in `output`. Use that path in the next step.
4. Do not set `overwrite` to true unless the user asked to replace a file.
5. On `isError`, read the message and change the arguments. Do not repeat the same call.
6. Verify before you say "done": read or render the `output` file.

## Common mistakes

- Using the input path again in the second step: the first change is then lost. Use `output`.
- Using `text_replace`, `pages_crop` or a box to hide a secret. It stays in the file. Only `redact` removes it.
- `pages_delete` takes the pages to remove; `pages_extract` takes the pages to keep.
- Counting pages from 0.

## Passwords and properties

Protect a file (the password comes from the user):

```text
protect {"path": "/path/to/report.pdf", "user_password": "correct-horse-42"}
```

Expected: `"encryption": "AES-256"` and `output` ending in `(protected).pdf`. Check: `pdf_info` on the output without a
password reports `locked: true`.

```text
pdf_info {"path": "/path/to/report (protected).pdf"}
unprotect {"path": "/path/to/report (protected).pdf", "password": "correct-horse-42"}
```

Properties:

```text
metadata_set {"path": "/path/to/report.pdf", "title": "Q3 report"}
metadata_get {"path": "/path/to/report (edited).pdf"}
metadata_strip {"path": "/path/to/report (edited).pdf", "output": "/path/to/report clean.pdf"}
```

Expected: `metadata_get` shows the title; `metadata_strip` returns `metadata_cleared: true`.

Full reference of all tools: `docs/MCP.md` in the Papyr repository.
