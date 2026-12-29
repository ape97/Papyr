<p align="center">
  <img src="docs/images/icon.png" alt="Papyr icon" width="128">
</p>

<h1 align="center">Papyr</h1>

<p align="center">A fast, native PDF editor for the Mac: read, retype, sign, redact and organise PDFs without a subscription.</p>

<p align="center">
  <a href="#requirements"><img src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple" alt="macOS 26+"></a>
  <a href="docs/DEVELOPMENT.md"><img src="https://img.shields.io/badge/Swift-SwiftUI-orange?logo=swift" alt="Swift"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue" alt="License: MIT"></a>
  <a href="#ai-assisted-development"><img src="https://img.shields.io/badge/built%20with-AI%20assistance-8A2BE2" alt="AI-assisted"></a>
</p>

<p align="center">
  <img src="docs/screenshots/hero-light.png" alt="Papyr editing a line of text in a PDF (light)" width="49%">
  <img src="docs/screenshots/hero-dark.png" alt="Papyr editing a line of text in a PDF (dark)" width="49%">
</p>

> [!NOTE]
> This app was developed with AI assistance. See [AI-assisted development](#ai-assisted-development).

Swift and SwiftUI on PDFKit, Vision and Core Graphics. No web view, no account, nothing leaves the Mac.

## In action

### Edit the text that is already there

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/edit-text-dark.gif">
    <img src="docs/gifs/edit-text.gif" alt="Clicking a line shows its font, retyping it, dragging another line" width="720">
  </picture>
</p>

Click a line to pick it; Papyr detects its font, size and colour. Double-click to retype it in the same font on the same baseline, drag it to move it, Option-drag to copy it.

### Mark an area and move it

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/move-area-dark.gif">
    <img src="docs/gifs/move-area.gif" alt="Dragging a box around a chart and moving it to another place on the page" width="720">
  </picture>
</p>

Pick **Move Area**, drag a box around text, a picture or a chart, then drag it where it belongs. Resize by the corner, Option-drag to copy, Undo as always. The moved area becomes a picture; the original stays under a patch until you redact it.

### Highlight, draw and add notes

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/annotate-dark.gif">
    <img src="docs/gifs/annotate.gif" alt="Highlighting and underlining text, circling a total, drawing an arrow and adding a note" width="720">
  </picture>
</p>

Highlight, underline or strike through text, draw freehand, add shapes and arrows, and pin a note to the page. Undo works as always.

### Fill in forms

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/forms-dark.gif">
    <img src="docs/gifs/forms.gif" alt="Filling a form: a suggestion for the name field, filling recognised fields from your details, typing a quantity" width="720">
  </picture>
</p>

Click a field and type; Fill Form (F) finds the places to fill in and suggests your own details, which you can also apply to all recognised fields in one step.

### Page tools

<p align="center">
  <img src="docs/gifs/tools.gif" alt="Opening Tools, choosing Page Size, previewing and applying it so every page becomes A4" width="720">
</p>

One **Tools** button (⇧⌘T) opens a calm grid. Every tool shows a live preview of the first affected page, applies as **one** Undo step and never touches your file until you save.

- **Page Size**: the sheet lists what the document contains ("12 × A4, 3 × Letter"), suggests a target, and brings every page to A4, Letter, A5, A3, Legal, Tabloid or a custom size (fit, fill or keep scale; portrait, landscape or per page). Pages you insert or merge later get a one-click "Match to A4" chip, and pictures opened as documents are fitted onto a page size you choose.
- **Page Numbers & Header/Footer**, **Watermark** (text or picture), **Pages per Sheet**, **Booklet**, **Halve Pages**, **Remove Blank Pages** (you see the candidates first), **Split PDF** (by pages, ranges, even/odd or size) and **Extract Images**.
- Behind the grid for AI agents and scripts (MCP): compare two PDFs (word and visual diff), bookmark editor, straighten scans, grayscale / black-and-white / invert, flatten forms and annotations, letterhead overlay and poster tiling.

Honest limits: Fill and Halve only hide what is cut away (Redact removes it for real). Grayscale, black-and-white and invert turn pages into pictures (search keeps working through an invisible text layer).

### Crop

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/crop-dark.gif">
    <img src="docs/gifs/crop.gif" alt="Dragging a box to crop a page, then undoing it" width="720">
  </picture>
</p>

Drag a box around the part to keep, on one page or on all pages. Cropping only hides the rest; use redaction to remove content for good.

### True redaction

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/redact-save-dark.gif">
    <img src="docs/gifs/redact-save.gif" alt="Marking an amount, moving the mark, saving a copy; the text is gone" width="720">
  </picture>
</p>

Drag over the text that must disappear (or draw a box; Option always draws one) and save. The marked areas are burned into the page and the text layer is rebuilt without them, so the covered text is gone from the file, not just hidden.

### Scans search themselves

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/auto-ocr-dark.gif">
    <img src="docs/gifs/auto-ocr.gif" alt="A scanned receipt is recognised in the background, then searched" width="720">
  </picture>
</p>

Pages without text are recognised in the background as soon as a file opens. You keep working; search simply starts to find the words.

### Open, scroll, search

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/open-scroll-dark.gif">
    <img src="docs/gifs/open-scroll.gif" alt="Opening a PDF, scrolling and searching" width="720">
  </picture>
</p>

### Pages

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/pages-dark.gif">
    <img src="docs/gifs/pages.gif" alt="Reordering, rotating, deleting and inserting pages in the sidebar" width="720">
  </picture>
</p>

Reorder by drag, rotate, delete, duplicate, insert pages from other files, and drag pages out into Finder or Mail as a new PDF.

### Sign

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/sign-dark.gif">
    <img src="docs/gifs/sign.gif" alt="Placing a saved signature and today's date" width="720">
  </picture>
</p>

Draw, type or import a signature once; place it with a click. The Date button writes today's date in the page's font.

**Sign on an iPhone, no app needed:** pick "iPhone" in the signature sheet, scan the QR code with the camera and sign with a finger; the signature appears on the Mac. **Use Once** places it with the next click without ever writing it to disk (for someone else's signature). Both devices need the same Wi-Fi, and macOS may ask to allow incoming connections.

Limit: the page reaches the iPhone over plain HTTP in your local network. The signature is sent back encrypted with a key that is only in the QR code, so listening in does not reveal it, but an active attacker in the same network could change the page. Use it only in networks you trust.

### Protect and document info

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/protect-dark.gif">
    <img src="docs/gifs/protect.gif" alt="Protect sheet with AES-256 password, then Document Info" width="720">
  </picture>
</p>

Save with an AES-256 password, and edit or strip title, author, keywords and hidden metadata.

### PDF Library and writing new documents

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/library-dark.gif">
    <img src="docs/gifs/library.gif" alt="PDF Library window with recent files, folders and a sortable list" width="49%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/gifs/compose-dark.gif">
    <img src="docs/gifs/compose.gif" alt="Writing a letter in a new document" width="49%">
  </picture>
</p>

The library lists every PDF on the Mac from Spotlight's index. **New Document** opens an empty page to write on: text flows from page to page and
around the pictures you place, and every other tool works on it, too.

<sub>The animations and screenshots are rendered by the app itself from invented sample documents (`scripts/media.sh`); nothing on a real Mac is recorded.</sub>

## Features

**Reading**
- Welcome window instead of a file dialog: open, write a new document, recent files, drop a file.
- Thumbnails and outline sidebar, page chip with Go to Page (⌥⌘G), single page, continuous or two pages, tabs.
- Search with highlighted matches and a match navigator; scans are recognised in the background so search works there too.
- PDF Library: all PDFs from Spotlight's index, recently opened or added, by folder, sortable, with previews.

**Writing**
- New Document opens a normal window with the Write tool: fonts, sizes, colour, alignment, bulleted lists, A4 or Letter and more; pages are added as you type. Text files (RTF, Word, HTML, plain text) can be loaded into it.
- Pictures: choose, paste or drop them; the text flows around them. Move, resize or delete them without leaving the Write tool.
- Unsaved new documents are kept as drafts and continue where you stopped. Once a file is saved and opened again, its text is page text like in any other PDF.

**Editing**
- Alignment guides: a moved or resized object catches on the middle of the page, the text margins of a new document and the edges and middles of other objects; hold ⌘ to move freely.
- Text: click a line to pick it (font, size and colour are detected), double-click to retype (text boxes also with the Select tool), drag to move, Option-drag to copy, resize by the corner. Click empty space to add text in the nearest text's font.
- Move Area: drag a box around text, pictures or graphics, then drag it where it belongs; resize by the corner, Option-drag to copy, arrow keys to nudge, Undo as always.
- Markup: highlight, underline, strikethrough, freehand, shapes and arrows (filled or outlined), notes, pictures.
- Forms: fill text fields, checkboxes, radio buttons and pop-ups with any tool.
- Fill Form (F): finds the places to fill in, in real forms and also on flat PDFs and scans (lines, boxes, checkboxes next to a label). Click one and type, or take a suggestion from your own details (name, address, e-mail …), typed in once or read from Contacts when you ask for it. **Fill All From My Details** fills what it recognises, as one undo step.
- Signatures: draw, type or import once, or sign with a finger on an iPhone; save it or use it once; place with a click. The Date button writes today's date in the page's font.
- Pages: reorder by drag, rotate, delete, duplicate, insert blank pages or pages from other files, extract, crop.
- Tools: normalise page sizes (everything A4), page numbers, watermark, pages per sheet, booklet, halve, remove blank pages, split, extract images.
- Drag out: drag selected pages from the sidebar's "Drag pages out" pill, a library or recent file, or the title-bar icon into Finder, Mail or any app; no menu, no save dialog. Pages arrive as a new PDF (marks burned in, metadata scrubbed), files as untouched copies.
- The tool bar folds into a small bubble in the corner when you only want to read, and keeps clear of a Dock that hides itself.
- Undo and redo for every step. Edits are never autosaved over your file.

**Saving and sharing**
- Save asks once: overwrite the original, a copy next to it, or a copy elsewhere (the last answer is preselected).
- Share with pending edits, Save a Copy, Save Reduced Copy, export pages as PNG, print.
- Document Info (⌘I): title, author, subject, keywords; "Remove All Metadata" strips XMP and annotation authors too.

## Supported formats

| Format | How it opens | Limits |
|---|---|---|
| PDF | Directly (PDFKit) | Password-protected files ask for the password; owner restrictions are lifted after unlocking so the tools work |
| Images: PNG, JPEG, HEIC/HEIF, TIFF, GIF, BMP, WebP, AVIF | One page per image or frame, pixels embedded unchanged | – |
| SVG | Drawn as vectors onto a page | Uses the system SVG renderer (no scripts, limited filters) |
| Word (.docx, .doc), ODT, RTF, RTFD, HTML, plain text | Converted to A4 pages via the system text importers | Complex layouts (columns, floating boxes, tracked changes) are simplified |
| Markdown | Headings, lists, code, quotes and links styled on A4 | Tables become tab-separated rows; images are not embedded |
| CSV, TSV | Ruled table, header repeated on every page | Very wide tables get narrow columns |
| EPUB | Chapters in reading order, as text pages | No fixed-layout EPUB, no DRM |
| Pages, Numbers, Keynote | Exported to PDF by the installed iWork app (started hidden) | Without the app only the embedded preview is shown (Keynote: the first slide) |
| PostScript, EPS | PDF-wrapped files open directly; Ghostscript (`gs`) is used when installed | Otherwise only the embedded preview image, if the file has one |

Converted files open as "Converted – Save as PDF" and are saved as a new PDF.

Limits, iCloud Drive: files that are only placeholders are downloaded first when inserted or dropped (up to 2 minutes, with a "Downloading from iCloud…" chip, then a clear message). Opening a document through the system document machinery relies on the system's own coordinated download.

## Editing text

Papyr reads the text runs of the page, finds the font, size, colour and baseline of the line you click and matches it with an installed font (embedded subset fonts are mapped to the closest installed family). The new text is placed on the original baseline; the old line is covered by a patch in the sampled paper colour. Lines can be moved, copied, resized and restyled afterwards.

Limits: the original text **stays in the file** under the patch (copy, search and accessibility tools still find it) unless you redact it. Lines on coloured or patterned backgrounds, rotated text and fonts that are not installed are approximations.

## Security

- **Passwords**: Save with Password writes PDF 2.0 standard security, revision 6 (AES-256), with printing and copying permissions. Opening and re-saving keeps the password.
- **True redaction**: marked areas are burned into a flattened image of the page and the page's text layer is rebuilt by OCR from that image, so covered text, images and vector content are gone from the file. Pending marks are applied automatically when saving, and on a copy for every export (copies, extracts, page images, sharing). In a document you are still writing, the first mark turns the text into fixed page content, so it cannot flow out from under the mark; Undo brings writing back. Marked words are never offered as a file name.
- **Metadata**: redaction clears document metadata (info dictionary and XMP); "Remove All Metadata" strips the info dictionary, XMP and annotation authors. Your account name is never written as annotation author.
- **Limits**: redacted pages lose their links and form fields and become images with an OCR text layer; signatures are visual, not cryptographic (no certificates); use printable ASCII passwords: other readers treat accented characters differently; a PDF that opens without a password but has editing restrictions is editable, and saving it removes those restrictions (the Save sheet says so).

## Keyboard shortcuts

| Action | Keys |
|---|---|
| Tools: Select, Text, Move Area, Highlight, Draw, Shapes, Sign, Fill Form, Image, Redact, Crop, Note | V, T, M, H, D, S, G, F, I, R, C, N |
| Write (new documents, from another tool) | W |
| Move an object without alignment guides | hold ⌘ |
| Save… / Close | ⌘S / ⌘W |
| Undo / Redo | ⌘Z / ⇧⌘Z |
| Zoom in / out / actual size / fit | ⌘+ / ⌘− / ⌘0 / ⌘9 |
| Next / previous page | ⌘↓ / ⌘↑ |
| Go to page | ⌥⌘G |
| Document Info | ⌘I |
| PDF Library / Welcome window | ⇧⌘L / ⇧⌘0 |
| Edit picked line / delete picked text / nudge | Return / Delete / arrow keys (⇧ = 10 pt) |

## For AI agents (MCP)

`papyr-mcp` is a local [Model Context Protocol](https://modelcontextprotocol.io) server: it lets an AI assistant work
on PDFs on your Mac with the same engine as the app. It runs on your machine, opens no window and no network
connection of its own.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dark/mcp.png">
    <img src="docs/screenshots/light/mcp.png" alt="An example request and the real papyr-mcp calls: search, redact, search again with no matches, and the saved page with the number blacked out" width="720">
  </picture>
</p>

**Install**: it is part of the [download](#installation), so only register it:

```sh
xattr -dr com.apple.quarantine /Applications/Papyr.app    # once: the download is not notarized

claude mcp add --scope user papyr -- /Applications/Papyr.app/Contents/Helpers/papyr-mcp    # Claude Code
codex mcp add papyr -- /Applications/Papyr.app/Contents/Helpers/papyr-mcp                  # Codex
```

Claude Desktop (`claude_desktop_config.json`) and most other clients:

```json
{ "mcpServers": { "papyr": { "command": "/Applications/Papyr.app/Contents/Helpers/papyr-mcp" } } }
```

**Skills** (optional step-by-step guides that help smaller models), from [skills/](skills). Run in a clone of this repository:

```sh
mkdir -p ~/.claude/skills && cp -R skills/* ~/.claude/skills/    # Claude Code
mkdir -p ~/.agents/skills && cp -R skills/* ~/.agents/skills/    # Codex
```

**The 54 tools**

| Group | Tools | What they do |
|---|---|---|
| Read | `pdf_info` `pdf_get_text` `pdf_search` `pdf_render_page` `text_list_lines` `compare_pages` `form_list` `metadata_get` `signature_list` `library_search` | facts about a file, text (with OCR), search with positions, page pictures, form fields, find PDFs |
| Pages and files | `pages_rotate` `pages_delete` `pages_move` `pages_extract` `pages_insert` `pages_merge` `pages_crop` `pages_split` `pdf_split` | rotate, delete, reorder, extract, insert, combine, crop, split |
| Layout and print | `pages_resize` `pdf_page_sizes` `pages_stamp` `pdf_watermark` `pages_nup` `pages_booklet` `pages_halve` `pages_remove_blank` `pdf_extract_images` | paper size, page numbers, watermark, several pages per sheet, booklet, blank pages, pictures out |
| Compare, bookmarks, scans, colours | `pdf_compare` `outline_get` `outline_set` `outline_generate` `pages_deskew` `pdf_colors` `pdf_rasterize` `pdf_flatten` `pdf_overlay` `pages_poster` | differences between versions, bookmarks, straighten scans, grayscale, flatten, letterhead, poster |
| Editing | `annotate_add` `image_add` `signature_add` `form_fill` `text_replace` `text_move` `region_move` `redact` `pdf_ocr` `protect` `unprotect` `metadata_strip` `metadata_set` `export_images` `reduce_size` `convert_to_pdf` | annotate, sign, fill, edit and move text, redact, OCR, password, properties, export, shrink, convert |

**Limits and permissions**

- Input files are never changed; results go to a new file, and nothing is overwritten without `overwrite: true`.
- Only `redact` removes content for good. Text edits and crops cover it.
- Signatures are pictures, not certificate signatures. Input files up to 512 MB.
- The server runs with your user account and can read what the client app may read. The tools are marked read-only or
  destructive, so your client can ask you before a call.

**Things to ask**

- "Fill the form ~/Downloads/form.pdf with the name Alex Sample and tick the box."
- "Make these scans searchable and tell me which one is the invoice."
- "Compare contract.pdf with contract-v2.pdf and list what changed."
- "Black out every account number, then check that none is left."

Parameters of every tool, client setup, troubleshooting: [docs/MCP.md](docs/MCP.md).

## Performance

Measured by `scripts/bench.sh` on a Mac16,8 (Apple M4 Pro, 24 GB), macOS 27.0.1, Release build. Generated files only; details in [docs/BENCH.md](docs/BENCH.md).

| Measurement | Result |
|---|---|
| Launch to first window, first launch in the run | 233 ms |
| Launch to first window, warm (median of 5) | 218 ms |
| Open a 1500-page PDF until drawn | 444 ms |
| Scroll step through 1500 pages (median / p95) | 0.6 / 1.0 ms |
| Zoom step (median / max) | 1.6 / 2.1 ms |
| Move one page (1500 pages) | 60 ms |
| Rotate one page / 100 pages | 32 / 96 ms |
| Delete one page / insert blank page | 32 / 33 ms |
| Undo (page operation) | 121 ms |
| Save 1500 pages (PDFKit serialisation alone) | 1073 ms (1076 ms), 3.5 MB |
| OCR, first page / following pages | 208 ms / 7.8 pages/s |
| PDF Library: first Spotlight results / all gathered | 24 / 92 ms (2828 PDFs) |
| Memory after launch | 33 MB |
| Memory with the 1500-page PDF open | 211 MB |
| Memory after scrolling through all 1500 pages | 321 MB |
| Memory after closing it | 235 MB |

## Screenshots

<table>
<tr>
<td align="center"><img alt="Welcome window: open, write, recent files" src="docs/screenshots/light/welcome.png" width="400"><br>Welcome window: open, write, recent files</td>
<td align="center"><img alt="Welcome window (dark)" src="docs/screenshots/dark/welcome.png" width="400"><br>Welcome window (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Search with highlighted matches" src="docs/screenshots/light/document.png" width="400"><br>Search with highlighted matches</td>
<td align="center"><img alt="Search with highlighted matches (dark)" src="docs/screenshots/dark/document.png" width="400"><br>Search with highlighted matches (dark)</td>
</tr>
<tr>
<td align="center"><img alt="A picked line with its detected font" src="docs/screenshots/light/edit-text.png" width="400"><br>A picked line with its detected font</td>
<td align="center"><img alt="A picked line with its detected font (dark)" src="docs/screenshots/dark/edit-text.png" width="400"><br>A picked line with its detected font (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Redaction marks before saving" src="docs/screenshots/light/redact.png" width="400"><br>Redaction marks before saving</td>
<td align="center"><img alt="Redaction marks (dark)" src="docs/screenshots/dark/redact.png" width="400"><br>Redaction marks (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Save asks once: overwrite, copy next to it, or copy elsewhere" src="docs/screenshots/light/save-sheet.png" width="400"><br>Save asks once: overwrite, copy next to it, or copy elsewhere</td>
<td align="center"><img alt="Save sheet (dark)" src="docs/screenshots/dark/save-sheet.png" width="400"><br>Save sheet (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Tools: the page tools in one grid" src="docs/screenshots/light/tools-grid.png" width="400"><br>Tools: the page tools in one grid</td>
<td align="center"><img alt="Tools (dark)" src="docs/screenshots/dark/tools-grid.png" width="400"><br>Tools (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Page Size: detected sizes, preview, Apply" src="docs/screenshots/light/page-size.png" width="400"><br>Page Size: detected sizes, preview, Apply</td>
<td align="center"><img alt="Page Size (dark)" src="docs/screenshots/dark/page-size.png" width="400"><br>Page Size (dark)</td>
</tr>
<tr>
<td align="center"><img alt="PDF Library" src="docs/screenshots/light/library.png" width="400"><br>PDF Library</td>
<td align="center"><img alt="PDF Library (dark)" src="docs/screenshots/dark/library.png" width="400"><br>PDF Library (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Write a document" src="docs/screenshots/light/composer.png" width="400"><br>Write a document</td>
<td align="center"><img alt="Write a document (dark)" src="docs/screenshots/dark/composer.png" width="400"><br>Write a document (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Protect with an AES-256 password" src="docs/screenshots/light/protect.png" width="400"><br>Protect with an AES-256 password</td>
<td align="center"><img alt="Protect (dark)" src="docs/screenshots/dark/protect.png" width="400"><br>Protect (dark)</td>
</tr>
<tr>
<td align="center"><img alt="Document Info and metadata" src="docs/screenshots/light/document-info.png" width="400"><br>Document Info and metadata</td>
<td align="center"><img alt="Document Info (dark)" src="docs/screenshots/dark/document-info.png" width="400"><br>Document Info (dark)</td>
</tr>
</table>

## Requirements

- macOS 26 or later on Apple silicon

## Installation

1. Download `Papyr-<version>.zip` from the [latest release](../../releases/latest) and unzip it.
2. Move **Papyr.app** to `/Applications`.
3. The app is ad-hoc signed and not notarized, so macOS blocks the first launch: open **System Settings → Privacy &
   Security** and click **Open Anyway**, or in Terminal: `xattr -dr com.apple.quarantine /Applications/Papyr.app`.

To uninstall, quit Papyr and move it to the Trash.

## Updates

<p align="center">
  <img src="docs/screenshots/light/update.png" alt="Update settings with Install, Release Notes and Skip" width="360">
  <img src="docs/screenshots/dark/update.png" alt="Update settings (dark)" width="360">
</p>

Off by default. With **Settings → Updates → Check for updates** on, Papyr asks GitHub for the latest release at most once
a day; nothing else is sent. **Check for Updates…** in the Papyr menu checks at any time. A new version shows a small
notice with **Install**, **Release Notes** and **Skip**; nothing is installed until you press **Install**. Papyr then
asks about unsaved documents (Cancel stops the update), checks the download, replaces itself, restarts and reopens your
documents. The download includes `papyr-mcp` at `Papyr.app/Contents/Helpers/papyr-mcp`; register that path and it is
updated with the app.

## Usage

- Open a file from the welcome window, with ⌘O, by dropping it on the window or the Dock icon. Anything Papyr can read opens as a PDF.
- Pick a tool from the bar at the bottom or by its key (V, T, M, H, D, S, G, F, I, R, C, N). **Aa** edits text: click, drag or double-click. **Move Area** (M) marks a box around anything on the page and moves it.
- Save is a button in the toolbar; it asks once whether to overwrite, save a copy next to the file or elsewhere.
- Drag pages from the sidebar's "Drag pages out" pill into Finder, Mail or any app.
- Share, Save Reduced Copy, export pages and print live under the toolbar's share button and the File menu.

## Build from source

Requires macOS 26 or later, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/ape97/Papyr.git && cd Papyr
./scripts/check.sh    # warning-free build + headless self-test + MCP test -> RESULT: GREEN
PAPYR_ONSCREEN=1 ./scripts/media.sh   # README animations and screenshots (needs ffmpeg; takes over the screen)
PAPYR_ONSCREEN=1 ./scripts/bench.sh   # measures the numbers above, writes docs/BENCH.md (opens windows)
```

The app ends up in `build/dd.noindex/Build/Products/Release/Papyr.app`. Layout, scripts, environment switches, signing and
testing against real PDFs are described in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Limits and roadmap

- Edited text and moved areas cover the original instead of rewriting the content stream; use Redact when content must disappear. A moved area becomes a picture (taken at up to 4096 px), and on photos or patterned backgrounds the cover patch is a single sampled colour.
- Signatures are visual only; cryptographic (certificate) signing is planned.
- Redacted pages are flattened images with an OCR text layer.
- Fill Form on flat pages needs a printed line, box or row of cells with a label; plain blank space and very faint lines are not found. Fill All covers at most 30 pages.
- Saving very large files is bound by PDFKit's serialisation (about 1 s for 1500 pages).
- Page tools: Fill and Halve only hide what is cut away (Redact removes it); N-up and Booklet flatten annotations and drop links; Grayscale, Black & White and Invert turn pages into pictures with an invisible text layer; documents over 300 pages get no live preview and Apply cannot be cancelled. Compare, bookmark editing, deskew, colours, flatten, letterhead overlay and poster are available through MCP only (no buttons yet). Scale-to-size keeps link targets at their old coordinates.
- Verified by self-tests and live use on invented documents; not yet verified on a wide set of real-world files: iWork export through the installed apps and real iCloud placeholders (the latter only simulated).
- Not yet: form creation, page labels, batch actions, German UI.

## Permissions and privacy

- **Files**: Papyr reads and writes only the documents you open, drop or save. It never writes over your file without the Save question.
- **Automation (Apple Events)**: used only to have an installed Pages, Numbers or Keynote export those files to PDF (started hidden). macOS asks the first time.
- **Spotlight**: the PDF Library asks Spotlight's index for PDFs; nothing is indexed by Papyr itself.
- **Contacts**: only when you click "Use My Contact Card" in Fill Form, to read your own card. macOS asks the first time.
- **Local Network**: only while the iPhone signature panel is open.
- **Screen Recording**: only the developer scripts (`scripts/media.sh`) need it, not the app.

Everything stays on your Mac. Papyr sends no telemetry and uses the network in two cases only. **Updates**: a request to GitHub for the latest release, when you turned the daily check on (it is off by default) or choose **Check for Updates…**, and the download after you click **Install**. **Signing on an iPhone**: a short-lived local server that runs only while the iPhone panel is open (at most five minutes, one signature). Imported HTML is made self-contained first, so its remote images, stylesheets and frames are never fetched.
The only stored data are your settings (user defaults) and the saved signatures, the details you entered for Fill Form (readable only by your user account), the library's list and a draft of every new document not saved yet (its text and placed objects, readable only by your user account) in `~/Library/Application Support/Papyr`.

## AI-assisted development

Papyr was built with the help of an AI coding assistant: code, comments, documentation and the demo pipeline for the README media were
written in collaboration with AI. Every change is built and checked with `scripts/check.sh` (warning-free build, headless
self-test of formats, editing, redaction, encryption, OCR and metadata, MCP test, pass over real-world PDFs), and the app is
in daily use on the maintainer's Mac. Issues and pull requests are welcome.

## License

MIT, see [LICENSE](LICENSE). © 2026 ape97.
