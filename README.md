<div align="center">

<img src="docs/banner.svg" alt="Bloom: a glass wheel of petals at the pointer; drop a file on a petal to convert it" width="100%" />

# Bloom

**Drag a file, tap a key, drop it on a petal.**<br/>
Convert, crop, compress, inspect and share files on your Mac, offline, from a glass wheel that opens at the pointer.

<p align="center">
  <img src="https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge&logo=swift&logoColor=white" alt="Swift 6" />
  <img src="https://img.shields.io/badge/SwiftUI_·_AppKit-native-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="SwiftUI and AppKit" />
  <img src="https://img.shields.io/badge/macOS-13+_·_Apple_silicon-111111?style=for-the-badge&logo=macos&logoColor=white" alt="macOS 13+ on Apple silicon" />
  <img src="https://img.shields.io/badge/Network-none-2B6FB3?style=for-the-badge" alt="No network code" />
  <img src="https://img.shields.io/badge/License-MIT-7CC4FF?style=for-the-badge" alt="MIT license" />
</p>

</div>

---

- **Free and open source** (MIT). No account, no trial, no in-app purchase.
- **Nothing to allow.** The wheel works without Accessibility or Input Monitoring permission.
- **Never touches the network.** There's no network code, and a test fails if networking APIs get linked in.
- **Native.** Swift and Apple's own frameworks (ImageIO, AVFoundation, PDFKit, Vision), Liquid Glass on macOS 26.

## The wheel

<img src="docs/images/wheel.png" alt="The petals wheel in light and dark mode: formats to convert to, and actions" width="100%" />

Start dragging files anywhere, in Finder or on the desktop, and **tap** a key:

| Key | Ring | What's on it |
|---|---|---|
| ⇧ Shift | **Convert** | The formats these files can become: JPG, PNG, HEIC, PDF, DOCX… |
| ⌘ Command | **Tools** | Resize, crop, rotate, compress, remove background or metadata, get text, archive |
| ⌃ Control | **Actions** | Share, metadata, float on a shelf, copy, move, copy path, open in Terminal |

- Drop on a petal to run it, or in the middle to cancel. Petals marked **›** are groups: rest on one and its options fan out around it.
- **Scroll** or tap another key to switch rings. The keys are yours to choose in Settings.
- Results are saved **next to the original**, named the way Finder would (`photo.jpg`, `photo 2.jpg`, `photo (square).heic`). Nothing is overwritten, and the original never changes.

### Styles

- **Petals** (default): a clear glass disc with eight separate glass petals, extensions as
  labels, a centre capsule that names what the drop will do, and a sky-blue highlight
  (burgundy or orange in Settings).
- **Classic**: one glass disc with thin dividers.

**Sound and haptic feedback** plays a short sound and taps the trackpad as the pointer reaches
a petal. Choose the sound, or turn it off, in Settings › Wheel.

A small card where you dropped the file shows the progress, lets you cancel, and takes you to the result.

## PDF to Word

Drop a PDF on **DOCX** and get a document you can edit, with paragraphs that reflow, headings,
lists, tables with merged cells, columns, pictures, links, headers and footers. No upload: the
engine is part of Bloom and runs on your Mac.

<img src="docs/images/pdf-to-word.png" alt="A PDF page and the same page opened in Microsoft Word after conversion" width="100%" />

Scans are read with on-device text recognition; they keep text, lists and simple tables, but not
bold type, table lines or pictures. Arabic, Hebrew and Hindi aren't supported yet, and complex
formulas are approximate.

## What it handles

- **Images:** JPEG, PNG, HEIC, AVIF, TIFF, GIF, PDF, BMP, JPEG 2000, ICNS, ICO, PSD, TGA; reads WebP, EXR and SVG too. Resize, crop, rotate, fit under 1–25 MB, compress, remove the background (macOS 14+), remove metadata, recognize text, combine into a PDF.
- **Video and audio:** MP4 (H.264, HEVC), MOV, ProRes, M4V, GIF, a still frame; M4A, WAV, AIFF, FLAC, AAC, CAF. Compress, resize, remove audio or metadata.
- **Documents and PDFs:** plain text, RTF, HTML, Word, OpenDocument, PDF; PDF to Word, text or images; merge, split, compress, recognize text.
- **Archives:** ZIP, TAR.GZ, TAR.XZ, 7Z, Apple Archive: make, extract, convert.

Formats that need third-party encoders (writing WebP, JPEG XL, MP3, Ogg, WebM, MKV) aren't included.

**Other ways in:** drop files on the menu bar icon, **Services › Convert with Bloom…**, the Finder
Quick Action, **Open With**, and the Shortcuts actions **Convert File**, **Convert to JPEG**,
**Compress** and **Convert to PDF**.

## Command line

```bash
bloom list photo.heic                 # what this file can become
bloom convert --to image.jpeg *.heic  # results go next to each original
bloom formats                         # every conversion and whether this Mac can do it
```

## Install

**[Download Bloom 1.1.0](https://github.com/astmirzhan/Bloom/releases/latest/download/Bloom-1.1.0.dmg)**
(signed and notarized, macOS 13 or later, Apple silicon). Open the DMG, drag Bloom to
Applications and launch it from there; it lives in the menu bar.

### Build from source

You need Xcode 26 or later.

```bash
git clone https://github.com/astmirzhan/Bloom.git
cd Bloom
make install-local
```

This builds a Release copy, signs it for your Mac, installs it to `/Applications/Bloom.app`,
links the `bloom` command into your Homebrew `bin` and opens the app.

To uninstall, quit Bloom from the menu bar, delete `/Applications/Bloom.app` and the `bloom`
link. Settings are in `~/Library/Preferences/io.github.astmirzhan.Bloom.plist`.

## Building

| Command | What it does |
|---|---|
| `make install-local` | Release build, signed for this Mac, installed to /Applications |
| `make run` | Builds a debug copy and opens it (needs [XcodeGen](https://github.com/yonaskolb/XcodeGen)) |
| `make test` | Runs all tests: the conversion engine's and the app's |
| `make core-test` | Runs only the conversion engine's tests |
| `make cli` | Builds the `bloom` command and prints its path |
| `make clean` | Removes the build output |

Builds go to `~/Library/Caches/Converter` rather than the project folder, because iCloud
Drive's file attributes break code signing.

## Project layout

- `Packages/ConverterCore`: the conversion engine (a Swift package with no UI), the `bloom` command and its tests.
- `Converter/App`: the menu bar app in SwiftUI and AppKit: the wheel, menus, job queue, settings, crop editor, metadata window, welcome window and file actions.
- `Converter/QuickAction`: the Finder Quick Action extension.
- `Converter/AppTests`: the app's tests.
- `docs/dev/design.md`: design notes.

## Contributing

Bug reports, format requests and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT; see [LICENSE](LICENSE).
