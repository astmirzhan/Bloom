# Changelog

## 1.1.0 (2026-12-24)

- **PDF to Word.** Drop a PDF on DOCX and get a document you can edit: flowing paragraphs,
  headings, lists, tables with merged cells, columns, pictures, links, headers, footers and
  page numbers, in the original fonts and spacing. Sideways pages are turned upright, and
  scans are read with on-device text recognition. It's Bloom's own engine, and like
  everything else it works offline.
- **Redrawn petals wheel:** larger petals, a cleaner highlight, and less redrawing as the
  pointer moves between petals.
- **Progress where you dropped the file:** a small card shows how far along it is, lets you
  cancel, and takes you to the result in Finder.

Known limits of PDF to Word: scans keep their text, lists and simple tables, but not bold type,
table lines or pictures; Arabic, Hebrew and Hindi text comes out garbled; complex formulas are
approximate.

## 1.0.0 (2026-12-04)

The first Bloom release.

- **Petals style for the wheel**, now the default: a compact clear-glass disc with eight
  separate Liquid Glass petals, file extensions as labels (JPG, PDF, DOCX), an icon over a
  short caption on the Tools and Actions rings, a centre capsule that names what a drop will
  do (or the file's size), and a sky-blue highlight. Settings offer burgundy or orange
  instead, and the Classic style.
- **Sound and haptic feedback** as the pointer reaches a slice: a trackpad tap plus a sound
  you choose in Settings (a soft built-in note, or Tink, Pop, Morse, Purr or Bottle).
- **Smoother dragging**: the wheel redraws only when the slice under the pointer changes,
  not on every pointer move.
- Builds with Xcode 26.
- `make install-local` builds, signs for this Mac and installs to /Applications.

Bloom is based on [Swivel](https://github.com/jonathanlotan/Swivel) 1.0.0 (MIT): the
conversion engine, the drag-and-tap wheel, the `bloom` command line and Shortcuts support.
