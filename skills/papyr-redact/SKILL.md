---
name: papyr-redact
description: Permanently remove names, numbers or other secrets from a PDF with the Papyr MCP server and verify that they are gone. Use for redacting, blacking out, anonymising or deleting sensitive content before sharing a file.
---

# Redact safely

Only `redact` removes content. `text_replace`, `pages_crop`, boxes and highlights leave it in the file.

## Steps

1. Find every occurrence first. Check spelling variants (with and without spaces, short forms) with one search each:

```text
pdf_search {"path": "/path/to/report.pdf", "query": "Jane Doe"}
pdf_search {"path": "/path/to/report.pdf", "query": "Account [0-9 ]+", "regex": true}
```

   Expected: `count` and `matches` with `page` and `rect`. `count` 0 for something the user expects: look at the page
   (`pdf_render_page`) and tell the user, do not report success.

2. Redact. Each call takes one `query` (and/or `areas`); for the next secret call it again **on the previous output**:

```text
redact {"path": "/path/to/report.pdf", "query": "Jane Doe"}
redact {"path": "/path/to/report (redacted).pdf", "query": "Account [0-9 ]+", "regex": true, "output": "/path/to/report clean.pdf"}
```

   Expected: `matches` greater than 0 and `metadata_cleared: true`. A plain-text query also reports `verified_gone: true`
   (a `regex` query does not: step 4 is the check).

3. Pictures, signatures or handwriting cannot be found by text. Black out an area (points, origin bottom-left):

```text
redact {"path": "/path/to/report clean.pdf", "areas": [{"page": 1, "rect": [60, 410, 200, 30]}], "output": "/path/to/report final.pdf"}
```

4. Verify on the final file. Every search must return `count` 0, and the page must look right:

```text
pdf_search {"path": "/path/to/report final.pdf", "query": "Jane Doe"}
pdf_search {"path": "/path/to/report final.pdf", "query": "Account [0-9 ]+", "regex": true}
pdf_render_page {"path": "/path/to/report final.pdf", "page": 1}
```

5. Report: which file is safe to share (the final `output`), how many matches were removed, and that the input and the
   in-between files still contain the secrets.

## Good to know

- Redacted pages become images with a searchable text layer; links and form fields on those pages are lost.
- Document properties are removed, too. The file name is not: check that it holds no secret.
- Errors: "Pass 'query' and/or 'areas'" means neither was given. If nothing is written, read the message and do not
  fall back to `text_replace`.
