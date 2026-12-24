import AppKit
import CoreGraphics
import Foundation
import PDFKit

// Everything below uses "page space": points, origin at the top left of the
// page as it's displayed (crop box and /Rotate applied), y down.

struct PDFTextStyle: Hashable {
    var family = "Helvetica"
    var size: CGFloat = 11
    var bold = false
    var italic = false
    /// RRGGBB, nil for black.
    var color: String?
    var link: String?
    var underline = false
    var superscript = false
    var isSubscript = false
    /// Small type above or below the line; `size` is that of the line.
    var isShifted: Bool { superscript || isSubscript }
}

struct PDFGlyph {
    var text: String
    /// Horizontal extent is the glyph's cell; vertical extent is its ink.
    var rect: CGRect
    var baseline: CGFloat
    var style: PDFTextStyle

    var isSpace: Bool { text.allSatisfy(\.isWhitespace) }
    /// Hebrew and Arabic scripts.
    var isRightToLeft: Bool {
        guard let value = text.unicodeScalars.first?.value else { return false }
        return (0x590...0x8FF).contains(value) || (0xFB1D...0xFDFF).contains(value) || (0xFE70...0xFEFC).contains(value)
    }
}

/// A horizontal or vertical line drawn on the page.
struct PDFRuling {
    var isHorizontal: Bool
    /// y of a horizontal line, x of a vertical one.
    var position: CGFloat
    var start: CGFloat
    var end: CGFloat
    var color: String?
    var thickness: CGFloat = 0.5

    var length: CGFloat { end - start }
    var box: CGRect {
        isHorizontal ? CGRect(x: start, y: position - 0.5, width: length, height: 1) : CGRect(x: position - 0.5, y: start, width: 1, height: length)
    }
}

struct PDFFill {
    var rect: CGRect
    var color: String
}

/// What one PDF page contains, read but not yet interpreted.
struct PDFPageContent {
    var size: CGSize
    var glyphs: [PDFGlyph] = []
    var rulings: [PDFRuling] = []
    var fills: [PDFFill] = []
    var images: [CGRect] = []
    /// Bounds of drawings with curves or slanted lines (charts, logos).
    var drawings: [CGRect] = []
    /// Tiny round shapes: list bullets, drawn rather than typed.
    var dots: [CGRect] = []
}

enum PDFPageReader {
    static func read(_ page: PDFPage) -> PDFPageContent {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let size = turned ? CGSize(width: box.height, height: box.width) : box.size
        let toPage = transform(box: box, rotation: page.rotation)
        var content = PDFPageContent(size: size)
        var shows = PDFTextShows(), gaps: [PDFWordGap] = []
        if let cgPage = page.pageRef {
            let scan = PDFGraphicsScan(page: cgPage, toPage: toPage)
            shows = PDFTextShows(scan.shows)
            gaps = scan.gaps
            content.rulings = scan.rulings
            content.fills = scan.fills
            let bounds = CGRect(origin: .zero, size: size)
            content.images = scan.images.map { $0.intersection(bounds) }.filter { $0.width > 8 && $0.height > 8 }
            content.dots = scan.dots
            content.drawings = scan.drawings.map { $0.intersection(bounds) }.filter { !$0.isNull }
        }
        content.glyphs = spaced(glyphs(of: page, toPage: toPage, size: size, shows: shows), gaps: gaps)
        return content
    }

    /// Puts back spaces PDFKit missed: between two fonts it stretches the
    /// letters on either side until they touch.
    private static func spaced(_ glyphs: [PDFGlyph], gaps: [PDFWordGap]) -> [PDFGlyph] {
        guard !gaps.isEmpty else { return glyphs }
        var lines: [Int: [PDFWordGap]] = [:]
        for gap in gaps { lines[Int(gap.y.rounded()), default: []].append(gap) }
        func isApart(_ a: PDFGlyph, _ b: PDFGlyph) -> Bool {
            guard !a.isSpace, !b.isSpace, !a.isRightToLeft, !b.isRightToLeft, b.rect.midX > a.rect.midX else { return false }
            let size = max(a.style.size, b.style.size), bottom = Int(max(a.rect.maxY, b.rect.maxY).rounded())
            guard abs(a.rect.midY - b.rect.midY) < size else { return false }
            for y in (bottom - Int(size * 0.5) - 1)...(bottom + Int(size * 0.3) + 1) {
                if lines[y]?.contains(where: { $0.x > a.rect.midX && $0.x < b.rect.midX && $0.width > 0.18 * size }) == true { return true }
            }
            return false
        }
        var apart = [Bool](repeating: false, count: glyphs.count)
        for index in glyphs.indices.dropLast() { apart[index] = isApart(glyphs[index], glyphs[index + 1]) }
        var result: [PDFGlyph] = []
        result.reserveCapacity(glyphs.count)
        for (index, glyph) in glyphs.enumerated() {
            result.append(glyph)
            // Letters all set apart are one word in wide type.
            let isTracked = (max(0, index - 2)...index).contains { $0 + 2 < glyphs.count && apart[$0] && apart[$0 + 1] && apart[$0 + 2] }
            guard apart[index], !isTracked else { continue }
            var space = glyph
            space.text = " "
            space.rect = CGRect(x: glyph.rect.maxX, y: glyph.rect.maxY, width: 0, height: 0)
            result.append(space)
        }
        return result
    }

