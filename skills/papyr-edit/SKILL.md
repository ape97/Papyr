---
name: papyr-edit
description: Change text that is already on a PDF page, add notes or highlights, fill form fields and place a saved signature with the Papyr MCP server. Use when the user wants to correct, annotate, fill in or sign a PDF.
---

# Edit, fill and sign

Every step writes a new file and returns its path in `output`. Continue with that path. Without `output` the name is
`<name> (edited).pdf`; if that exists already the tool refuses: pass another `output`.

## Change text on a page

1. List the lines of the page (here page 1):

```text
text_list_lines {"path": "/path/to/report.pdf", "page": 1}
```

   Expected: `lines` with `line`, `text`, `rect`, `font`, `size`.

2. Replace a part of a line. `match` is the old words exactly as listed, `text` the new words:

```text
text_replace {"path": "/path/to/report.pdf", "page": 1, "match": "2025", "text": "2026"}
```

   Expected: `output` ending in `(edited).pdf` and `new_text` with the whole new line.

3. To replace a whole line, give its number and `scope` `line`:

```text
text_replace {"path": "/path/to/report (edited).pdf", "page": 1, "line": 2, "text": "Total 150 EUR", "scope": "line", "output": "/path/to/report v2.pdf"}
```

4. Check:

```text
pdf_render_page {"path": "/path/to/report v2.pdf", "page": 1}
```

The old words are only covered and can still be extracted. If they are secret, use the skill `papyr-redact`.

Errors: "was not found on page" means wrong words or wrong page: run `pdf_search`. "does not exist: the page has N text
lines" means the line number is wrong: run `text_list_lines` again.

## Highlight, underline, note, text box

```text
annotate_add {"path": "/path/to/report.pdf", "kind": "highlight", "page": 1, "match": "Total", "output": "/path/to/report marked.pdf"}
annotate_add {"path": "/path/to/report marked.pdf", "kind": "note", "page": 1, "point": [400, 700], "text": "Please check", "output": "/path/to/report noted.pdf"}
annotate_add {"path": "/path/to/report noted.pdf", "kind": "text_box", "page": 1, "rect": [70, 500, 250, 40], "text": "Approved", "output": "/path/to/report approved.pdf"}
```

`kind` is one of `text_box`, `highlight`, `underline`, `strikeout`, `note`, `rectangle`, `ellipse`, `line`, `arrow`,
`ink`. Expected: `added` (number of marks) and `rects`.

## Fill a form

1. Get the field names. Never invent them.

```text
form_list {"path": "/path/to/form.pdf"}
```

2. Fill: text fields take a string, checkboxes `true` or `false`, radio buttons and lists one of their `options`.

```text
form_fill {"path": "/path/to/form.pdf", "values": {"full_name": "Ada Lovelace", "agree": true}}
```

3. Check that the values are there:

```text
form_list {"path": "/path/to/form (edited).pdf"}
```

Add `"flatten": true` only if the user wants the fields to be no longer editable. A form without fields (`count` 0):
write with `annotate_add`, `kind` `text_box`, at positions taken from `text_list_lines`.

## Sign

1. See which signatures the user saved in the Papyr app:

```text
signature_list {}
```

   No signatures: tell the user to create one in Papyr (Sign tool). Do not draw one yourself.

2. Place it. `center` is the middle of the signature; put it above the name or signature line:

```text
signature_add {"path": "/path/to/report.pdf", "name": "Signature", "page": 1, "center": [420, 120], "output": "/path/to/report signed.pdf"}
```

3. Render the page and check the position. To correct it, call `signature_add` again **on the original input** with
   another `center` and `"overwrite": true` for the same output.

A signature is a picture, not a certificate-based digital signature. Say so if it matters.
