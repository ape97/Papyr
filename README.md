# Papyr

A fast, simple PDF reader and editor for macOS 26+. Native Swift/SwiftUI on PDFKit, Vision and Core Graphics – no web view, no subscriptions.

- **Opens instantly** with a Welcome window (no file dialog): open, new document, recent files, or drop a file on it. Tabs, iCloud Drive files, undo and redo for every edit.
- **Everyday toolbar**: New/Open, Undo/Redo, PDF Library, Add Pages, Recognize Text, Zoom, Share, and a Save button that lights up when there are changes.
- **Many formats**: PDF, images (PNG, JPEG, HEIC, TIFF – multi-page too), Word (.doc/.docx), Pages, ODT, Markdown, RTF, HTML and plain text are converted to PDF on open.
- **Write**: a small rich-text editor (fonts, sizes, lists, colors, pictures) that turns into a PDF with one click.
- **PDF Library**: every PDF on the Mac from Spotlight's index – recently opened or added, folder list, sortable table with previews.
- **Saving asks once**: overwrite the original or save a copy next to it or elsewhere. The last answer is preselected. Edits are never autosaved over your file.
- **Pages**: thumbnail sidebar (drag to reorder, rotate, delete, duplicate, insert blank pages or pages from other files, extract), plus an **Outline** tab when the PDF has a table of contents. A page chip (bottom-left) shows "3 / 120" and opens Go to Page (⌥⌘G).
- **View**: Zoom In/Out (⌘+ / ⌘−), Actual Size (⌘0), Zoom to Fit (⌘9), Single Page, Continuous or Two Pages, Next/Previous Page (⌘↓ / ⌘↑).
- **Text**: click a line to edit it – Papyr reads the font, size and color of the page and keeps them. Click empty space to add text in the nearest text's font.
- **Markup**: highlight, underline, strikethrough, draw, shapes and arrows (optionally filled, with adjustable opacity), notes, pictures (paste, drop or pick).
- **Forms**: fill in PDF form fields (text, checkboxes, radio buttons, pop-ups) directly, with any tool.
- **Signatures**: draw, type or import a signature once, keep it, place it with a click, move and resize it. The **Date** button places today's date in the page's font.
- **OCR**: one click makes scans searchable and selectable (Vision, languages detected automatically).
- **True redaction**: mark areas (drag, text selection, or find-and-mark), then redact for good – with the button or automatically when you save. Affected pages are rebuilt as flat images with the black boxes burned in, so the covered content no longer exists in the file. Document metadata is cleared.
- **Share and export**: Share… (a temporary copy with your pending edits), Save a Copy, Save with Password, Save Reduced Copy (smaller file size), pages as PNG, print.
- **Drag and drop**: drop files, PDFs or pictures from other apps onto the page (pictures land where you drop them) or onto the sidebar. Drag the proxy icon in the title bar to move the file.
- English UI.

## Honest limits

- *Edit text* hides the original line under a patch in the paper colour and draws the new text on top. The old text is still inside the file – use **Redact** when it must really disappear.
- Signatures are visual signatures, not cryptographic ones (no certificate/PKCS#7 yet).
- Redacted pages are flattened (links and form fields on those pages are lost).

## Build

```sh
xcodegen generate
xcodebuild -project Papyr.xcodeproj -scheme Papyr -configuration Release -derivedDataPath build build
scripts/check.sh      # warning-free build + headless self-test (RESULT: GREEN/RED)
```

Ad-hoc signing by default; put your own team in `Config/Local.xcconfig` (git-ignored).

## Roadmap

Cryptographic signing · stamps · form creation · page labels and bookmarks · batch actions.

MIT license.
