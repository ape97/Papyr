# Papyr MCP server

`papyr-mcp` is a small command-line program that lets AI agents (Claude Code, Claude Desktop and any other
[Model Context Protocol](https://modelcontextprotocol.io) client) work with PDFs on your Mac using Papyr's engine:
read and search text, render pages, OCR scans, rearrange pages, annotate, sign, fill forms, edit text in place,
redact for real, protect with AES-256, convert other formats to PDF and more. It runs locally, makes no network
connections of its own and never opens a window (see Safety model for HTML/EPUB).

## Install

### 1. Get the server

The [download](https://github.com/ape97/Papyr/releases/latest) already contains it. With Papyr in Applications its path is

```
/Applications/Papyr.app/Contents/Helpers/papyr-mcp
```

and it is updated together with the app. Papyr itself does not have to be running. The download is
not notarized; if macOS blocks the server, run `xattr -dr com.apple.quarantine /Applications/Papyr.app` once.

To build it yourself instead (macOS 26 or later, Xcode 26 and XcodeGen, `brew install xcodegen`):

```sh
git clone https://github.com/ape97/Papyr.git && cd Papyr
mkdir -p ~/.local/bin
cp "$(scripts/build-mcp.sh)" ~/.local/bin/papyr-mcp    # the script builds and prints the path of the binary
```

The binary has no other files. Clients need its **absolute** path; replace the path below if you built it yourself.

### 2. Add it to your client

**Claude Code** (`--scope user` makes it available in every project)

```sh
claude mcp add --scope user papyr -- /Applications/Papyr.app/Contents/Helpers/papyr-mcp
```

**Claude Desktop**: in Settings, Developer, "Edit Config" (the file is
`~/Library/Application Support/Claude/claude_desktop_config.json`), add the server, then quit and reopen the app:

```json
{
  "mcpServers": {
    "papyr": { "command": "/Applications/Papyr.app/Contents/Helpers/papyr-mcp" }
  }
}
```

**Codex**

```sh
codex mcp add papyr -- /Applications/Papyr.app/Contents/Helpers/papyr-mcp
```

or in `~/.codex/config.toml`:

```toml
[mcp_servers.papyr]
command = "/Applications/Papyr.app/Contents/Helpers/papyr-mcp"
```

**Any other MCP client**: register a local (stdio) server whose command is the binary, without arguments. Most
clients use the `mcpServers` JSON shown above.

### 3. Add the skills (optional)

The server already sends short instructions and an example for every tool. The [skills](../skills) add step-by-step
guides in the Agent Skills format, which helps smaller models. Run in the cloned repository:

```sh
mkdir -p ~/.claude/skills && cp -R skills/* ~/.claude/skills/    # Claude Code
mkdir -p ~/.agents/skills && cp -R skills/* ~/.agents/skills/    # Codex
```

| Skill | Covers |
|---|---|
| [papyr](../skills/papyr/SKILL.md) | start here: which tool for which task, rules, passwords, properties |
| [papyr-edit](../skills/papyr-edit/SKILL.md) | change text, annotate, fill forms, sign |
| [papyr-redact](../skills/papyr-redact/SKILL.md) | remove secrets for good and verify |
| [papyr-scans](../skills/papyr-scans/SKILL.md) | OCR, straighten, convert, export, shrink |
| [papyr-pages](../skills/papyr-pages/SKILL.md) | combine, split, reorder, stamp, compare, bookmarks |

## First 3 minutes

Take any PDF whose path you know, then ask your assistant, one request after the other:

1. "What is in ~/Documents/report.pdf?" It should call `pdf_info` and `pdf_get_text`.
2. "Highlight the word Total on page 1." `annotate_add` writes `report (edited).pdf` beside the original.
3. "Remove the name Jane Doe for good and prove that it is gone." `redact`, then `pdf_search` with count 0.

The original file stays as it was after all three.

## Troubleshooting

| Symptom | What to do |
|---|---|
| The client does not list the tools | Use an absolute path to the binary and restart the client. Claude Desktop logs to `~/Library/Logs/Claude/` (`mcp.log`, `mcp-server-papyr.log`). |
| Started in Terminal, nothing happens | That is normal: it waits for messages on standard input. End it with Ctrl-D. |
| "Output already exists" | Pass another `output`, or `overwrite: true` if the old file may be replaced. |
| The file is password-protected | Pass `password`. The assistant has to ask you for it. |
| "No file at …" | Check the spelling; `library_search` finds PDFs that Spotlight has indexed. |
| Files in Desktop, Documents or Downloads cannot be read | macOS controls this per app: allow the client app under System Settings, Privacy & Security, Files and Folders. |
| A small model picks the wrong tool | Install the skills and name the file with its full path. |

## Protocol

stdio, newline-delimited JSON-RPC 2.0, MCP `2025-06-18` (older clients get their own version echoed).
Methods: `initialize`, `ping`, `tools/list`, `tools/call`, `resources/list`, `resources/read` (`papyr://signatures`).
The `initialize` answer carries usage instructions, and every tool description ends with an example call.

## Conventions

- `path` is an absolute path (or `~/…`). Every tool that opens a PDF takes an optional `password`.
- Pages are numbered from 1. `pages` takes a range string (`"1-3,5,8-"`, `"all"`) or an array (`[1, 4]`); default all.
- Coordinates are PDF points in page space: origin at the bottom-left of the unrotated page, as reported by
  `pdf_info`, `pdf_search` and `text_list_lines`. A rect is `[x, y, width, height]`, a point `[x, y]`.
- Colours: `#RRGGBB`, `#RRGGBBAA` (alpha = opacity) or `black, white, red, green, blue, yellow, orange, purple, gray`.
- **Writing tools** take `output` and `overwrite`. Default output is a new file beside the input,
  `<name> (edited).pdf` (many tools use a more telling suffix, e.g. `(redacted)`, `(protected)`, `(unlocked)`, `(merged)`,
  `(resized)`, `(numbered)`, `(OCR)`; `convert_to_pdf` writes `<name>.pdf`; each tool's `output` description names its own). An existing file
  is never replaced unless `overwrite: true`; `output` must end in `.pdf`. They return `{output, pages, bytes}` plus tool-specific fields.
- Results are compact JSON in a text block (also sent as `structuredContent`); renders add a PNG image block.
- Mistakes (wrong page, bad colour, unknown field, wrong password …) come back as `isError: true` with a message
  that says what is wrong and which values are valid.

## Tools

54 tools in five groups.

### Reading

| Tool | Arguments | Example |
|---|---|---|
| `pdf_info` | path, password | `{"path": "~/Docs/a.pdf"}` → pages, sizes, version, metadata, encryption/permissions, text layer (sampled), form fields, annotations, outline. Locked files report `locked: true` without a password. |
| `pdf_get_text` | path, password, pages, ocr (`auto`/`never`/`force`), max_chars | `{"path": "/x.pdf", "pages": "1-2", "ocr": "auto"}` |
| `pdf_search` | path, password, query, regex, case_sensitive, pages, limit | `{"path": "/x.pdf", "query": "IBAN\\s*[A-Z]{2}\\d+", "regex": true}` → matches with page, rect, context |
| `pdf_render_page` | path, password, page, dpi (36–300), crop | `{"path": "/x.pdf", "page": 1, "dpi": 110}` → PNG |
| `text_list_lines` | path, password, page | `{"path": "/x.pdf", "page": 2}` → lines with rect, font, size, colour |
| `compare_pages` | path, password, page, other_path, other_password, other_page, dpi, diff_image | `{"path": "/a.pdf", "page": 1, "other_path": "/b.pdf", "diff_image": true}` → score, changed_fraction |
| `form_list` | path, password | `{"path": "/form.pdf"}` → name, type, value, options |
| `metadata_get` | path, password | `{"path": "/x.pdf"}` |
| `signature_list` | – | `{}` → names of signatures saved in Papyr |
| `library_search` | query, folder, limit | `{"query": "invoice 2024", "folder": "~/Documents"}` (Spotlight) |

### Pages and files

| Tool | Arguments | Example |
|---|---|---|
| `pages_rotate` | pages, degrees (±90/180/270) | `{"path": "/x.pdf", "pages": "2", "degrees": 90}` |
| `pages_delete` | pages | `{"path": "/x.pdf", "pages": "3-4"}` |
| `pages_move` | pages, before | `{"path": "/x.pdf", "pages": [5], "before": 1}` (page 5 becomes page 1) |
| `pages_extract` | pages | `{"path": "/x.pdf", "pages": "1-3", "output": "/out.pdf"}` |
| `pages_crop` | pages, rect or margins | `{"path": "/x.pdf", "margins": {"top": 36, "bottom": 36}}` |
| `pages_insert` | source, source_password, source_pages, after | `{"path": "/x.pdf", "source": "/scan.jpg", "after": 0}` |
| `pages_merge` | inputs (paths or `{path, password, pages}`), output, overwrite | `{"inputs": ["/a.pdf", {"path": "/b.pdf", "pages": "1"}, "/c.docx"]}` |
| `pages_split` | every or ranges, output_dir, overwrite | `{"path": "/x.pdf", "ranges": ["1-3", "4-"]}` → `x (part 1).pdf`, … (older tool; `pdf_split` adds more modes and all-or-nothing writing) |
| `convert_to_pdf` | path, output, overwrite | `{"path": "/notes.md"}` → `notes.pdf` (images, SVG, Word, ODT, RTF, HTML, Markdown, text, CSV/TSV, EPUB, PostScript, Pages/Numbers/Keynote preview) |
| `export_images` | pages, format (png/jpeg), dpi, output_dir | `{"path": "/x.pdf", "pages": "1", "format": "jpeg", "dpi": 200}` |
| `reduce_size` | – | `{"path": "/big.pdf"}` → `output: null` if it would not get smaller |
| `pdf_ocr` | pages, force | `{"path": "/scan.pdf"}` → searchable copy (invisible text layer) |

### Layout and print

| Tool | Arguments | Example |
|---|---|---|
| `pdf_page_sizes` | – | `{"path": "/x.pdf"}` → sizes with counts and paper names (`"12 × A4, 3 × Letter"`), suggested target |
| `pages_resize` | size (A0–A6, B4, B5, Letter, Legal, Tabloid, Executive) or like_page or most_common or width + height + unit (mm/in/pt), orientation (auto/as_given/portrait/landscape), scaling (fit/fill/stretch/none), margin, background, pages, only_differing | `{"path": "/x.pdf", "size": "A4", "only_differing": true}` → every page A4, text stays searchable |
| `pages_stamp` | header_left/center/right, footer_left/center/right (tokens `{page} {pages} {date} {file} {title}`), font, font_size, color, margin, first_number, pages, skip_first, mirror | `{"path": "/x.pdf", "footer_center": "Page {page} of {pages}", "skip_first": true}` |
| `pdf_watermark` | text or image, font, font_size, color, image_scale, angle, opacity, placement (center/tile), behind, pages | `{"path": "/x.pdf", "text": "DRAFT", "opacity": 0.2}` |
| `pages_nup` | per_sheet (2/4/6/9/16), sheet, landscape, margin, gutter, border, order (across/down), pages | `{"path": "/x.pdf", "per_sheet": 4}` → `sheets` lists which page sits where |
| `pages_booklet` | sheet, right_to_left, margin, gutter, border, pages | `{"path": "/x.pdf"}` → print double-sided (short edge), fold |
| `pages_halve` | cut (vertical/horizontal), reverse, pages | `{"path": "/scan.pdf", "cut": "vertical"}` (book spreads → single pages) |
| `pages_remove_blank` | threshold (% ink, default 0.05), keep_annotated, dry_run, pages | `{"path": "/scan.pdf", "dry_run": true}` → `blank_pages` |
| `pdf_split` | one of every, ranges, odd_even, max_mb (0.01–100000), bookmarks; output_dir | `{"path": "/x.pdf", "bookmarks": true}` → `x (01 Intro).pdf`, … (never overwrites; all parts or none) |
| `pdf_extract_images` | pages, output_dir, strip_metadata, overwrite | `{"path": "/x.pdf"}` → `x images/page-1-1.jpg` (JPEG stream kept, metadata blocks removed; others PNG) |

### Compare, bookmarks, scans, colours

| Tool | Arguments | Example |
|---|---|---|
| `pdf_compare` | other_path, other_password, pages, dpi, text, visual, max_words, output (overlay PDF), overwrite | `{"path": "/v1.pdf", "other_path": "/v2.pdf"}` → `"1 page changed, 1 words added, 1 removed"`, words and regions per changed page |
| `outline_get` | – | `{"path": "/x.pdf"}` → bookmark tree (title, page, top, open, url, children) |
| `outline_set` | entries (full tree, `[]` removes all) | `{"path": "/x.pdf", "entries": [{"title": "Intro", "page": 1, "children": [{"title": "Scope", "page": 2}]}]}` |
| `outline_generate` | pages, limit | `{"path": "/x.pdf"}` → heading candidates (level, font size, bold) + `entries` ready for outline_set; writes nothing |
| `pages_deskew` | pages, dry_run, min_confidence, min_angle, max_angle, only_scans | `{"path": "/scan.pdf", "dry_run": true}` → angle and confidence per page |
| `pdf_colors` | mode (grayscale/bw/invert/adjust), threshold, brightness, contrast, saturation, dpi, text_layer (ocr/keep/none), pages | `{"path": "/x.pdf", "mode": "invert"}` (dark mode; pages become images, text stays searchable) |
| `pdf_rasterize` | dpi, text_layer, burn_annotations, pages | `{"path": "/x.pdf", "dpi": 150}` → image pages with an invisible text layer |
| `pdf_flatten` | scope (both/forms/annotations), pages | `{"path": "/form.pdf", "scope": "forms"}` → field values become page text (vectors) |
| `pdf_overlay` | overlay_path, overlay_password, mode (first_page/page_by_page/repeat_last), position (behind/over), scaling, opacity, pages | `{"path": "/letter.pdf", "overlay_path": "/letterhead.pdf"}` |
| `pages_poster` | page, columns, rows, sheet, landscape, overlap_mm, margin_mm, crop_marks, labels, keep_document | `{"path": "/x.pdf", "page": 1, "columns": 3, "rows": 3}` → 9 A4 sheets with glue strips and crop marks |

### Editing

| Tool | Arguments | Example |
|---|---|---|
| `annotate_add` | kind (`text_box, highlight, underline, strikeout, note, rectangle, ellipse, line, arrow, ink`), page, rect, point, points, match, text, color, fill, width, font_size, font | `{"path": "/x.pdf", "kind": "highlight", "page": 1, "match": "total due"}` |
| `image_add` | image, page, rect or center + width | `{"path": "/x.pdf", "image": "/logo.png", "page": 1, "rect": [400, 750, 150, 60]}` |
| `signature_add` | name, page, rect or center + width | `{"path": "/x.pdf", "name": "Signature", "page": 3, "center": [420, 120]}` |
| `text_replace` | page, line / match / point, text, scope, redact_original | `{"path": "/x.pdf", "page": 1, "match": "2024", "text": "2025"}` |
| `text_move` | page, line / match / point, to or by, redact_original | `{"path": "/x.pdf", "page": 1, "line": 4, "by": [0, -20]}` |
| `region_move` | page, rect, dx, dy | `{"path": "/x.pdf", "page": 1, "rect": [300, 400, 150, 120], "dx": 0, "dy": -200}` (text, pictures, graphics; plain paper writes nothing) |
| `redact` | query, regex, case_sensitive, pages, areas `[{page, rect}]`, dpi | `{"path": "/x.pdf", "query": "Jane Doe"}` |
| `form_fill` | values, flatten | `{"path": "/f.pdf", "values": {"name": "Ada", "agree": true, "country": "France"}}` |
| `protect` | user_password, owner_password, permissions | `{"path": "/x.pdf", "user_password": "…", "permissions": {"printing": true, "copying": false}}` |
| `unprotect` | password | `{"path": "/x.pdf", "password": "…"}` |
| `metadata_set` | title, author, subject, keywords, creator, producer | `{"path": "/x.pdf", "title": "Q3 report"}` |
| `metadata_strip` | – | `{"path": "/x.pdf"}` → removes info dictionary, XMP and annotation author names |

## Safety model

- **Inputs are never modified.** Files are read into memory; results go to a new file. An `output` that is any
  input of the call (same path, via symlink, relative form, hard link or differing only in case) is refused, also
  with `overwrite: true`. Outputs must end in `.pdf`; an existing target must be a regular file (no symlink, pipe,
  folder). Replacing another existing file needs `overwrite: true`, so every writing tool is annotated
  `destructiveHint: true`. Writes are atomic and every result is re-opened and checked before it is reported.
- **Size limit.** Input files above 512 MB are refused; set `PAPYR_MCP_MAX_MB` in the server's environment to change it.
- **Bad numbers** (huge, fractional where whole is needed, beyond ±1e9 for coordinates) come back as `isError`.
- **Protected inputs stay protected.** Editing a password-protected PDF writes the result with the same password
  (AES-256). Only `unprotect` writes an unencrypted copy.
- **Passwords** are only taken from arguments; they are never logged, echoed in results or error messages.
- **Redaction is real.** `redact` (and `redact_original: true`) rebuilds affected pages as images with the boxes
  burned in plus an OCR text layer for the remaining text; the covered content no longer exists in the file. It
  also removes all document metadata (Info dictionary and XMP, scrubbed at byte level like the app does); the result
  is re-read and `metadata_cleared: true` is only reported when nothing is left, otherwise nothing is written.
  If the file had an XMP packet the output is rebuilt page by page, which drops the outline. `text_replace`/`text_move`/`region_move` alone only *cover* the old content – it stays extractable,
  and the result says so. `region_move` turns the area into a picture stamp (pending redaction marks burned in) over a
  one-colour paper patch, an approximation on photos or patterns.
- **No author leaks.** Annotations are written without the macOS account name.
- **Local only.** The MCP server opens no network connections; Pages/Numbers/Keynote files are converted from their
  embedded preview, the apps are never launched. HTML and EPUB are rendered by the macOS system HTML importer;
  that blocking of remote resources (images, stylesheets) in untrusted HTML is not guaranteed by this server. Nothing but protocol is written to stdout; diagnostics go to stderr.
- One request at a time, in order. Closing stdin ends the server cleanly.

## Limits

- Signatures are visual (image stamps), not cryptographic certificates.
- Redacted and flattened pages lose links and form fields on those pages; redacted pages become images (larger files).
- `text_replace` works line by line; PDFKit sometimes joins text at the same height across columns into one line
  (`text_list_lines`), pick the piece with `match` or `point`. Fonts that are not installed are replaced by the
  embedded face or the closest installed look-alike.
- OCR uses macOS Vision with the system languages plus English.
- `reduce_size` mainly shrinks image-heavy files.
- Renders are capped at 300 dpi and about 16 megapixels.
- `library_search` only finds PDFs Spotlight has indexed.
- Resize, header/footer and watermark redraw each page as vectors into a new page (text stays text) and burn the
  added text into the content; annotations, links, form fields and the outline move along. All annotation
  geometry follows the content, /Rotate included: boxes of every type, ink strokes, line end points and the quad
  points of highlight, underline, strikeout and squiggly marks; free-text sizes scale. On a page with /Rotate the
  text of free-text notes, form field contents and annotations drawn only from their own appearance (stamps,
  signatures) stay upright in their mapped box instead of turning with the page. Link target points keep their old
  coordinates. Content cropped away by fill mode or by halving stays in the file, hidden.
- N-up and booklet sheets flatten annotations and drop the links on the pages; outline entries and links elsewhere
  point at the sheet (in the app, undo sends them to the first page of that sheet). Pages with pending redaction
  marks are refused by N-up, booklet, halve, image extraction and `pdf_split`: open the file in Papyr and save it
  (saving burns the redactions in), then run the tool on the saved file.
- `pdf_extract_images` writes image XObjects (also inside forms). Passed-through JPEGs keep their image data byte
  for byte; their EXIF (camera, GPS), XMP, IPTC and comment blocks are removed unless `strip_metadata` is false
  (a JPEG whose markers do not parse is then written as PNG). Images with a soft mask or colour-key mask are written
  without their transparency and flagged `alpha_dropped`. Inline images are not extracted, only counted
  (`inline_images`); CCITT/JBIG2 scans, unsupported colour spaces, images over 64 megapixels and broken size
  entries are counted in `skipped`.
- `pdf_compare` pairs page k with page k (no detection of moved or inserted pages) and compares content only
  (annotations ignored); pages with pending redaction marks are refused.
- PDFKit writes an outline only as it was loaded; Papyr appends the edited outline to the file itself (incremental
  update, then one clean rewrite). Named destinations and bookmark actions other than page targets and web links
  are not kept by `outline_set`.
- `pages_deskew` handles pages that are mostly one image (±15 degrees); the content is redrawn turned, an existing
  OCR text layer turns with it (no new recognition).
- `pdf_colors` and `pdf_rasterize` turn pages into images (larger files); the text layer is the page's own text as
  invisible lines (or OCR), so search works but the exact glyph positions are approximate. Pages with pending
  redaction marks are refused, as by `pdf_flatten`.
- `pdf_split` by size is approximate (each page is measured alone, so parts come out smaller than the limit). Part
  names from long range lists are cut (with the part number added) so every file name stays valid.

## Testing

`scripts/test-mcp.sh` builds the tool, drives it over stdio with generated fixtures (and `build/corpus/*.pdf`
when present) and prints `RESULT: GREEN` or `RED`. It also runs every example from the tool descriptions and the
skills, and fails when a skill or this file names a tool or parameter that does not exist. `scripts/check.sh` runs it as part of the full gate.
