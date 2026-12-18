# Papyr

A fast, simple PDF reader and editor for macOS 26+. Native Swift/SwiftUI on PDFKit, Vision and Core Graphics – no web view, no subscriptions.

- **Opens instantly** and is a proper document app: tabs, iCloud Drive files, Versions, undo/redo for every edit.
- **Many formats**: PDF, images (PNG, JPEG, HEIC, TIFF – multi-page too), RTF, HTML, plain text and Word files are converted to PDF on open.
- **Pages**: thumbnails sidebar – drag to reorder, rotate, delete, duplicate, insert blank pages, insert pages from other files (drag a file onto the window), extract to a new PDF, crop.
- **Text**: click a line to edit it – Papyr reads the font, size and colour of the page and keeps them. Click empty space to add new text in the nearest text's font.
- **Markup**: highlight, underline, strike through, draw, shapes/arrows, notes, pictures (paste, drop or pick).
- **Signatures**: draw, type or import (photo/scan) a signature once, keep it, place it anywhere with a click, move and resize it.
- **OCR**: one click makes scans searchable and selectable (Vision, languages detected automatically).
- **True redaction**: mark areas (drag, text selection, or find-and-mark), then redact for good. Affected pages are rebuilt as flat images with the black boxes burned in, so the covered content no longer exists in the file; text is re-recognized so the rest stays searchable. Document metadata is cleared.
- **Export**: save a copy, password protection, pages as PNG, print.
- English and German UI.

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

Reduce file size · cryptographic signing · stamps and date fields · form creation · page labels/bookmarks · batch actions.

MIT license.