    /// Quarter turns clockwise most of the page's text is lying at.
    static func textTurn(_ cgPage: CGPDFPage, _ page: PDFPage) -> Int {
        let scan = PDFGraphicsScan(page: cgPage, toPage: transform(box: page.bounds(for: .cropBox), rotation: page.rotation))
        let turns = Dictionary(grouping: scan.shows, by: \.turn).mapValues { $0.map(\.length).reduce(0, +) }
        guard let most = turns.max(by: { $0.value < $1.value }), most.value * 10 > turns.values.reduce(0, +) * 9 else { return 0 }
        return most.key
    }

    /// PDF user space → page space.
    static func transform(box: CGRect, rotation: Int) -> CGAffineTransform {
        let origin = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        let turn: CGAffineTransform
        switch ((rotation % 360) + 360) % 360 {
        case 90: turn = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 180: turn = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: box.width, ty: 0)
        case 270: turn = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: box.height, ty: box.width)
        default: turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: box.height)
        }
        return origin.concatenating(turn)
    }

    // MARK: - Text

    private static func glyphs(of page: PDFPage, toPage: CGAffineTransform, size: CGSize, shows: PDFTextShows) -> [PDFGlyph] {
        guard let attributed = page.attributedString, attributed.length > 0 else { return [] }
        let string = attributed.string as NSString
        let rects = characterRects(page, attributed)
        let links: [(rect: CGRect, url: String)] = page.annotations.compactMap { annotation in
            let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url
            return url.map { (annotation.bounds.applying(toPage), $0.absoluteString) }
        }

        var result: [PDFGlyph] = []
        result.reserveCapacity(string.length)
        var styleRange = NSRange(location: 0, length: 0)
        var style = PDFTextStyle()
        var index = 0
        while index < string.length {
            let unit = string.character(at: index)
            if isBreak(unit) {
                index += 1
                continue
            }
            let range = string.rangeOfComposedCharacterSequence(at: index)
            defer { index = max(NSMaxRange(range), index + 1) }
            if !NSLocationInRange(index, styleRange) {
                style = textStyle(attributed.attributes(at: index, effectiveRange: &styleRange))
            }
            guard let text = clean(string.substring(with: range)) else { continue }
            var rect = rects[index]
            for extra in index..<NSMaxRange(range) where rects[extra].width > 0 { rect = rect == .zero ? rects[extra] : rect.union(rects[extra]) }
            if rect == .zero, let last = result.last {
                // PDFKit has no place for it: keep the text, after its neighbour.
                rect = CGRect(x: last.rect.maxX, y: last.rect.minY, width: 0.3 * style.size, height: last.rect.height)
            }
            guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.maxX > -1, rect.minX < size.width + 1,
                  rect.maxY > -1, rect.minY < size.height + 1 else { continue }
            var glyphStyle = style
            if let show = shows.show(at: CGPoint(x: rect.midX, y: rect.maxY), size: style.size) {
                // Text cut off by a clip is still in the file, never on the page.
                if show.isHidden { continue }
                let font = show.font
                (glyphStyle.family, glyphStyle.bold, glyphStyle.italic) = (font.family, font.bold, font.italic)
            }
            if let link = links.first(where: { $0.rect.insetBy(dx: -1, dy: -1).contains(CGPoint(x: rect.midX, y: rect.midY)) }) {
                glyphStyle.link = link.url
            }
            result.append(PDFGlyph(text: text, rect: rect, baseline: rect.maxY, style: glyphStyle))
        }
        return result
    }

    /// Where each character of the page's string is.
    ///
    /// `characterBounds(at:)` numbers characters differently from `string`:
    /// most line breaks aren't counted, some are, and ligatures shift things
    /// inside a line. So the two sequences are aligned like two versions of
    /// a text: the best path is the one where boxes have the size their
    /// letters should have, and new lines start at line breaks.
    static func characterRects(_ page: PDFPage, _ attributed: NSAttributedString) -> [CGRect] {
        let string = attributed.string as NSString
        let count = string.length
        // Unlike everything else in PDFKit, these boxes come already turned
        // by /Rotate, about the origin.
        let turned = page.bounds(for: .cropBox).applying(CGAffineTransform(rotationAngle: -CGFloat(page.rotation) * .pi / 180))
        let toPage = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -turned.minX, ty: turned.maxY)
        let raw = (0..<count).map { index -> CGRect in
            let box = page.characterBounds(at: index)
            return box == .zero ? .zero : box.applying(toPage)
        }
        let expected = expectedSizes(attributed)
        // The second letter of "fi" or "fl" often shares the first one's box.
        func isLigature(_ index: Int) -> Bool {
            index > 0 && string.character(at: index - 1) == 102 && [102, 105, 108].contains(string.character(at: index))
        }
        var skips = 0
        for index in 0..<count where isBreak(string.character(at: index)) || isLigature(index) { skips += 1 }
        // Shifts from -8 to every break and ligature skipped, and a few more.
        let lowest = -8, states = min(skips + 24, 3000)
        var score = [Float](repeating: -.greatestFiniteMagnitude, count: states)
        score[-lowest] = 0
        /// Which way each state was reached: change of shift, plus one.
        var steps = [Int8](repeating: 1, count: states * count)
        let jumps = (0..<count).map { index -> Bool in
            guard index > 0 else { return true }
            let a = raw[index - 1], b = raw[index]
            let size = max(a.height, b.height, a.width, b.width, 4)
            return b.minX < a.minX - 2 * size || abs(b.midY - a.midY) > 1.6 * size
        }
        var afterBreak = true
        // Only shifts near the best one so far are worth following.
        var leader = -lowest
        for index in 0..<count {
            let isBreak = isBreak(string.character(at: index))
            let skipCost: Float = isBreak ? 0 : isLigature(index) ? 0.5 : 5
            var next = [Float](repeating: -.greatestFiniteMagnitude, count: states)
            var bestState = leader, bestScore = -Float.greatestFiniteMagnitude
            for state in max(0, leader - 12)...min(states - 1, leader + 12) {
                // Stay, or skip a box or a character. Breaks usually skip one.
                var best = score[state] - (isBreak ? 0.3 : 0), step: Int8 = 1
                if state > 0, score[state - 1] - skipCost > best { (best, step) = (score[state - 1] - skipCost, 2) }
                if state + 1 < states, score[state + 1] - 5 > best { (best, step) = (score[state + 1] - 5, 0) }
                guard best > -.greatestFiniteMagnitude / 2 else { continue }
                steps[index * states + state] = step
                if !isBreak {
                    let position = index - (state + lowest)
                    if position < 0 || position >= count {
                        best -= 4
                    } else {
                        let box = raw[position], size = expected[index]
                        if size.height == 0 {
                            best += box.height < 0.05 * size.em ? 1 : -2
                        } else {
                            let off = 3 * abs(box.height - size.height) / size.em + 1.5 * abs(box.width - size.width) / size.em
                            best += box.height == 0 ? -2 : Float(1 - min(off, 2))
                        }
                        if jumps[position] != afterBreak { best -= afterBreak ? 1 : 3 }
                    }
                }
                next[state] = best
                if best > bestScore { (bestState, bestScore) = (state, best) }
            }
            score = next
            leader = bestState
            afterBreak = isBreak
        }
        var result = [CGRect](repeating: .zero, count: count)
        guard var state = score.indices.max(by: { score[$0] < score[$1] }) else { return result }
        for index in stride(from: count - 1, through: 0, by: -1) {
            let position = index - (state + lowest)
            if position >= 0, position < count { result[index] = raw[position] }
            state = min(max(state - (Int(steps[index * states + state]) - 1), 0), states - 1)
        }
        return result
    }

    private static func isBreak(_ unit: unichar) -> Bool { unit == 10 || unit == 13 }

    /// How big each character should be in its font: advance and ink height.
    private static func expectedSizes(_ attributed: NSAttributedString) -> [(width: CGFloat, height: CGFloat, em: CGFloat)] {
        let string = attributed.string as NSString
        var result = [(width: CGFloat, height: CGFloat, em: CGFloat)](repeating: (0, 0, 10), count: string.length)
        var known: [String: (CGFloat, CGFloat)] = [:]
        attributed.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            let font = (value as? NSFont) ?? NSFont.systemFont(ofSize: 10)
            let em = max(font.pointSize, 1)
            for index in range.location..<NSMaxRange(range) {
                let unit = string.character(at: index)
                if unit == 32 || unit == 160 || isBreak(unit) {
                    result[index] = (0, 0, em)
                    continue
                }
                let key = "\(font.fontName)|\(unit)"
                if known[key] == nil {
                    var glyph = CGGlyph(), character = unit, box = CGRect.zero, advance = CGSize.zero
                    if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) {
                        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &box, 1)
                        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
                        known[key] = (advance.width / em, box.height / em)
                    } else {
                        known[key] = (0.5, 0.55)
                    }
                }
                result[index] = (known[key]!.0 * em, max(known[key]!.1, 0.02) * em, em)
            }
        }
        return result
    }

    /// Ligatures spelled out; characters XML can't hold dropped.
    static func clean(_ text: String) -> String? {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFB00...0xFB06: result += String(scalar).precomposedStringWithCompatibilityMapping
            case 9: result += " "
            case 0..<32, 0x7F, 0xFFFC, 0xFFFE, 0xFFFF, 0x200B, 0xFEFF: continue
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result.isEmpty ? nil : result
    }

    private static func textStyle(_ attributes: [NSAttributedString.Key: Any]) -> PDFTextStyle {
        var style = PDFTextStyle()
        if let font = attributes[.font] as? NSFont {
            let name = font.fontName.lowercased()
            let traits = font.fontDescriptor.symbolicTraits
            style.bold = traits.contains(.bold) || ["bold", "black", "heavy", "semibold"].contains { name.contains($0) }
            style.italic = traits.contains(.italic) || name.contains("italic") || name.contains("oblique")
            style.size = max(1, (font.pointSize * 2).rounded() / 2)
            style.family = family(font.familyName ?? font.fontName)
        }
        style.color = (attributes[.foregroundColor] as? NSColor).flatMap { hex($0.cgColor) }
        return style
    }

    /// Names Word knows. System fonts have private names that it doesn't.
    private static func family(_ name: String) -> String {
        if name.hasPrefix(".") { return "Helvetica Neue" }
        return ["Times": "Times New Roman", "Courier": "Courier New"][name] ?? name
    }

    /// RRGGBB; nil for (nearly) black, which Word calls automatic.
    static func hex(_ color: CGColor) -> String? {
        guard let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let parts = rgb.components, parts.count >= 3 else { return nil }
        return hex(parts[0], parts[1], parts[2])
    }

    static func hex(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> String? {
        let bytes = [r, g, b].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return bytes.allSatisfy { $0 < 8 } ? nil : bytes.map { String(format: "%02X", $0) }.joined()
    }
}

