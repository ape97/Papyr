# Platform state

The macOS/Xcode version Papyr was last fully tested against (`scripts/check.sh` green, app used).
Append new lines at the bottom and keep the format exactly.

## Dependencies on the system (an update can break these)
- **PDFKit** for display, annotations, page operations and the document model. Known behaviours Papyr works around:
  it refuses annotations on owner-restricted files (pages are copied first), writes RC4 for any password option (Papyr writes
  AES-256 itself, `Core/PDFEncryptor.swift`), and stamps annotations with the account's full name (scrubbed on save).
- **Private PDFKit layer names** used only to render annotations sharply on Retina displays (`CanvasView.sharpenAnnotationLayers`):
  the layer class `PDFPageLayerAnnotationEffect` and the notification `PDFPageDrawingComplete`, looked up by string at run time.
  The Write tool draws page tiles again through layers whose class name ends in `LayerTile` (`CanvasView.redrawPages`); if that name
  changes, a page may show its text twice or not at all after switching the tool until it is scrolled or zoomed. If Apple renames the annotation layers, annotations fall back to PDFKit's lower resolution; nothing else breaks.
- **Vision** (`VNRecognizeTextRequest`) for OCR, **Core Graphics / Core Text** for text fitting and redaction burn-in.
- **System text importers** (`NSAttributedString` with Word, ODT, RTF, HTML) and the installed iWork apps (Pages, Numbers,
  Keynote, started hidden) for those formats; Ghostscript (`gs`) when present for PostScript/EPS.
- **Spotlight** (`NSMetadataQuery`) for the PDF Library.
- **iCloud Drive** placeholders (`NSFileCoordinator`, ubiquity attributes) when files are inserted or dropped.
- **Drag and drop**: `NSItemProvider` file representations for dragging pages and files out.
- **Signing**: builds are ad-hoc signed by default (`Config/Signing.xcconfig`).

tested: macOS=27.0.1 (26A434) Xcode=27.2 SDK=27.2 date=2026-12-19
