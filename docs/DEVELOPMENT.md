# Development

Everything you need to change, build, test and install Papyr yourself.

## Prerequisites

- macOS 26 or later, Xcode 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- `ffmpeg` only for regenerating the README animations (`brew install ffmpeg`)

The Xcode project is generated from `project.yml` and not checked in. Run `xcodegen generate` and open `Papyr.xcodeproj`
if you want to work in Xcode; the scripts below generate it themselves.

## Project layout

```
project.yml                 XcodeGen project, two targets: Papyr (app) and papyr-mcp (command-line tool)
Config/Signing.xcconfig     ad-hoc signing by default, optional Config/Local.xcconfig
Papyr/
  Core/                     document model (PDFFile), importers and format renderers, text fitting, redaction, AES-256 encryptor, OCR, metadata
  UI/                       canvas (CanvasView), sidebar, toolbar, sheets, library, welcome window, drag and drop
  App/                      app entry, self-tests, demo and benchmark engines
  Resources/                Info.plist, asset catalog (app icon)
PapyrMCP/                   the MCP server (shares Papyr/Core, no UI)
scripts/                    check, build-mcp, test-mcp, media, bench, icon, live (manual UI driving helpers)
docs/                       MCP.md, BENCH.md, PLATFORM.md, gifs/ and screenshots/ (README media), images/icon.png
```

## Scripts

| Script | What it does |
|---|---|
| `./scripts/check.sh` | The gate. Warning-free Release build of the app and `papyr-mcp`, the headless self-test, the MCP end-to-end test and, when `build/corpus` exists, a pass over real-world PDFs. Ends with `RESULT: GREEN` or `RED`. |
| `./scripts/build-mcp.sh` | Builds `papyr-mcp` and prints its path. |
| `./scripts/test-mcp.sh` | Drives the MCP server over stdio with generated fixtures (`scripts/mcp_driver.py`). |
| `./scripts/media.sh [scene …]` | Regenerates every README animation and screenshot from the app itself (invented sample documents, isolated home, no files of yours). Needs Screen Recording for the terminal. |
| `./scripts/bench.sh` | Measures start time, open/scroll/save times and memory, writes `docs/BENCH.md`. |
| `./scripts/icon.sh` | Generates the app icon into the asset catalog (uses `scripts/icon.swift`). |
| `./scripts/unregister-build.sh` | Removes build copies of `Papyr.app` from LaunchServices so only the installed one shows in Launchpad. Runs at the end of `check.sh` and `media.sh`. |
| `scripts/live/` | Manual helpers that post real mouse and keyboard events to a running Papyr and a fixture generator. Never run by the gate. |

All scripts honour `PAPYR_BUILD_DIR` (default `build/dd.noindex`; use a `.noindex` name so Spotlight and Launchpad do not list build copies).
Typical loop: edit, `./scripts/check.sh`, then copy `Papyr.app` from the build folder to `/Applications`.

## Releases and updates

`./scripts/release.sh` builds `build/release/Papyr-<version>.zip` (ad-hoc, stripped, designated requirement on the
identifier, `papyr-mcp` inside `Contents/Helpers`), prints its SHA-256 and `RESULT: GREEN`. Publish it as a GitHub
release of `ape97/Papyr` with tag `v<version>`; the app only accepts that zip name with GitHub's SHA-256 digest. Drafts
and pre-releases are ignored.

Code: `Papyr/Update/` (check, installer, save-before-install), tests: `Papyr/App/SelfTestUpdate.swift`.

- `Papyr --check-update <json>`: one real request from the installed app, result as JSON, no window.
- `Papyr --install-update`: the installed app starts and does what **Install** does.
- End to end without GitHub: build a newer zip (`./scripts/release.sh MARKETING_VERSION=9.9.9`), put it into an empty
  folder together with a `release.json` in the shape of GitHub's release answer (`tag_name` `v9.9.9`, `html_url`, and
  `assets` with `name`, `browser_download_url` and `digest` `sha256:…`), then run the self-test of a lower version with
  `PAPYR_SELFTEST=update PAPYR_UPDATE_E2E=<folder>`. It only ever replaces a copy in a throwaway folder.
  `PAPYR_UPDATE_SHOTS=<folder>` renders the update views.

## Environment switches

The app binary understands a few environment variables used by the scripts:

- `PAPYR_SELFTEST=<suite,suite>` runs only the named suites (list in `SelfTest.swift`), for quick loops.
- `PAPYR_SELFTEST=1` runs the headless logic tests (fonts, formats, editing, redaction, encryption, OCR, metadata, mouse, sharpness) and prints `RESULT: GREEN` or `RED`. It is invisible (`Papyr/App/Headless.swift`: activation policy prohibited, no window, sheet or popover reaches the screen, no beep); three checks that need an ordered window or the app's document scenes are skipped. `PAPYR_ONSCREEN=1` runs everything inside the real app with windows.
- Demo and benchmark runs (`media.sh`, `bench.sh`) show windows and record the screen. They refuse to start without `PAPYR_ONSCREEN=1`; set it only when nobody is using the Mac.
- `PAPYR_CORPUS=<dir>` opens every PDF of a folder (copies only!) and checks opening, text editing fidelity, redaction and saving.
- `PAPYR_DEMO=<scene>` plays a scripted README scene on invented documents; `PAPYR_DEMO_OUT`, `PAPYR_APPEARANCE` and `PAPYR_DEMO_WIDTH` configure it. `PAPYR_DEMO_HOME` and `PAPYR_DEMO_TIMEOUT` are read by `scripts/demo-run.sh` (isolated home, run timeout), not by the app.
- `PAPYR_BENCH=1` runs the benchmark; `PAPYR_TOOL=<tool>` starts a window with a tool preselected (handy for manual screenshots).
- `PAPYR_LIBRARY` redirects the library to a scratch folder; `PAPYR_SIGNATURES_DIR` does the same for signatures in `papyr-mcp` only. To keep the app away from your own signatures and details, start it with `CFFIXED_USER_HOME=<scratch folder>`.
- `PAPYR_SHOTS=<dir>` (existing folder) makes the `bars`, `forms`, `geometry` and `redact` self-tests keep pictures for a look by eye. `PAPYR_ONSCREEN=1` puts the window of the `speed` self-test on the screen, where PDFKit really draws.
- `PAPYR_WRITE_SHOTS=<dir>` makes the `composer` self-test keep PNGs of the written pages.
- `PAPYR_PHONE_SHOTS=<dir>` (existing folder) makes the `phone` self-test keep PNGs of the iPhone page, the received signature and the signature sheet.

## Testing against real PDFs

Never test on originals. Copy a few PDFs to `build/corpus` (git-ignored) and run `PAPYR_CORPUS=$PWD/build/corpus` through
`check.sh`; the gate opens each file, edits a line, redacts, saves and compares pixels (median deviation 0.017 at the last run).
For the user interface, the `scripts/live/drive.swift` helper posts real input events to the running app (Accessibility
permission for the terminal required; it moves the pointer for a moment).

## Signing

Builds are ad-hoc signed, so no developer account is needed. To sign with your own certificate, create the git-ignored
`Config/Local.xcconfig` with `CODE_SIGN_IDENTITY` and `DEVELOPMENT_TEAM`.

## How it works

- **Document model**: `PDFFile` (a `ReferenceFileDocument`) wraps a `PDFDocument`; every edit goes through it so undo, redo and
  the dirty state stay consistent. Imported formats are converted to PDF pages first.
- **Safe output**: every path that emits bytes or pixels (save, copy, extract, share, export, print, drag out, MCP) goes through
  one burn-in step: pending redactions are applied and metadata is scrubbed.
- **Text editing**: `LineFitter` reads the text runs of a line, `FontMatcher` maps the embedded font to an installed family,
  `Annotate.lineEdit` places a patch in the sampled paper colour and the new text on the original baseline.
- **Writing**: a new document is an ordinary `PDFFile` with a `TextBody`: one TextKit 1 storage and layout manager, one text container and
  `WriteTextView` per page. With the Write tool the text views lie on the PDF pages, and the pages (`VeiledPage`) draw no text of their own; leaving the
  tool, saving, searching or exporting draws the changed pages again (`settle`, `finish`). Placed pictures are annotations marked `wrapsText`
  and become exclusion paths. Text and page edits share one undo history. Changes the text cannot follow (such as deleting a written page) fix it as page content.
  `ComposerDraft` keeps one draft per unsaved new document. The pure page model without UI types is `Core/PageBody.swift`.
- **Dragging objects**: `CanvasOverlay` moves a picture of the object as a layer; the annotation changes only on the drop. `AlignmentGuides` collects
  the lines to catch on once per drag.
- **OCR**: `AutoOCR` recognises pages without text in the background after opening and swaps in the text layer without losing outline or links.

## Contributing

Run `./scripts/check.sh` before every change; it must end with `RESULT: GREEN` and no warnings.