// MARK: - Fonts

/// A font as the PDF names it. PDFKit swaps embedded fonts it can't find on
/// this Mac for Helvetica, which loses serifs, bold and line widths.
struct PDFFontInfo: Equatable {
    var family: String
    var bold: Bool
    var italic: Bool
    /// Glyph widths by character code, in thousandths; empty for composite fonts.
    var widths: [CGFloat] = []
    var firstCode = 0
    var bytesPerCode = 1

    init?(_ font: CGPDFDictionaryRef) {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &value), let value else { return nil }
        var name = String(cString: value)
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6 { name = String(name[name.index(after: plus)...]) }

        var source = font, array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(font, "DescendantFonts", &array), let array {
            var descendant: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(array, 0, &descendant), let descendant { source = descendant }
            bytesPerCode = 2
        } else if CGPDFDictionaryGetArray(font, "Widths", &array), let array {
            var first: CGPDFInteger = 0
            CGPDFDictionaryGetInteger(font, "FirstChar", &first)
            firstCode = first
            widths = (0..<CGPDFArrayGetCount(array)).map { index in
                var width: CGPDFReal = 0
                CGPDFArrayGetNumber(array, index, &width)
                return width
            }
        }
        var flags: CGPDFInteger = 0, descriptor: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(source, "FontDescriptor", &descriptor), let descriptor { CGPDFDictionaryGetInteger(descriptor, "Flags", &flags) }
        let lower = name.lowercased()
        bold = ["bold", "black", "heavy", "medi", "cmbx", "cmssbx", "demi"].contains { lower.contains($0) } || lower.hasSuffix("-bd") || flags & (1 << 18) != 0
        italic = ["ital", "obli", "slanted", "cmti", "cmmi", "cmsl"].contains { lower.contains($0) } || flags & (1 << 6) != 0
        family = Self.family(name, isFixed: flags & 1 != 0, isSerif: flags & 2 != 0)
    }

    /// The font to ask Word for: the same one if it's likely to have it,
    /// else one of the same kind with the same letter widths where possible.
    private static func family(_ name: String, isFixed: Bool, isSerif: Bool) -> String {
        let lower = name.lowercased().filter { $0.isLetter || $0.isNumber }
        let kinds: [(String, [String])] = [
            ("Courier New", ["courier", "nimbusmon", "cmtt", "lmmono", "sftt", "texgyrecursor", "liberationmono"]),
            ("Times New Roman", ["times", "nimbusrom", "cmr", "cmbx", "cmti", "cmmi", "cmsl", "cmcsc", "sfrm", "lmroman", "texgyretermes", "liberationserif", "stix"]),
            ("Arial", ["arialmt", "arial", "nimbussan", "liberationsans", "cmss", "lmsans", "texgyreheros"]),
        ]
        if lower.hasPrefix("arialnarrow") { return "Arial Narrow" }
        if lower.hasPrefix("arialblack") { return "Arial Black" }
        if let match = kinds.first(where: { $0.1.contains { lower.hasPrefix($0) } }) { return match.0 }
        if let font = NSFont(name: name, size: 12), let family = font.familyName, !family.hasPrefix(".") { return family }
        // Office fonts Word brings along, whether or not macOS has them.
        let office = ["Calibri", "Cambria", "Candara", "Consolas", "Constantia", "Corbel", "Aptos", "Garamond", "Tahoma", "Verdana",
                      "Georgia", "Century Gothic", "Book Antiqua", "Palatino Linotype", "Segoe UI", "Franklin Gothic Book"]
        if let match = office.first(where: { lower.hasPrefix($0.lowercased().filter { $0 != " " }) }) { return match }
        return isFixed ? "Courier New" : isSerif ? "Times New Roman" : "Arial"
    }
}

/// White space the PDF leaves between two letters, by moving on instead of
/// typing a space.
struct PDFWordGap {
    var x: CGFloat
    var y: CGFloat
    var width: CGFloat
}

/// Where each piece of text starts and in which font, to look fonts up by place.
struct PDFTextShows {
    struct Show {
        var start: CGPoint
        var font: PDFFontInfo
        var turn = 0
        var length = 1
        var isHidden = false
    }

    private var lines: [Int: [Show]] = [:]

    init(_ shows: [Show] = []) {
        for show in shows { lines[Int(show.start.y.rounded()), default: []].append(show) }
        for key in lines.keys { lines[key]!.sort { $0.start.x < $1.start.x } }
    }

    /// The piece of text with the glyph whose ink is centred on `point.x` and ends at `point.y`.
    func show(at point: CGPoint, size: CGFloat) -> Show? {
        guard !lines.isEmpty else { return nil }
        var best: (cost: CGFloat, show: Show)?
        // Ink may end well above the baseline (quotes) or below it (g, p).
        let row = Int(point.y.rounded())
        for y in (row - Int(size * 0.4) - 1)...(row + Int(size * 0.8) + 1) {
            guard let shows = lines[y], let show = shows.last(where: { $0.start.x <= point.x + 0.2 }) else { continue }
            let below = show.start.y - point.y
            let cost = (below < 0 ? -below : below * 0.8) + (point.x - show.start.x) * 0.02
            if cost < best?.cost ?? .infinity { best = (cost, show) }
        }
        return best?.show
    }
}

// MARK: - Lines, fills and images

/// Walks a page's drawing operators, noting where lines, filled boxes,
/// pictures and drawings are. Text is PDFKit's job.
final class PDFGraphicsScan {
    private(set) var rulings: [PDFRuling] = []
    private(set) var fills: [PDFFill] = []
    private(set) var images: [CGRect] = []
    private(set) var drawings: [CGRect] = []
    private(set) var dots: [CGRect] = []
    private(set) var shows: [PDFTextShows.Show] = []
    private(set) var gaps: [PDFWordGap] = []

    private struct State {
        var matrix: CGAffineTransform
        var stroke: String?
        var fill: String?
        var lineWidth: CGFloat = 1
        var font: PDFFontInfo?
        var fontSize: CGFloat = 1
        var leading: CGFloat = 0
        var characterSpacing: CGFloat = 0
        var wordSpacing: CGFloat = 0
        var scale: CGFloat = 1
        /// The part of the page that can be painted on.
        var clip = CGRect.infinite
        var strokeAlpha: CGFloat = 1
        var fillAlpha: CGFloat = 1
    }

    /// `W` takes effect once the path it follows has been painted.
    private var clipsNext = false
    /// Where the last letter ended, if its font's widths are known.
    private var lastEnd: CGPoint?
    private var state: State
    private var stack: [State] = []
    private var subpaths: [[CGPoint]] = []
    private var hasCurve = false
    private var depth = 0
    private var textMatrix = CGAffineTransform.identity
    private var lineMatrix = CGAffineTransform.identity
    private var fonts: [CGPDFDictionaryRef: PDFFontInfo?] = [:]
    /// Broken or hostile files can draw without end.
    private var budget = 400_000

    init(page: CGPDFPage, toPage: CGAffineTransform) {
        state = State(matrix: toPage)
        scan(CGPDFContentStreamCreateWithPage(page))
    }

    private func scan(_ stream: CGPDFContentStreamRef) {
        guard let table = Self.operators else { return }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
    }

    private nonisolated(unsafe) static let operators: CGPDFOperatorTableRef? = {
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) {
            CGPDFOperatorTableSetCallback(table, name, callback)
        }
        on("q") { _, info in me(info).push() }
        on("Q") { _, info in me(info).pop() }
        on("cm") { s, info in
            guard let v = numbers(s, 6) else { return }
            let scan = me(info)
            scan.state.matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(scan.state.matrix)
        }
        on("w") { s, info in if let v = numbers(s, 1) { me(info).state.lineWidth = v[0] } }
        on("m") { s, info in if let v = numbers(s, 2) { me(info).move(v[0], v[1]) } }
        on("l") { s, info in if let v = numbers(s, 2) { me(info).line(v[0], v[1]) } }
        on("c") { s, info in if let v = numbers(s, 6) { me(info).curve([v[0], v[1], v[2], v[3], v[4], v[5]]) } }
        on("v") { s, info in if let v = numbers(s, 4) { me(info).curve(v) } }
        on("y") { s, info in if let v = numbers(s, 4) { me(info).curve(v) } }
        on("h") { _, info in me(info).close() }
        on("re") { s, info in if let v = numbers(s, 4) { me(info).rect(v[0], v[1], v[2], v[3]) } }
        on("S") { _, info in me(info).paint(stroke: true, fill: false) }
        on("s") { _, info in me(info).close(); me(info).paint(stroke: true, fill: false) }
        on("f") { _, info in me(info).paint(stroke: false, fill: true) }
        on("F") { _, info in me(info).paint(stroke: false, fill: true) }
        on("f*") { _, info in me(info).paint(stroke: false, fill: true) }
        on("B") { _, info in me(info).paint(stroke: true, fill: true) }
        on("B*") { _, info in me(info).paint(stroke: true, fill: true) }
        on("b") { _, info in me(info).close(); me(info).paint(stroke: true, fill: true) }
        on("b*") { _, info in me(info).close(); me(info).paint(stroke: true, fill: true) }
        on("W") { _, info in me(info).clipsNext = true }
        on("W*") { _, info in me(info).clipsNext = true }
        on("gs") { s, info in me(info).setGraphicsState(s) }
        on("n") { _, info in me(info).paint(stroke: false, fill: false) }
        on("g") { s, info in me(info).state.fill = color(s) }
        on("rg") { s, info in me(info).state.fill = color(s) }
        on("k") { s, info in me(info).state.fill = color(s) }
        on("sc") { s, info in me(info).state.fill = color(s) }
        on("scn") { s, info in me(info).state.fill = color(s) }
        on("G") { s, info in me(info).state.stroke = color(s) }
        on("RG") { s, info in me(info).state.stroke = color(s) }
        on("K") { s, info in me(info).state.stroke = color(s) }
        on("SC") { s, info in me(info).state.stroke = color(s) }
        on("SCN") { s, info in me(info).state.stroke = color(s) }
        on("BT") { _, info in me(info).textMatrix = .identity; me(info).lineMatrix = .identity }
        on("Tf") { s, info in me(info).setFont(s) }
        on("Tc") { s, info in if let v = numbers(s, 1) { me(info).state.characterSpacing = v[0] } }
        on("Tw") { s, info in if let v = numbers(s, 1) { me(info).state.wordSpacing = v[0] } }
        on("Tz") { s, info in if let v = numbers(s, 1) { me(info).state.scale = v[0] / 100 } }
        on("TL") { s, info in if let v = numbers(s, 1) { me(info).state.leading = v[0] } }
        on("Tm") { s, info in
            guard let v = numbers(s, 6) else { return }
            me(info).lineMatrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            me(info).textMatrix = me(info).lineMatrix
        }
        on("Td") { s, info in if let v = numbers(s, 2) { me(info).nextLine(v[0], v[1]) } }
        on("TD") { s, info in if let v = numbers(s, 2) { me(info).state.leading = -v[1]; me(info).nextLine(v[0], v[1]) } }
        on("T*") { _, info in me(info).nextLine(0, -me(info).state.leading) }
        on("Tj") { s, info in me(info).showString(s) }
        on("'") { s, info in me(info).nextLine(0, -me(info).state.leading); me(info).showString(s) }
        on("\"") { s, info in me(info).nextLine(0, -me(info).state.leading); me(info).showString(s) }
        on("TJ") { s, info in me(info).showArray(s) }
        on("Do") { s, info in me(info).drawObject(s) }
        return table
    }()

    private static func me(_ info: UnsafeMutableRawPointer?) -> PDFGraphicsScan {
        Unmanaged<PDFGraphicsScan>.fromOpaque(info!).takeUnretainedValue()
    }

    /// The operator's last `count` operands, in the order written.
    private static func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
        var values = [CGFloat](repeating: 0, count: count)
        for index in stride(from: count - 1, through: 0, by: -1) {
            var value: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &value) else { return nil }
            values[index] = value
        }
        return values
    }

    /// Gray, RGB or CMYK by the number of operands; close enough for the
    /// special colour spaces.
    private static func color(_ scanner: CGPDFScannerRef) -> String? {
        var parts: [CGFloat] = []
        var value: CGPDFReal = 0
        while parts.count < 4, CGPDFScannerPopNumber(scanner, &value) { parts.insert(value, at: 0) }
        switch parts.count {
        case 1: return PDFPageReader.hex(parts[0], parts[0], parts[0])
        case 3: return PDFPageReader.hex(parts[0], parts[1], parts[2])
        case 4: return PDFPageReader.hex((1 - parts[0]) * (1 - parts[3]), (1 - parts[1]) * (1 - parts[3]), (1 - parts[2]) * (1 - parts[3]))
        default: return nil
        }
    }

    private func push() { if stack.count < 512 { stack.append(state) } }
    private func pop() { if let last = stack.popLast() { state = last } }

    private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(state.matrix) }

    private func move(_ x: CGFloat, _ y: CGFloat) { subpaths.append([point(x, y)]) }

    private func line(_ x: CGFloat, _ y: CGFloat) {
        budget -= 1
        guard budget > 0, !subpaths.isEmpty else { return }
        subpaths[subpaths.count - 1].append(point(x, y))
    }

    private func curve(_ v: [CGFloat]) {
        hasCurve = true
        for index in stride(from: 0, to: v.count, by: 2) { line(v[index], v[index + 1]) }
    }

    private func close() {
        guard let first = subpaths.last?.first else { return }
        subpaths[subpaths.count - 1].append(first)
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        budget -= 1
        guard budget > 0 else { return }
        subpaths.append([point(x, y), point(x + w, y), point(x + w, y + h), point(x, y + h), point(x, y)])
    }

    private func paint(stroke: Bool, fill: Bool) {
        defer {
            if clipsNext, let first = subpaths.first {
                state.clip = state.clip.intersection(subpaths.dropFirst().reduce(Self.bounds(first)) { $0.union(Self.bounds($1)) })
            }
            clipsNext = false
            subpaths = []
            hasCurve = false
        }
        let stroke = stroke && state.strokeAlpha > 0.01, fill = fill && state.fillAlpha > 0.01
        guard stroke || fill else { return }
        var slanted = hasCurve
        for path in subpaths where path.count > 1 {
            for (a, b) in zip(path, path.dropFirst()) where abs(a.x - b.x) > 1.5 && abs(a.y - b.y) > 1.5 { slanted = true }
        }
        let bounds = subpaths.filter { $0.count > 1 }.map(Self.bounds)
        if slanted {
            if let first = bounds.first {
                guard let all = visible(bounds.dropFirst().reduce(first) { $0.union($1) }) else { return }
                if max(all.width, all.height) < 8, min(all.width, all.height) > 1.5 { dots.append(all) }
                // Thin mitred edges are borders, not drawings.
                if min(all.width, all.height) <= 3 { addThin(all, color: fill ? state.fill : state.stroke) } else { drawings.append(all) }
            }
            return
        }
        for (path, whole) in zip(subpaths.filter { $0.count > 1 }, bounds) {
            if fill, let box = visible(whole) {
                let thin = min(box.width, box.height), long = max(box.width, box.height)
                if thin <= 3 || (thin <= 6 && long > 30 * thin) {
                    addThin(box, color: state.fill)
                } else {
                    // Black is nil: spell it out for a filled area.
                    fills.append(PDFFill(rect: box, color: state.fill ?? "000000"))
                }
            }
            if stroke {
                for (a, b) in zip(path, path.dropFirst()) {
                    addThin(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)), color: state.stroke)
                }
            }
        }
    }

    /// What's left of a shape inside the clip.
    private func visible(_ box: CGRect) -> CGRect? {
        let rest = box.intersection(state.clip.insetBy(dx: -0.5, dy: -0.5))
        return rest.isNull ? nil : rest
    }

    private func setGraphicsState(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?, dictionary: CGPDFDictionaryRef?
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name),
              CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { return }
        var alpha: CGPDFReal = 1
        if CGPDFDictionaryGetNumber(dictionary, "ca", &alpha) { state.fillAlpha = alpha }
        if CGPDFDictionaryGetNumber(dictionary, "CA", &alpha) { state.strokeAlpha = alpha }
    }

    private func addThin(_ whole: CGRect, color: String?) {
        guard let box = visible(whole) else { return }
        guard max(box.width, box.height) >= 4, color != "FFFFFF" else { return }
        // A stroked line has no height of its own.
        let thickness = min(box.width, box.height) > 0 ? min(box.width, box.height) : state.lineWidth
        rulings.append(box.width >= box.height
            ? PDFRuling(isHorizontal: true, position: box.midY, start: box.minX, end: box.maxX, color: color, thickness: thickness)
            : PDFRuling(isHorizontal: false, position: box.midX, start: box.minY, end: box.maxY, color: color, thickness: thickness))
    }

    private static func bounds(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private func setFont(_ scanner: CGPDFScannerRef) {
        guard let size = Self.numbers(scanner, 1) else { return }
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return }
        state.fontSize = size[0]
        state.font = nil
        var dictionary: CGPDFDictionaryRef?
        guard let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Font", name),
              CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { return }
        if fonts[dictionary] == nil { fonts[dictionary] = .some(PDFFontInfo(dictionary)) }
        state.font = fonts[dictionary] ?? nil
    }

    private func nextLine(_ x: CGFloat, _ y: CGFloat) {
        lineMatrix = CGAffineTransform(translationX: x, y: y).concatenating(lineMatrix)
        textMatrix = lineMatrix
    }

    private func noteShow(_ length: Int) {
        guard let font = state.font, shows.count < 100_000 else { return }
        let start = CGPoint.zero.applying(textMatrix).applying(state.matrix), next = CGPoint(x: 1, y: 0).applying(textMatrix).applying(state.matrix)
        let quarters = Int((atan2(next.y - start.y, next.x - start.x) / (.pi / 2)).rounded())
        if let end = lastEnd { noteGap(from: end, to: start) }
        let up = CGPoint(x: 0, y: state.fontSize).applying(textMatrix).applying(state.matrix), clip = state.clip
        let isHidden = quarters == 0 && (start.y < clip.minY || start.x > clip.maxX || start.y - 0.8 * hypot(up.x - start.x, up.y - start.y) > clip.maxY)
        shows.append(.init(start: start, font: font, turn: (quarters + 4) % 4, length: length, isHidden: isHidden))
    }

    private func noteGap(from end: CGPoint, to start: CGPoint) {
        let up = CGPoint(x: 0, y: state.fontSize).applying(textMatrix).applying(state.matrix)
        let size = hypot(up.x - pen.x, up.y - pen.y), width = start.x - end.x
        // A subscript starts lower; a word far off is another column.
        guard size > 1, abs(start.y - end.y) < 0.5 * size, width > 0.18 * size, width < 1.5 * size, gaps.count < 100_000 else { return }
        gaps.append(PDFWordGap(x: (start.x + end.x) / 2, y: max(start.y, end.y), width: width))
    }

    private var pen: CGPoint { CGPoint.zero.applying(textMatrix).applying(state.matrix) }

    private func advance(_ width: CGFloat) {
        textMatrix = CGAffineTransform(translationX: width * state.scale, y: 0).concatenating(textMatrix)
    }

    private func show(_ string: CGPDFStringRef) {
        let length = CGPDFStringGetLength(string)
        guard length > 0, let bytes = CGPDFStringGetBytePtr(string), let font = state.font else { return }
        var width: CGFloat = 0, isMeasured = true
        for index in stride(from: 0, to: length, by: font.bytesPerCode) {
            let code = Int(bytes[index]) - font.firstCode
            let known = font.widths.indices.contains(code) && font.bytesPerCode == 1
            if !known { isMeasured = false }
            width += (known ? font.widths[code] / 1000 : 0.5) * state.fontSize + state.characterSpacing
            if font.bytesPerCode == 1, bytes[index] == 32 { width += state.wordSpacing }
        }
        advance(width)
        lastEnd = isMeasured ? pen : nil
    }

    private func showString(_ scanner: CGPDFScannerRef) {
        var string: CGPDFStringRef?
        guard CGPDFScannerPopString(scanner, &string), let string else { return }
        noteShow(CGPDFStringGetLength(string))
        show(string)
    }

    private func showArray(_ scanner: CGPDFScannerRef) {
        var array: CGPDFArrayRef?
        guard CGPDFScannerPopArray(scanner, &array), let array else { return }
        noteShow(CGPDFArrayGetCount(array))
        for index in 0..<CGPDFArrayGetCount(array) {
            var string: CGPDFStringRef?, number: CGPDFReal = 0
            if CGPDFArrayGetString(array, index, &string), let string {
                show(string)
            } else if CGPDFArrayGetNumber(array, index, &number) {
                advance(-number / 1000 * state.fontSize)
                if let end = lastEnd, index + 1 < CGPDFArrayGetCount(array) { noteGap(from: end, to: pen) }
            }
        }
    }

    private func drawObject(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name else { return }
        let content = CGPDFScannerGetContentStream(scanner)
        guard let object = CGPDFContentStreamGetResource(content, "XObject", name) else { return }
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
        switch String(cString: subtype) {
        case "Image":
            if let box = visible(CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.matrix)), state.fillAlpha > 0.01 { images.append(box) }
        case "Form":
            guard depth < 12 else { return }
            depth += 1
            push()
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array, CGPDFArrayGetCount(array) == 6 {
                var v = [CGPDFReal](repeating: 0, count: 6)
                for index in 0..<6 { CGPDFArrayGetNumber(array, index, &v[index]) }
                state.matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(state.matrix)
            }
            if CGPDFDictionaryGetArray(dictionary, "BBox", &array), let array, CGPDFArrayGetCount(array) == 4 {
                var v = [CGPDFReal](repeating: 0, count: 4)
                for index in 0..<4 { CGPDFArrayGetNumber(array, index, &v[index]) }
                state.clip = state.clip.intersection(CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[2] - v[0]), height: abs(v[3] - v[1])).applying(state.matrix))
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            let saved = (stack, state)
            scan(CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, content))
            (stack, state) = saved
            pop()
            depth -= 1
        default:
            break
        }
    }
}
