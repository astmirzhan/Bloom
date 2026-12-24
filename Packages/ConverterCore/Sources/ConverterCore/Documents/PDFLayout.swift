import CoreGraphics
import CoreText
import Foundation

/// Turns the loose glyphs, lines and pictures of a PDF page into a document:
/// paragraphs, lists, tables and columns. A PDF stores only where each
/// letter goes, so all of this is inferred from the geometry.

struct DocRun: Equatable {
    var text: String
    var style: PDFTextStyle
}

struct DocParagraph {
    enum Alignment: String { case left, center, right, both }
    enum Marker: Equatable {
        case bullet
        /// "1." or "a)", kept as typed.
        case typed(String)
    }

    var runs: [DocRun]
    var alignment = Alignment.left
    /// From the region's left and right edges.
    var leftIndent: CGFloat = 0
    var rightIndent: CGFloat = 0
    /// Offset of the first line from `leftIndent`; negative hangs.
    var firstIndent: CGFloat = 0
    var spaceBefore: CGFloat = 0
    var lineHeight: CGFloat
    var marker: Marker?
    /// 1–3 for headings.
    var heading: Int?
    /// Tab stops from the region's left edge.
    var tabs: [(position: CGFloat, isRight: Bool)] = []
    /// Added after each letter, so lines are as wide as in the PDF even
    /// when Word's font isn't quite the same.
    var letterSpacing: CGFloat = 0
    var isRightToLeft = false

    var text: String { runs.map(\.text).joined() }
}

struct DocCell {
    var column: Int
    var columnSpan = 1
    /// Rows this cell covers; continued cells are listed with `isContinued`.
    var rowSpan = 1
    var isContinued = false
    var fill: String?
    /// Which sides have a line, and its colour.
    var top: String?, left: String?, bottom: String?, right: String?
    var paragraphs: [DocParagraph] = []
}

struct DocTable {
    var leftIndent: CGFloat
    var columnWidths: [CGFloat]
    var rows: [(height: CGFloat, cells: [DocCell])]
    var spaceBefore: CGFloat = 0
}

struct DocPicture {
    /// Where it is on the page.
    var rect: CGRect
    var isDrawing: Bool
    /// Text runs beside it, so it's placed on the page rather than in the text.
    var isFloating = false
    var spaceBefore: CGFloat = 0
    /// Left edge of the text region it's in.
    var regionLeft: CGFloat = 0
}

/// A line across the page, between paragraphs.
struct DocRule {
    var leftIndent: CGFloat
    var rightIndent: CGFloat
    var thickness: CGFloat
    var color: String?
    var spaceBefore: CGFloat = 0
}

enum DocBlock {
    case rule(DocRule)
    case paragraph(DocParagraph)
    case table(DocTable)
    case picture(DocPicture)
}

/// A stretch of page set in one column, or in two.
struct DocSection {
    var columns: [[DocBlock]]
    /// Space between two columns, and the left column's width.
    var gutter: CGFloat = 0
    var leftWidth: CGFloat = 0
}

/// Text that sits on one line without a wide gap.
struct PDFFragment {
    var glyphs: [PDFGlyph]
    var rect: CGRect
    var baseline: CGFloat
    /// Most common type size.
    var size: CGFloat

    init?(_ glyphs: [PDFGlyph]) {
        var glyphs = glyphs
        while glyphs.last?.isSpace == true { glyphs.removeLast() }
        while glyphs.first?.isSpace == true { glyphs.removeFirst() }
        guard !glyphs.isEmpty else { return nil }
        self.glyphs = glyphs
        let inked = glyphs.filter { !$0.isSpace }
        size = PDFLayout.mode(inked.map(\.style.size)) ?? 11
        // Letters like g and p reach below the baseline; most don't.
        baseline = PDFLayout.mode(inked.filter { !$0.style.isShifted }.map { ($0.rect.maxY * 2).rounded() / 2 }) ?? inked[0].rect.maxY
        let minX = glyphs.map(\.rect.minX).min()!, maxX = glyphs.map(\.rect.maxX).max()!
        rect = CGRect(x: minX, y: baseline - 0.8 * size, width: maxX - minX, height: size)
    }

    var text: String { glyphs.map(\.text).joined() }
    var isBold: Bool { glyphs.allSatisfy { $0.isSpace || $0.style.bold } }
}

struct PDFLayout {
    let size: CGSize
    var fragments: [PDFFragment]
    var tables: [RuledTable] = []
    var openTables: [OpenTable] = []
    var pictures: [DocPicture] = []
    /// Horizontal lines that belong to no table and underline nothing.
    var rules: [PDFRuling] = []
    /// Words of the whole document, to tell hyphenation from hyphens.
    var words: Set<String> = []
    /// Type size of most of the document, and heading sizes, largest first.
    var bodySize: CGFloat = 11
    var headingSizes: [CGFloat] = []

    static func mode<T: Hashable & Comparable>(_ values: [T]) -> T? {
        Dictionary(grouping: values, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }

    static func median(_ values: [CGFloat]) -> CGFloat {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }

    // MARK: - Reading a page

    init(_ content: PDFPageContent) {
        size = content.size
        fragments = []
        let area = size.width * size.height
        // A picture behind the whole page is a background or a scan with a
        // text layer: the text is what matters.
        let images = Self.merged(content.images.filter { $0.width * $0.height < 0.8 * area }, distance: 0.5)
        let vertical = content.rulings.filter { !$0.isHorizontal }
        let isTableBackground = { (glyph: PDFGlyph, rect: CGRect) in rect.contains(CGPoint(x: glyph.rect.midX, y: glyph.rect.midY)) }
        let curves = content.drawings.filter { drawing in
            drawing.width * drawing.height < 0.8 * area && !images.contains { $0.insetBy(dx: -4, dy: -4).contains(drawing) }
        }

        tables = RuledTable.find(content.rulings, fills: content.fills, page: size)
        openTables = OpenTable.find(content.rulings, fragments: Self.fragments(content.glyphs, vertical: vertical))
        tables.removeAll { table in openTables.contains { $0.rect.insetBy(dx: -6, dy: -6).intersects(table.rect) } }
        // Tall brackets are put together from pieces no other font has. A
        // table full of them can't be typed in Word, only shown.
        let pieces = content.glyphs.filter { $0.text.unicodeScalars.contains { (0xF8E6...0xF8FE).contains($0.value) } }
        let formulas = openTables.map(\.rect).filter { table in pieces.filter { isTableBackground($0, table) }.count >= 4 }
        openTables.removeAll { formulas.contains($0.rect) }
        // A chart's axes and a diagram's joined boxes look like tables.
        tables.removeAll { table in
            guard table.cellCount > 1 else { return false }
            let inside = curves.filter { $0.intersects(table.rect) }
            let covered = inside.map { $0.intersection(table.rect) }.map { $0.width * $0.height }.reduce(0, +)
            return covered > 0.25 * table.rect.width * table.rect.height || (table.isPatchy && curves.contains { $0.insetBy(dx: -14, dy: -14).intersects(table.rect) })
        }
        let grids = tables.filter { $0.cellCount > 1 }.map(\.rect) + openTables.map(\.rect) + formulas
        let shapes = content.fills.map(\.rect) + content.rulings.filter { $0.length < 0.6 * size.width }.map(\.box)
        let parts = (curves + shapes.filter { $0.width * $0.height < 0.5 * area }).filter { part in
            !grids.contains { $0.insetBy(dx: -3, dy: -3).contains(CGPoint(x: part.midX, y: part.midY)) }
        }
        let groups = Self.merged(parts, distance: 8).filter { $0.width >= 24 && $0.height >= 24 }
        var drawings = groups.filter { group in
            let own = curves.filter { group.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            let boxes = shapes.filter { group.contains(CGPoint(x: $0.midX, y: $0.midY)) }.count
            guard own.contains(where: { $0.width >= 24 && $0.height >= 24 }) || (own.count >= 3 && boxes >= 3) else { return false }
            // Rounded boxes round text aren't illustrations.
            let letters = content.glyphs.filter { !$0.isSpace && isTableBackground($0, group) }.count
            return CGFloat(letters) * 60 < group.width * group.height * (boxes >= 3 ? 0.8 : 0.35)
        }
        // A column of plain boxes beside a drawing is part of the figure.
        for group in groups where !drawings.contains(group) && group.height >= 60 {
            if drawings.contains(where: { other in
                let shared = min(other.maxY, group.maxY) - max(other.minY, group.minY)
                return shared > 0.5 * group.height && max(group.minX - other.maxX, other.minX - group.maxX) < 36
            }) { drawings.append(group) }
        }
        let shown = Self.sideBySide(drawings.map { Self.withLabels($0, content.glyphs, rulings: content.rulings) }, content.glyphs) + formulas
        tables.removeAll { table in shown.contains { $0.intersects(table.rect) } }
        openTables.removeAll { table in shown.contains { $0.contains(CGPoint(x: table.rect.midX, y: table.rect.midY)) } }
        pictures = images.map { DocPicture(rect: $0, isDrawing: false) } + shown.map { DocPicture(rect: $0, isDrawing: true) }

        let covered = pictures.map(\.rect)
        var glyphs = content.glyphs.filter { glyph in !covered.contains { isTableBackground(glyph, $0) } }
        let loose = content.rulings.filter { ruling in
            let start = CGPoint(x: ruling.start + 1, y: ruling.position)
            return ruling.isHorizontal && !(tables.map(\.rect) + openTables.map(\.rect) + covered).contains { $0.insetBy(dx: -2, dy: -2).contains(start) }
        }
        rules = Self.markUnderlines(&glyphs, rulings: loose).filter { $0.length > 40 }
        fragments = Self.fragments(glyphs, vertical: vertical)
        addDrawnBullets((content.dots + content.fills.map(\.rect)).filter { dot in !covered.contains { $0.intersects(dot) } })
        tables = tables.filter { table in
            let count = fragments.filter { table.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }.count
            // A frame round the page or an empty box isn't a table.
            return count > 0 && !(table.cellCount == 1 && table.rect.height > 0.6 * size.height)
        }
    }

    /// Grows a drawing over the short labels set right beside it (axis
    /// titles, names of boxes), but not over its caption or the text.
    private static func withLabels(_ drawing: CGRect, _ glyphs: [PDFGlyph], rulings: [PDFRuling]) -> CGRect {
        // Axes and ticks that touch the curves come first.
        var drawing = drawing
        for _ in 0..<2 {
            for line in rulings where line.length < 1.6 * max(drawing.width, drawing.height) {
                let box = line.isHorizontal ? CGRect(x: line.start, y: line.position - 0.5, width: line.length, height: 1)
                    : CGRect(x: line.position - 0.5, y: line.start, width: 1, height: line.length)
                if drawing.insetBy(dx: -3, dy: -3).intersects(box) { drawing = drawing.union(box) }
            }
        }
        let vertical = rulings.filter { !$0.isHorizontal }
        let near = drawing.insetBy(dx: -40, dy: -24)
        // Whole lines first: half a caption looks like a short label.
        let labels = fragments(glyphs, vertical: vertical).filter { near.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        var result = drawing
        for _ in 0..<2 {
            for label in labels where label.rect.width < 0.5 * drawing.width && label.text.count < 24
                && label.text.range(of: "^(fig|table|рис|табл|сурет)", options: [.regularExpression, .caseInsensitive]) == nil
                && result.insetBy(dx: -9, dy: -7).intersects(label.rect) {
                result = result.union(label.rect.insetBy(dx: -1, dy: -2))
            }
        }
        return result
    }

    /// Parts of one figure drawn next to each other become one picture,
    /// unless there's running text between them.
    private static func sideBySide(_ pictures: [CGRect], _ glyphs: [PDFGlyph]) -> [CGRect] {
        var result: [CGRect] = []
        for picture in pictures.sorted(by: { $0.minX < $1.minX }) {
            if let index = result.firstIndex(where: { other in
                let shared = min(other.maxY, picture.maxY) - max(other.minY, picture.minY)
                guard shared > 0.5 * min(other.height, picture.height), picture.minX - other.maxX < 48 else { return false }
                let whole = other.union(picture)
                let added = glyphs.filter { glyph in
                    let point = CGPoint(x: glyph.rect.midX, y: glyph.rect.midY)
                    return !glyph.isSpace && whole.contains(point) && !other.contains(point) && !picture.contains(point)
                }.count
                return added < 60
            }) {
                result[index] = result[index].union(picture)
            } else {
                result.append(picture)
            }
        }
        return result
    }

    /// Groups rectangles that touch or nearly do.
    static func merged(_ rects: [CGRect], distance: CGFloat) -> [CGRect] {
        var result: [CGRect] = []
        for rect in rects.prefix(4000) {
            var current = rect
            while let index = result.firstIndex(where: { $0.insetBy(dx: -distance, dy: -distance).intersects(current) }) {
                current = current.union(result.remove(at: index))
            }
            result.append(current)
        }
        return result
    }

    /// Browsers draw list bullets as small discs instead of typing them.
    private mutating func addDrawnBullets(_ shapes: [CGRect]) {
        for shape in shapes where shape.width > 1.5 && shape.width < 8 && abs(shape.width - shape.height) < 1 {
            guard let index = fragments.indices.filter({ index in
                let line = fragments[index]
                let gap = line.rect.minX - shape.maxX
                return gap > 1 && gap < 2.5 * line.size && shape.midY > line.baseline - 0.75 * line.size && shape.midY < line.baseline
            }).min(by: { fragments[$0].rect.minX < fragments[$1].rect.minX }), Self.marker(in: fragments[index].text) == nil else { continue }
            let line = fragments[index]
            var style = line.glyphs[0].style
            (style.bold, style.italic, style.underline, style.link) = (false, false, false, nil)
            let bullet = PDFGlyph(text: "•", rect: CGRect(x: shape.minX, y: line.baseline - 0.5 * line.size, width: shape.width, height: 0.5 * line.size),
                                  baseline: line.baseline, style: style)
            let space = PDFGlyph(text: " ", rect: CGRect(x: shape.maxX, y: line.baseline, width: line.rect.minX - shape.maxX, height: 0),
                                 baseline: line.baseline, style: style)
            if let joined = PDFFragment([bullet, space] + line.glyphs) { fragments[index] = joined }
        }
    }

    /// Returns the lines that underline nothing.
    private static func markUnderlines(_ glyphs: inout [PDFGlyph], rulings: [PDFRuling]) -> [PDFRuling] {
        guard !rulings.isEmpty else { return [] }
        var used = Set<Int>()
        for index in glyphs.indices {
            let glyph = glyphs[index]
            if let line = rulings.firstIndex(where: { $0.start - 1 <= glyph.rect.midX && $0.end + 1 >= glyph.rect.midX
                && $0.position - glyph.rect.maxY > -glyph.style.size * 0.25 && $0.position - glyph.rect.maxY < glyph.style.size * 0.25 }) {
                glyphs[index].style.underline = true
                used.insert(line)
            }
        }
        return rulings.indices.filter { !used.contains($0) }.map { rulings[$0] }
    }

    /// Splits the glyphs into fragments, adding spaces the PDF only implies.
    static func fragments(_ glyphs: [PDFGlyph], vertical: [PDFRuling]) -> [PDFFragment] {
        var result: [PDFFragment] = []
        var current: [PDFGlyph] = []
        var last: PDFGlyph?
        var isRightToLeft = false
        func finish() {
            if let fragment = PDFFragment(current) { result.append(fragment) }
            current = []
            last = nil
            isRightToLeft = false
        }
        for var glyph in glyphs {
            if glyph.isSpace {
                if !current.isEmpty { current.append(glyph) }
                continue
            }
            if let previous = last {
                let base = current.last { !$0.isSpace && !$0.style.isShifted } ?? previous
                let size = max(previous.style.size, glyph.style.size)
                let gap = glyph.rect.minX - previous.rect.maxX
                let overlap = min(previous.rect.maxY, glyph.rect.maxY) - max(previous.rect.minY, glyph.rect.minY)
                // An index below may follow one above, starting further left.
                let isIndex = previous.style.isShifted && glyph.style.size < base.style.size * 0.8
                    && abs(glyph.rect.midY - base.rect.midY) < base.style.size * 0.62 && gap > -2.5 * base.style.size
                let sameLine = isIndex || abs(glyph.rect.midY - previous.rect.midY) < size * 0.62 && overlap > -size * 0.45
                let ruled = gap > 0 && vertical.contains {
                    $0.position > previous.rect.maxX - 1 && $0.position < glyph.rect.minX + 1 && $0.start < glyph.rect.midY && $0.end > glyph.rect.midY
                }
                if sameLine, !ruled, isRightToLeft || glyph.isRightToLeft {
                    // Letters run leftwards and Latin words jump about: the
                    // PDF's own order is the reading order.
                } else if !sameLine || gap > 1.5 * size || (gap < -1.2 * size && !isIndex) || ruled {
                    finish()
                } else {
                    // Smaller type raised above the line.
                    if glyph.style.size < base.style.size * 0.8, base.rect.maxY - glyph.rect.maxY > base.style.size * 0.2 {
                        glyph.style.superscript = true
                        glyph.style.size = base.style.size
                    } else if glyph.style.size < base.style.size * 0.8, glyph.rect.midY > base.rect.midY + base.style.size * 0.05,
                              glyph.rect.maxY > base.rect.maxY + base.style.size * 0.06 || base.text.contains(where: "gjpqy,;()[]{}Qfβ".contains) {
                        glyph.style.isSubscript = true
                        glyph.style.size = base.style.size
                    }
                    if gap > 0.22 * size, current.last?.isSpace == false {
                        current.append(PDFGlyph(text: " ", rect: CGRect(x: previous.rect.maxX, y: previous.rect.maxY, width: gap, height: 0),
                                                baseline: previous.baseline, style: previous.style))
                    }
                }
            }
            current.append(glyph)
            last = glyph
            if glyph.isRightToLeft { isRightToLeft = true }
        }
        finish()
        return result
    }

    // MARK: - Sections and columns

    /// Everything on the page in reading order. `margins` are the page's
    /// text edges.
    func sections(left: CGFloat, right: CGFloat, top: CGFloat) -> [DocSection] {
        var layout = self
        let areas = tables.map(\.rect) + openTables.map(\.rect)
        let inTable = tables.map { table in fragments.filter { table.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } }
        layout.fragments = fragments.filter { fragment in
            !areas.contains { $0.contains(CGPoint(x: fragment.rect.midX, y: fragment.rect.midY)) }
        }
        var items: [Item] = zip(tables, inTable).map { .ruled($0, $1) }
        items += openTables.map { table in .open(table, fragments.filter { table.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }) }
        for (index, var picture) in pictures.enumerated() {
            picture.isFloating = layout.fragments.contains {
                min($0.rect.maxY, picture.rect.maxY) - max($0.rect.minY, picture.rect.minY) > $0.rect.height * 0.5
            } || pictures.enumerated().contains { other, neighbour in
                // Of pictures in a row, only the tallest takes up room.
                let shared = min(neighbour.rect.maxY, picture.rect.maxY) - max(neighbour.rect.minY, picture.rect.minY)
                return other != index && shared > 0.5 * picture.rect.height && (neighbour.rect.height, index) > (picture.rect.height, other)
            }
            items.append(.picture(picture))
        }
        items += layout.fragments.map(Item.text) + rules.map(Item.rule)
        return split(items, left: left, right: right, top: top)
    }

    enum Item {
        case text(PDFFragment)
        case ruled(RuledTable, [PDFFragment])
        case open(OpenTable, [PDFFragment])
        case picture(DocPicture)
        case rule(PDFRuling)

        var rect: CGRect {
            switch self {
            case .text(let fragment): return fragment.rect
            case .ruled(let table, _): return table.rect
            case .open(let table, _): return table.rect
            case .picture(let picture): return picture.rect
            case .rule(let line): return CGRect(x: line.start, y: line.position - 0.5, width: line.length, height: 1)
            }
        }
    }

    private func split(_ items: [Item], left: CGFloat, right: CGFloat, top: CGFloat) -> [DocSection] {
        guard !items.isEmpty else { return [] }
        guard let band = columnBand(items, left: left, right: right) else {
            return [DocSection(columns: [blocks(items, left: left, right: right, top: top)])]
        }
        let above = items.filter { $0.rect.midY < band.top }
        let below = items.filter { $0.rect.midY > band.bottom }
        let inside = items.filter { $0.rect.midY >= band.top && $0.rect.midY <= band.bottom }
        let leftItems = inside.filter { $0.rect.midX < band.x }, rightItems = inside.filter { $0.rect.midX >= band.x }
        let leftEnd = leftItems.map(\.rect.maxX).max() ?? band.x, rightStart = rightItems.map(\.rect.minX).min() ?? band.x
        let start = above.map(\.rect.maxY).max() ?? top
        let columns = DocSection(columns: [blocks(leftItems, left: left, right: leftEnd, top: start),
                                           blocks(rightItems, left: rightStart, right: right, top: start)],
                                 gutter: rightStart - leftEnd, leftWidth: leftEnd - left)
        return split(above, left: left, right: right, top: top) + [columns]
            + split(below, left: left, right: right, top: inside.map(\.rect.maxY).max() ?? start)
    }

    /// The tallest stretch with running text on both sides of an empty
    /// vertical strip near the middle.
    private func columnBand(_ items: [Item], left: CGFloat, right: CGFloat) -> (x: CGFloat, top: CGFloat, bottom: CGFloat)? {
        let sorted = items.sorted { $0.rect.minY < $1.rect.minY }
        let width = right - left
        // Labels round a figure say nothing about where the text ends.
        func isLabel(_ rect: CGRect) -> Bool { pictures.contains { $0.rect.insetBy(dx: -14, dy: -14).intersects(rect) } }
        guard width > 200, sorted.count >= 8 else { return nil }
        var best: (x: CGFloat, top: CGFloat, bottom: CGFloat, count: Int)?
        for x in stride(from: left + 0.3 * width, through: left + 0.7 * width, by: 3) {
            var run: [CGRect] = []
            func consider() {
                defer { run = [] }
                let l = run.filter { $0.midX < x }, r = run.filter { $0.midX >= x }
                guard l.count >= 4, r.count >= 4, let l0 = l.first, let r0 = r.first else { return }
                let line = Self.median(run.map(\.height)) * 1.5
                let top = max(l0.minY, r0.minY) - line * 0.6
                // Each side runs on to its last line that fills the column,
                // plus the short line that ends its paragraph. Whatever is
                // below (a heading, a table) isn't part of the columns.
                func end(_ side: [CGRect], _ width: CGFloat) -> (y: CGFloat, count: Int, widths: [CGFloat]) {
                    let side = side.filter { $0.midY > top }
                    var y = side.first?.maxY ?? top, previous = y, count = 0, widths: [CGFloat] = [], afterWide = false
                    var narrow = 0, lastNarrow = -CGFloat.infinity
                    for rect in side {
                        if rect.minY - previous > line * 4 { break }
                        let isWide = rect.width > 0.55 * width
                        if !isWide, isLabel(rect) {
                            previous = max(previous, rect.maxY)
                            continue
                        }
                        if isWide || (afterWide && rect.minY - previous < line * 0.45) { y = max(y, rect.maxY) }
                        if isWide {
                            narrow = 0
                        } else if rect.minY - lastNarrow > line * 0.5 {
                            (narrow, lastNarrow) = (narrow + 1, rect.minY)
                        }
                        if narrow == 3 { break }
                        afterWide = isWide
                        previous = max(previous, rect.maxY)
                        count += 1
                        widths.append(rect.width)
                    }
                    return (y, count, widths)
                }
                let a = end(l, x - left), b = end(r, right - x)
                guard a.count >= 4, b.count >= 4 else { return }
                // Lines that mostly fill their column; table cells don't.
                let leftWidth = x - left, rightWidth = right - x
                guard Self.median(a.widths) > 0.55 * leftWidth, Self.median(b.widths) > 0.55 * rightWidth else { return }
                let bottom = max(a.y, b.y) + 1
                if a.count + b.count > (best?.count ?? 0) { best = (x, top, bottom, a.count + b.count) }
            }
            for item in sorted {
                let rect = item.rect
                if rect.minX < x + 3 && rect.maxX > x - 3 { consider() } else { run.append(rect) }
            }
            consider()
        }
        return best.map { ($0.x, $0.top, $0.bottom) }
    }

    // MARK: - Blocks

    private struct Row {
        var fragments: [PDFFragment]
        var baseline: CGFloat { fragments[0].baseline }
        var size: CGFloat { fragments.map(\.size).max()! }
        var minX: CGFloat { fragments[0].rect.minX }
        var maxX: CGFloat { fragments.last!.rect.maxX }
    }

    private func rows(_ fragments: [PDFFragment]) -> [Row] {
        var rows: [Row] = []
        for fragment in fragments.sorted(by: { $0.baseline < $1.baseline }) {
            if let last = rows.last, abs(last.baseline - fragment.baseline) < 0.35 * min(last.size, fragment.size) {
                rows[rows.count - 1].fragments.append(fragment)
            } else {
                rows.append(Row(fragments: [fragment]))
            }
        }
        for index in rows.indices {
            rows[index].fragments.sort { $0.rect.minX < $1.rect.minX }
            rows[index].fragments = Self.joinMarkers(rows[index].fragments)
        }
        return rows
    }

    /// A bullet or number far from its text is still part of that line.
    private static func joinMarkers(_ fragments: [PDFFragment]) -> [PDFFragment] {
        guard fragments.count >= 2, marker(in: fragments[0].text + " x") != nil,
              fragments[1].rect.minX - fragments[0].rect.maxX < 4 * fragments[0].size else { return fragments }
        let space = PDFGlyph(text: " ", rect: CGRect(x: fragments[0].rect.maxX, y: fragments[0].baseline,
                                                     width: fragments[1].rect.minX - fragments[0].rect.maxX, height: 0),
                             baseline: fragments[0].baseline, style: fragments[1].glyphs[0].style)
        guard var joined = PDFFragment(fragments[0].glyphs + [space] + fragments[1].glyphs) else { return fragments }
        joined.baseline = fragments[1].baseline
        joined.size = fragments[1].size
        return [joined] + fragments.dropFirst(2)
    }

    /// The list marker a line starts with, and how many characters it and
    /// the space after it take.
    static func marker(in text: String) -> (marker: DocParagraph.Marker, length: Int)? {
        let characters = Array(text)
        guard characters.count > 2 else { return nil }
        if "•◦▪●○‣∙·■□➢✓".contains(characters[0]) || ("–-*".contains(characters[0]) && characters[1] == " ") {
            let spaces = characters.dropFirst().prefix { $0 == " " }.count
            return (.bullet, 1 + spaces)
        }
        let digits = characters.prefix { $0.isASCII && $0.isNumber }.count
        let label = digits > 0 ? digits : (characters[0].isLetter ? 1 : 0)
        guard label > 0, label <= 3, characters.count > label + 2, ".)".contains(characters[label]), characters[label + 1] == " " else { return nil }
        // "A. Smith" is a name as often as a list.
        if digits == 0 && !(characters[0].isLowercase && characters[label] == ")") { return nil }
        let spaces = characters.dropFirst(label + 1).prefix { $0 == " " }.count
        return (.typed(String(characters.prefix(label + 1))), label + 1 + spaces)
    }

    private func blocks(_ items: [Item], left: CGFloat, right: CGFloat, top: CGFloat) -> [DocBlock] {
        var result: [DocBlock] = []
        var bottom = top
        var pending: [PDFFragment] = [], lines: [PDFRuling] = []

        func flush() {
            guard !pending.isEmpty || !lines.isEmpty else { return }
            let rows = rows(pending)
            pending = []
            lines.sort { $0.position < $1.position }
            func addLine() {
                let line = lines.removeFirst()
                result.append(.rule(DocRule(leftIndent: line.start - left, rightIndent: right - line.end, thickness: line.thickness, color: line.color,
                                            spaceBefore: max(0, line.position - line.thickness / 2 - bottom))))
                bottom = max(bottom, line.position + line.thickness / 2 + 1)
            }
            var plain: [Row] = []
            func flushPlain() {
                guard !plain.isEmpty else { return }
                for paragraph in paragraphs(plain, left: left, right: right, bottom: &bottom) { result.append(.paragraph(paragraph)) }
                plain = []
            }
            var index = 0
            while index < rows.count {
                if let found = alignedTable(rows, from: index, left: left, right: right) {
                    flushPlain()
                    var table = found.table
                    let first = rows[index]
                    while let line = lines.first, line.position < first.baseline - 2.2 * first.size { addLine() }
                    // Lines above, between and below the rows become their borders.
                    while let line = lines.first, line.position < rows[found.end - 1].baseline + 1.4 * rows[found.end - 1].size {
                        lines.removeFirst()
                        let above = found.baselines.firstIndex { $0 > line.position } ?? table.rows.count
                        let row = max(0, above - 1)
                        for cell in table.rows[row].cells.indices {
                            let column = table.rows[row].cells[cell].column
                            let start = left + table.leftIndent + table.columnWidths[..<column].reduce(0, +)
                            let middle = start + table.columnWidths[column] / 2
                            guard line.start <= middle, line.end >= middle else { continue }
                            if above == 0 { table.rows[row].cells[cell].top = line.color ?? "000000" } else { table.rows[row].cells[cell].bottom = line.color ?? "000000" }
                        }
                    }
                    table.spaceBefore = max(0, first.baseline - first.size - bottom)
                    result.append(.table(table))
                    bottom = rows[found.end - 1].baseline + 0.3 * rows[found.end - 1].size
                    index = found.end
                } else {
                    while let line = lines.first, line.position < rows[index].baseline - 0.4 * rows[index].size {
                        flushPlain()
                        addLine()
                    }
                    plain.append(rows[index])
                    index += 1
                }
            }
            flushPlain()
            while !lines.isEmpty { addLine() }
        }

        for item in items.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            switch item {
            case .text(let fragment):
                pending.append(fragment)
            case .rule(let line):
                lines.append(line)
            case .ruled(let ruled, let inside):
                flush()
                var table = ruled.document(inside, layout: self, left: left)
                table.spaceBefore = max(0, ruled.rect.minY - bottom)
                result.append(.table(table))
                bottom = ruled.rect.maxY
            case .open(let open, let inside):
                flush()
                var table = open.document(rows(inside).map(\.fragments), layout: self, left: left)
                table.spaceBefore = max(0, open.rect.minY - bottom)
                result.append(.table(table))
                bottom = open.rect.maxY
            case .picture(var picture):
                picture.regionLeft = left
                if picture.isFloating {
                    // Anchored where it is; the text flows on regardless.
                    result.append(.picture(picture))
                } else {
                    flush()
                    picture.spaceBefore = max(0, picture.rect.minY - bottom)
                    result.append(.picture(picture))
                    bottom = picture.rect.maxY
                }
            }
        }
        flush()
        return result
    }

    // MARK: - Tables without lines

    /// Consecutive rows whose pieces line up in columns.
    private func alignedTable(_ rows: [Row], from start: Int, left: CGFloat, right: CGFloat) -> (table: DocTable, end: Int, baselines: [CGFloat])? {
        guard rows[start].fragments.count >= 2 else { return nil }
        var columns = rows[start].fragments.map { (min: $0.rect.minX, max: $0.rect.maxX) }
        var members = [(row: rows[start], columns: Array(columns.indices))]
        var end = start + 1
        while end < rows.count {
            let row = rows[end], previous = rows[end - 1]
            let gap = row.baseline - previous.baseline
            guard gap < 3.2 * max(row.size, previous.size) else { break }
            // One piece alone is a cell's second line, not the next paragraph.
            if row.fragments.count == 1, gap > 1.5 * row.size { break }
            var placed: [Int] = [], widened = columns
            for fragment in row.fragments {
                let hits = columns.indices.filter { fragment.rect.minX < columns[$0].max + 2 && fragment.rect.maxX > columns[$0].min - 2 }
                guard hits.count == 1 else { placed = []; break }
                widened[hits[0]].min = min(widened[hits[0]].min, fragment.rect.minX)
                widened[hits[0]].max = max(widened[hits[0]].max, fragment.rect.maxX)
                placed.append(hits[0])
            }
            guard !placed.isEmpty, Set(placed).count == placed.count else { break }
            if row.fragments.count == 1, placed[0] == 0, columns.count > 1, row.fragments[0].rect.width > 0.6 * (right - left) { break }
            guard zip(widened, widened.dropFirst()).allSatisfy({ $0.max + 4 < $1.min }) else { break }
            columns = widened
            members.append((row, placed))
            end += 1
        }
        while let last = members.last, last.row.fragments.count == 1 {
            members.removeLast()
            end -= 1
        }
        // Two lines with a gap happen by chance (a date opposite an address).
        guard members.count >= (columns.count >= 3 ? 2 : 3),
              members.filter({ $0.row.fragments.count >= 2 }).count * 2 > members.count else { return nil }

        var edges = [min(left, columns[0].min)]
        for (a, b) in zip(columns, columns.dropFirst()) { edges.append(max(a.max + 2, b.min - 6)) }
        edges.append(max(right, columns.last!.max + 2))
        var table = DocTable(leftIndent: edges[0] - left, columnWidths: zip(edges, edges.dropFirst()).map { $1 - $0 }, rows: [])
        var bottom = members[0].row.baseline - members[0].row.size
        for (row, placed) in members {
            var cells = columns.indices.map { DocCell(column: $0) }
            var rowBottom = bottom
            for (fragment, column) in zip(row.fragments, placed) {
                var cellBottom = bottom
                let single = Row(fragments: [fragment])
                var paragraph = paragraphs([single], left: edges[column], right: edges[column + 1], bottom: &cellBottom, inCell: true)[0]
                paragraph.alignment = Self.columnAlignment(members.flatMap { m in zip(m.row.fragments, m.columns).filter { $0.1 == column }.map(\.0.rect) })
                Self.place(&paragraph, fragment.rect, left: edges[column], right: edges[column + 1])
                cells[column].paragraphs = [paragraph]
                rowBottom = max(rowBottom, cellBottom)
            }
            table.rows.append((rowBottom - bottom, cells))
            bottom = rowBottom
        }
        return (table, end, members.map(\.row.baseline))
    }

    /// How a column of cells is set, from which edges line up.
    static func columnAlignment(_ rects: [CGRect]) -> DocParagraph.Alignment {
        guard rects.count > 1 else { return .left }
        func spread(_ values: [CGFloat]) -> CGFloat { values.max()! - values.min()! }
        let l = spread(rects.map(\.minX)), r = spread(rects.map(\.maxX)), c = spread(rects.map(\.midX))
        if l <= 2 { return .left }
        if r <= 2 { return .right }
        return c <= 3 ? .center : .left
    }

    static func place(_ paragraph: inout DocParagraph, _ rect: CGRect, left: CGFloat, right: CGFloat) {
        paragraph.leftIndent = paragraph.alignment == .left ? max(0, rect.minX - left) : 0
        paragraph.rightIndent = paragraph.alignment == .right ? max(0, right - rect.maxX) : paragraph.alignment == .left ? -8 : 0
        paragraph.firstIndent = 0
        if paragraph.alignment == .center {
            // Centred on where it was, which needn't be the cell's middle.
            let shift = (rect.minX - left) - (right - rect.maxX)
            paragraph.leftIndent = max(0, shift) - 6
            paragraph.rightIndent = max(0, -shift) - 6
        }
    }

    // MARK: - Paragraphs

    /// Joins lines into paragraphs. `bottom` is where the previous block
    /// ended, and moves down past these.
    private func paragraphs(_ rows: [Row], left: CGFloat, right: CGFloat, bottom: inout CGFloat, inCell: Bool = false) -> [DocParagraph] {
        var groups: [[Row]] = []
        // Text set narrower than the region (an abstract, a quote) wraps at
        // its own edge: where at least two lines of a block end together.
        var edges = [CGFloat](repeating: right, count: rows.count), start = 0
        for index in rows.indices {
            let ends = index == rows.count - 1 || rows[index + 1].baseline - rows[index].baseline > 1.95 * rows[index].size
                || abs(rows[index + 1].size - rows[index].size) > 0.6
            guard ends else { continue }
            let block = rows[start...index].filter { $0.fragments.count == 1 }.map(\.maxX)
            // Ragged text counts too, if its lines are nearly full.
            let full = Self.median(rows[start...index].filter { $0.fragments.count == 1 }.map { $0.maxX - $0.minX })
            if let edge = block.max(), block.count >= 3,
               block.filter({ edge - $0 < 1.5 }).count * 3 >= block.count || (full > 0.6 * (right - left) && full > 0.8 * (edge - left)) {
                for row in start...index { edges[row] = min(right, edge) }
            }
            start = index + 1
        }
        // Lines that start together aren't centred, wherever they end.
        let starts = Dictionary(grouping: rows, by: { ($0.minX / 1.5).rounded() }).filter { $0.value.count >= 3 }
        let flush = starts.values.filter { group in (group.map(\.maxX).max()! - group.map(\.maxX).min()!) > 4 }.map { $0[0].minX }
        func isCentred(_ row: Row) -> Bool { self.isCentred(row, left, right) && !flush.contains { abs($0 - row.minX) < 1.5 } }
        for (index, row) in rows.enumerated() {
            if let group = groups.last, continues(group, row, left: left, right: right, edge: edges[index],
                                                   areCentred: isCentred(group[group.count - 1]) && isCentred(row)) {
                groups[groups.count - 1].append(row)
            } else {
                groups.append([row])
            }
        }
        return groups.map { paragraph($0, left: left, right: right, bottom: &bottom, inCell: inCell, isCentred: $0.allSatisfy(isCentred)) }
    }

    private func continues(_ group: [Row], _ row: Row, left: CGFloat, right: CGFloat, edge: CGFloat, areCentred: Bool) -> Bool {
        let last = group[group.count - 1], first = group[0]
        guard last.fragments.count == 1, row.fragments.count == 1 else { return false }
        // Beside a picture lines are shorter; where that changes, the text
        // can't be one paragraph with one indent.
        let limit = textLimit(last, right)
        guard abs(limit - textLimit(row, right)) < 2 else { return false }
        let right = limit
        let gap = row.baseline - last.baseline
        let size = last.size
        guard abs(row.size - size) < 0.08 * size + 0.3 else { return false }
        if group.count >= 2 {
            let leading = last.baseline - group[group.count - 2].baseline
            guard abs(gap - leading) < max(1.5, 0.12 * leading) else { return false }
        } else {
            guard gap < 1.95 * size else { return false }
        }
        guard Self.marker(in: row.fragments[0].text) == nil else { return false }
        guard last.fragments[0].isBold == row.fragments[0].isBold || group.count > 1 || !last.fragments[0].isBold else { return false }

        if areCentred { return true }
        // The first word of this line would have fitted on the last one:
        // that line ended on purpose.
        let word = row.fragments[0].glyphs.prefix { !$0.isSpace }
        let wordWidth = (word.last?.rect.maxX ?? row.minX) - row.minX
        // Unless the word itself was broken.
        let isBroken = last.fragments[0].glyphs.last?.text == "-" && last.fragments[0].glyphs.dropLast().last?.text.last?.isLowercase == true
            && word.first?.text.first?.isLowercase == true
        guard isBroken || last.maxX + 0.25 * size + wordWidth > min(right, edge) - 0.6 * size else { return false }
        let textStart = group.count == 1 ? startOfText(first) : last.minX
        if group.count == 1 {
            // Second line: flush with the text, outdented after a first-line
            // indent, or hanging.
            return abs(row.minX - textStart) < 2.5 || (row.minX < first.minX && first.minX - row.minX < 60)
                || (row.minX > first.minX && row.minX - first.minX < 40)
        }
        return abs(row.minX - last.minX) < 2.5
    }

    /// Where a line has to end: the region's edge, or a picture beside it.
    private func textLimit(_ row: Row, _ right: CGFloat) -> CGFloat {
        let line = row.fragments[0].rect
        return pictures.filter { $0.rect.minX > row.minX && $0.rect.minY < line.maxY && $0.rect.maxY > line.minY }
            .map { max($0.rect.minX - 6, row.maxX) }.min().map { min($0, right) } ?? right
    }

    /// Where a line's text starts, past a list marker.
    private func startOfText(_ row: Row) -> CGFloat {
        guard let marker = Self.marker(in: row.fragments[0].text) else { return row.minX }
        return Self.dropping(marker.length, from: row.fragments[0].glyphs).first?.rect.minX ?? row.minX
    }

    private static func dropping(_ characters: Int, from glyphs: [PDFGlyph]) -> [PDFGlyph] {
        var left = characters
        return Array(glyphs.drop { glyph in
            guard left > 0 else { return false }
            left -= glyph.text.count
            return true
        })
    }

    private func isCentred(_ row: Row, _ left: CGFloat, _ right: CGFloat) -> Bool {
        abs((row.minX + row.maxX) / 2 - (left + right) / 2) < 3 && row.minX - left > 8
    }

    private func paragraph(_ rows: [Row], left: CGFloat, right: CGFloat, bottom: inout CGFloat, inCell: Bool, isCentred: Bool) -> DocParagraph {
        let first = rows[0], last = rows[rows.count - 1]
        let size = rows.map(\.size).max()!
        let leading = rows.count > 1 ? (last.baseline - first.baseline) / CGFloat(rows.count - 1) : size * 1.2
        var paragraph = DocParagraph(runs: [], lineHeight: leading)

        // Word puts the baseline of an exact line about 4/5 of the way down.
        let topEdge = first.baseline - 0.8 * leading
        paragraph.spaceBefore = max(0, topEdge - bottom)
        bottom = max(bottom, last.baseline + 0.2 * leading)

        // A line of several pieces: tabs between them.
        if first.fragments.count > 1 {
            var runs = Self.runs(first.fragments[0].glyphs)
            for fragment in first.fragments.dropFirst() {
                let isRight = fragment.rect.maxX > right - 4
                paragraph.tabs.append((isRight ? right - left : fragment.rect.minX - left, isRight))
                runs.append(DocRun(text: "\t", style: runs[runs.count - 1].style))
                runs += Self.runs(fragment.glyphs)
            }
            paragraph.runs = runs
            paragraph.leftIndent = max(0, first.minX - left)
            return paragraph
        }

        let level = headingSizes.firstIndex { abs($0 - size) < 0.6 }
        var marker = Self.marker(in: first.fragments[0].text)
        // "1. Introduction" set large or bold is a heading, not a list.
        if !inCell, marker?.marker != .bullet, level != nil || (rows.count == 1 && first.fragments[0].isBold) { marker = nil }
        var glyphs = first.fragments[0].glyphs
        if let marker {
            paragraph.marker = marker.marker
            glyphs = Self.dropping(marker.length, from: glyphs)
        }
        for row in rows.dropFirst() { join(&glyphs, row.fragments[0].glyphs) }
        paragraph.runs = Self.runs(glyphs)

        let edges = rows.dropFirst().map(\.minX)
        let limit = textLimit(first, right)
        if marker != nil {
            let text = startOfText(first)
            paragraph.leftIndent = max(0, text - left)
            paragraph.firstIndent = min(0, first.minX - text)
        } else if isCentred, !inCell || rows.count > 1 {
            paragraph.alignment = .center
        } else if rows.allSatisfy({ abs($0.maxX - right) < 2.5 }), first.minX - left > 0.25 * (right - left),
                  rows.count == 1 || (edges.max()! - edges.min()!) > 3 || abs(edges[0] - first.minX) > 3 {
            paragraph.alignment = .right
        } else {
            let body = edges.min() ?? first.minX
            paragraph.leftIndent = max(0, body - left)
            paragraph.firstIndent = abs(first.minX - body) < 1.5 ? 0 : first.minX - body
        }
        if paragraph.alignment == .left, rows.count >= 3,
           rows.dropLast().allSatisfy({ abs($0.maxX - Self.median(rows.dropLast().map(\.maxX))) < 2 }) {
            paragraph.alignment = .both
        }
        if paragraph.alignment == .left || paragraph.alignment == .both, rows.count > 1 {
            // Quotes and captions set narrower than the column.
            let inset = right - rows.map(\.maxX).max()!
            if inset > 30 { paragraph.rightIndent = inset - 4 }
        } else if limit < right - 2, paragraph.alignment == .left {
            paragraph.rightIndent = max(0, right - limit - 4)
        }
        if !inCell, marker == nil, rows.count <= 3, let level { paragraph.heading = min(level, 2) + 1 }
        if rows.count == 1 {
            // One line stays one line even if Word's letters run a little
            // wider: let it reach past the edge instead of wrapping.
            let slack = 0.06 * (first.maxX - first.minX) + 4
            if paragraph.alignment != .right { paragraph.rightIndent -= slack }
            if paragraph.alignment == .right || paragraph.alignment == .center { paragraph.leftIndent -= slack }
        }
        let letters = glyphs.filter { !$0.isSpace }
        if letters.filter(\.isRightToLeft).count * 2 > letters.count {
            // Word measures from the side the text starts on.
            paragraph.isRightToLeft = true
            let (l, r) = (rows.map(\.minX).min()! - left, right - rows.map(\.maxX).max()!)
            if paragraph.alignment == .right { paragraph.alignment = .left }
            if paragraph.alignment != .center {
                (paragraph.leftIndent, paragraph.rightIndent) = (max(0, r), rows.count == 1 ? -8 : max(0, min(l, 40) - 4))
                paragraph.firstIndent = min(0, rows[0].maxX - rows.map(\.maxX).max()!) * -1
            }
            return paragraph
        }
        paragraph.letterSpacing = Self.letterSpacing(rows.map(\.fragments[0].glyphs), size: size, isJustified: paragraph.alignment == .both)
        if rows.count > 1 {
            // One line more than in the PDF pushes the page over: try how
            // Word will wrap it, and nudge the letters until it agrees.
            let width = right - left - paragraph.leftIndent - paragraph.rightIndent
            let start = paragraph.letterSpacing
            for step in 0...10 {
                let options = [start - CGFloat(step) * 0.05, start + CGFloat(step) * 0.05].filter { $0 > -0.05 * size && $0 < 0.06 * size }
                let found = options.first {
                    Self.lineCount(glyphs, width: width, first: marker == nil ? paragraph.firstIndent : 0, spacing: $0) == rows.count
                }
                if let found {
                    paragraph.letterSpacing = found
                    break
                }
            }
        }
        return paragraph
    }

    /// Adds a line's glyphs after a space, undoing hyphenation.
    private func join(_ glyphs: inout [PDFGlyph], _ next: [PDFGlyph]) {
        guard let last = glyphs.last, let first = next.first else { return }
        let beforeHyphen = glyphs.dropLast().last?.text.last
        if last.text == "\u{AD}" || last.text == "\u{2010}"
            || (last.text == "-" && beforeHyphen?.isLowercase == true && first.text.first?.isLowercase == true) {
            if last.text == "-", keepsHyphen(glyphs, next) { glyphs += next; return }
            glyphs.removeLast()
        } else if !(Self.isWideScript(last.text) && Self.isWideScript(first.text)) {
            var space = last
            space.text = " "
            glyphs.append(space)
        }
        glyphs += next
    }

    /// "sequence-" + "aligned" against "transduc-" + "tion": the rest of the
    /// document knows which halves are words of their own.
    private func keepsHyphen(_ glyphs: [PDFGlyph], _ next: [PDFGlyph]) -> Bool {
        let before = String(glyphs.dropLast().reversed().prefix { !$0.isSpace }.reversed().flatMap(\.text)).lowercased()
        let after = String(next.prefix { !$0.isSpace }.flatMap(\.text)).lowercased()
        // Already hyphenated words break at their hyphens.
        if before.contains("-") || after.dropLast().contains("-") { return true }
        let trimmed = after.trimmingCharacters(in: .punctuationCharacters)
        let head = before.trimmingCharacters(in: .punctuationCharacters)
        if words.contains(head + trimmed) { return false }
        return words.contains(head + "-" + trimmed) || (head.count > 2 && trimmed.count > 2 && words.contains(head) && words.contains(trimmed))
    }

    /// Lines these glyphs take when wrapped as Word does.
    private static func lineCount(_ glyphs: [PDFGlyph], width: CGFloat, first: CGFloat, spacing: CGFloat) -> Int {
        // Word rounds spacing to twentieths of a point.
        let spacing = (spacing * 20).rounded() / 20
        var lines = 1, x = first, word: CGFloat = 0, gap: CGFloat = 0
        func place() {
            if word > 0, x + gap + word > width - 0.3, x > 0 {
                lines += 1
                x = word
            } else {
                x += gap + word
            }
            (word, gap) = (0, 0)
        }
        for glyph in glyphs {
            let scale: CGFloat = glyph.style.isShifted ? 0.65 : 1
            let advance = (FontMetrics.width(glyph) ?? glyph.rect.width) * scale + spacing
            if glyph.isSpace {
                if word > 0 { place() }
                gap += advance
            } else {
                word += advance
                if glyph.text == "-" || glyph.text == "—" { place() }
            }
        }
        place()
        return lines
    }

    /// How much wider or tighter the PDF sets these lines than Word would,
    /// per letter.
    static func letterSpacing(_ lines: [[PDFGlyph]], size: CGFloat, isJustified: Bool) -> CGFloat {
        var extra: CGFloat = 0, letters = 0
        var measured: [(extent: CGFloat, natural: CGFloat, count: Int)] = []
        for line in lines {
            var natural: CGFloat = 0
            var word: (start: CGFloat, end: CGFloat, natural: CGFloat, count: Int)?
            func finish() {
                if let word, word.count >= 2 {
                    extra += word.end - word.start - word.natural
                    letters += word.count
                }
                word = nil
            }
            for glyph in line {
                guard !glyph.style.isShifted, let width = FontMetrics.width(glyph) else { return 0 }
                natural += width
                if glyph.isSpace { finish(); continue }
                word = (word?.start ?? glyph.rect.minX, glyph.rect.maxX, (word?.natural ?? 0) + width, (word?.count ?? 0) + 1)
            }
            finish()
            if let first = line.first, let last = line.last { measured.append((last.rect.maxX - first.rect.minX, natural, line.count)) }
        }
        guard letters > 0 else { return 0 }
        var spacing = extra / CGFloat(letters)
        // TeX squeezes the spaces of a full line; Word only stretches them.
        if isJustified {
            for line in measured.dropLast() { spacing = min(spacing, (line.extent + 1 - line.natural) / CGFloat(line.count)) }
        }
        guard abs(spacing) > 0.004 * size else { return 0 }
        return max(-0.04 * size, min(0.06 * size, spacing))
    }

    /// Chinese and Japanese don't put spaces between words.
    private static func isWideScript(_ text: String) -> Bool {
        guard let value = text.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFF60).contains(value)
    }

    static func runs(_ glyphs: [PDFGlyph]) -> [DocRun] {
        var runs: [DocRun] = []
        for glyph in glyphs {
            // A space takes the style before it, so runs don't break on it.
            if let last = runs.last, last.style == glyph.style || (glyph.isSpace && last.style.link == glyph.style.link && !last.style.underline) {
                runs[runs.count - 1].text += glyph.text
            } else {
                runs.append(DocRun(text: glyph.text, style: glyph.style))
            }
        }
        return runs
    }

    /// Header or footer lines, one paragraph each.
    func running(_ fragments: [PDFFragment], left: CGFloat, right: CGFloat) -> [DocParagraph] {
        var bottom = fragments.map(\.rect.minY).min() ?? 0
        return rows(fragments).map { paragraph([$0], left: left, right: right, bottom: &bottom, inCell: true, isCentred: false) }.map {
            var line = $0
            // `inCell` keeps headings out, but a centred line is centred.
            let extent = fragments.map(\.rect).reduce(CGRect.null) { $0.union($1) }
            if fragments.count == 1, abs(extent.midX - (left + right) / 2) < 6 {
                line.alignment = .center
                line.leftIndent = 0
            }
            return line
        }
    }

    /// One line in a table cell that starts at `top`.
    func cellLine(_ fragment: PDFFragment, left: CGFloat, right: CGFloat, top: CGFloat) -> DocParagraph {
        var bottom = top
        return paragraph([Row(fragments: [fragment])], left: left, right: right, bottom: &bottom, inCell: true, isCentred: false)
    }

    /// Paragraphs of a table cell.
    func cellParagraphs(_ fragments: [PDFFragment], in rect: CGRect) -> [DocParagraph] {
        var bottom = rect.minY
        // Wrapping is judged against the cell's text edge, not its border.
        let padding = max(0, min(12, (fragments.map(\.rect.minX).min() ?? rect.minX) - rect.minX))
        var result = paragraphs(rows(fragments), left: rect.minX, right: rect.maxX - padding, bottom: &bottom, inCell: true)
        for index in result.indices where result[index].rightIndent > 0 { result[index].rightIndent = 0 }
        return result
    }
}

/// A table with lines above, below and between groups of rows but none at
/// its sides, as in papers and financial reports. Its columns come from the
/// white space between them.
struct OpenTable {
    var rect: CGRect
    var rulings: [PDFRuling]

    static func find(_ rulings: [PDFRuling], fragments: [PDFFragment]) -> [OpenTable] {
        let lines = RuledTable.joined(rulings)
        let across = lines.filter { $0.isHorizontal && $0.length > 80 }.sorted { $0.position < $1.position }
        var result: [OpenTable] = []
        var used = Set<Int>()
        for (index, top) in across.enumerated() where !used.contains(index) {
            var members = [index]
            for next in (index + 1)..<max(across.count, index + 1) where abs(across[next].start - top.start) < 4 && abs(across[next].end - top.end) < 4 {
                let above = across[members.last!].position, below = across[next].position
                let between = fragments.filter {
                    $0.rect.midY > above && $0.rect.midY < below && $0.rect.midX > top.start && $0.rect.midX < top.end
                }
                // Rows of short pieces; prose between two lines is no table.
                let lines = Dictionary(grouping: between, by: { ($0.baseline / 4).rounded() }).values, rows = lines.count
                let wide = lines.filter { $0.count == 1 && $0[0].rect.width > 0.45 * top.length }.count
                if below - above > 6, between.count < rows + max(1, rows / 2) || wide * 4 > between.count { break }
                members.append(next)
            }
            guard members.count >= 2 else { continue }
            let area = CGRect(x: top.start, y: top.position, width: top.length, height: across[members.last!].position - top.position)
            guard area.height > 14 else { continue }
            let upright = lines.filter { !$0.isHorizontal && $0.position > area.minX - 4 && $0.position < area.maxX + 4 && $0.end > area.minY && $0.start < area.maxY }
            func closes(_ x: CGFloat) -> Bool { upright.filter { abs($0.position - x) < 4 }.map(\.length).reduce(0, +) > 0.6 * area.height }
            if closes(area.minX) && closes(area.maxX) { continue }
            used.formUnion(members)
            result.append(OpenTable(rect: area.insetBy(dx: -2, dy: -1), rulings: upright + lines.filter {
                $0.isHorizontal && area.insetBy(dx: -4, dy: -4).contains(CGPoint(x: ($0.start + $0.end) / 2, y: $0.position))
            }))
        }
        return result
    }

    /// A label centred on two rows sits between them: put it in one.
    private static func joined(_ rows: [[PDFFragment]]) -> [[PDFFragment]] {
        var result: [[PDFFragment]] = []
        for row in rows {
            if let last = result.last, row[0].baseline - last[0].baseline < 0.75 * row[0].size,
               !row.contains(where: { piece in last.contains { $0.rect.minX < piece.rect.maxX + 2 && $0.rect.maxX > piece.rect.minX - 2 } }) {
                // The fuller row decides where the line is.
                let (main, extra) = last.count >= row.count ? (last, row) : (row, last)
                let moved = extra.map { piece -> PDFFragment in
                    var piece = piece
                    piece.rect.origin.y += main[0].baseline - piece.baseline
                    piece.baseline = main[0].baseline
                    return piece
                }
                result[result.count - 1] = (main + moved).sorted { $0.rect.minX < $1.rect.minX }
            } else {
                result.append(row)
            }
        }
        return result
    }

    private static func pieces(_ fragment: PDFFragment) -> [PDFFragment] {
        var parts: [[PDFGlyph]] = [[]], end: CGFloat?
        for glyph in fragment.glyphs {
            if !glyph.isSpace, let last = end, glyph.rect.minX - last > 0.8 * fragment.size { parts.append([]) }
            parts[parts.count - 1].append(glyph)
            if !glyph.isSpace { end = glyph.rect.maxX }
        }
        return parts.compactMap(PDFFragment.init)
    }

    func document(_ rows: [[PDFFragment]], layout: PDFLayout, left: CGFloat) -> DocTable {
        // Columns can stand closer together than words that are far apart.
        let rows = Self.joined(rows.map { row in row.flatMap(Self.pieces) })
        // Where at most a few rows have ink: that's between two columns.
        let from = Int(rect.minX.rounded(.down)), width = max(1, Int(rect.width.rounded(.up)))
        var ink = [Int](repeating: 0, count: width + 1)
        for row in rows {
            for piece in row {
                // A heading over two columns says nothing about where they part.
                let isShared = rows.contains { other in other.filter { $0.rect.midX > piece.rect.minX && $0.rect.midX < piece.rect.maxX }.count > 1 }
                if isShared { continue }
                for x in max(0, Int(piece.rect.minX) - from)...max(0, min(width, Int(piece.rect.maxX.rounded(.up)) - from)) where x <= width { ink[x] += 1 }
            }
        }
        let allowed = rows.count >= 5 ? max(1, rows.count / 5) : 0
        var edges = [rect.minX], x = 0
        while x <= width {
            guard ink[x] <= allowed else { x += 1; continue }
            var end = x
            while end + 1 <= width, ink[end + 1] <= allowed { end += 1 }
            let isInside = ink[..<x].contains { $0 > allowed } && end < width && ink[(end + 1)...].contains { $0 > allowed }
            if isInside, end - x >= 3 {
                // The emptiest part of the gap, so no long label is cut.
                let least = ink[x...end].min() ?? 0
                var best = x..<x, start = x
                for at in x...(end + 1) where at > end || ink[at] > least {
                    if at - start > best.count { best = start..<at }
                    start = at + 1
                }
                let middle = CGFloat(from) + CGFloat(best.lowerBound + best.upperBound) / 2
                let line = rulings.first { !$0.isHorizontal && $0.position > CGFloat(from + x) - 3 && $0.position < CGFloat(from + end) + 3 }
                edges.append(line?.position ?? middle)
            }
            x = end + 1
        }
        edges.append(rect.maxX)
        for line in rulings where !line.isHorizontal && line.length > 8 && line.position > rect.minX + 8 && line.position < rect.maxX - 8 {
            if !edges.contains(where: { abs($0 - line.position) < 6 }) { edges.append(line.position) }
        }
        edges.sort()

        func columns(_ piece: PDFFragment) -> Range<Int> {
            let first = edges.lastIndex { $0 <= piece.rect.minX + 2 } ?? 0
            let last = edges.firstIndex { $0 >= piece.rect.maxX - 2 } ?? edges.count - 1
            return min(first, edges.count - 2)..<max(min(first, edges.count - 2) + 1, last)
        }
        var peers: [Int: [CGRect]] = [:]
        for piece in rows.joined() where columns(piece).count == 1 { peers[columns(piece).lowerBound, default: []].append(piece.rect) }

        var table = DocTable(leftIndent: rect.minX - left, columnWidths: zip(edges, edges.dropFirst()).map { $1 - $0 }, rows: [])
        var bottom = rect.minY
        for (index, row) in rows.enumerated() {
            let baseline = row[0].baseline
            // Halfway to the next row, or at the line between them.
            var end = rect.maxY
            if index + 1 < rows.count {
                let next = rows[index + 1][0]
                end = (baseline + next.baseline - 0.7 * next.size) / 2 + 0.1 * next.size
                if let line = rulings.first(where: { $0.isHorizontal && $0.position > baseline && $0.position < next.baseline - 0.3 * next.size }) { end = line.position }
            }
            var cells: [DocCell] = []
            var column = 0
            for piece in row {
                let span = columns(piece)
                if span.lowerBound < column, let last = cells.indices.last {
                    // Two pieces in one column: one after the other.
                    cells[last].paragraphs[cells[last].paragraphs.count - 1].runs += [DocRun(text: " ", style: piece.glyphs[0].style)] + PDFLayout.runs(piece.glyphs)
                    continue
                }
                while column < span.lowerBound { cells.append(DocCell(column: column)); column += 1 }
                let (l, r) = (edges[span.lowerBound], edges[span.upperBound])
                var paragraph = layout.cellLine(piece, left: l, right: r, top: bottom)
                paragraph.alignment = span.count == 1 ? PDFLayout.columnAlignment(peers[column] ?? []) : .center
                PDFLayout.place(&paragraph, piece.rect, left: l, right: r)
                paragraph.lineHeight = min(paragraph.lineHeight, max(piece.size, end - bottom))
                paragraph.spaceBefore = min(paragraph.spaceBefore, max(0, end - bottom - paragraph.lineHeight))
                cells.append(DocCell(column: column, columnSpan: span.count, paragraphs: [paragraph]))
                column = span.upperBound
            }
            while column < edges.count - 1 { cells.append(DocCell(column: column)); column += 1 }
            for cell in cells.indices {
                let l = edges[cells[cell].column], r = edges[cells[cell].column + cells[cell].columnSpan], middle = (l + r) / 2
                func line(at y: CGFloat) -> String? {
                    rulings.first { $0.isHorizontal && abs($0.position - y) < 2.5 && $0.start < middle && $0.end > middle }.map { $0.color ?? "000000" }
                }
                if index == 0 { cells[cell].top = line(at: rect.minY + 1) }
                cells[cell].bottom = line(at: index == rows.count - 1 ? rect.maxY - 1 : end)
                cells[cell].right = rulings.first {
                    !$0.isHorizontal && abs($0.position - r) < 2.5 && $0.start < baseline && $0.end > baseline - 4
                }.map { $0.color ?? "000000" }
            }
            table.rows.append((max(2, end - bottom), cells))
            bottom = end
        }
        return table
    }
}

/// Letter widths in the fonts Word will use, where this Mac has them.
enum FontMetrics {
    private struct Key: Hashable { var family: String, bold: Bool, italic: Bool }
    private struct Letter: Hashable { var font: Key, text: String }
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var fonts: [Key: CTFont?] = [:]
        var widths: [Letter: CGFloat?] = [:]
    }
    private static let store = Store()

    static func width(_ glyph: PDFGlyph) -> CGFloat? {
        let key = Key(family: glyph.style.family, bold: glyph.style.bold, italic: glyph.style.italic)
        let text = glyph.isSpace ? " " : glyph.text
        store.lock.lock()
        defer { store.lock.unlock() }
        let letter = Letter(font: key, text: text)
        if let known = store.widths[letter] { return known.map { $0 * glyph.style.size } }
        if store.fonts[key] == nil { store.fonts[key] = .some(font(key)) }
        var width: CGFloat?
        if let font = store.fonts[key] ?? nil {
            let units = Array(text.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            if CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) {
                width = CGFloat(CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, nil, glyphs.count)) / 1000
            }
        }
        store.widths[letter] = .some(width)
        return width.map { $0 * glyph.style.size }
    }

    private static func font(_ key: Key) -> CTFont? {
        let base = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: key.family] as CFDictionary), 1000, nil)
        guard CTFontCopyFamilyName(base) as String == key.family else { return nil }
        var traits: CTFontSymbolicTraits = []
        if key.bold { traits.insert(.traitBold) }
        if key.italic { traits.insert(.traitItalic) }
        return traits.isEmpty ? base : CTFontCreateCopyWithSymbolicTraits(base, 1000, nil, traits, [.traitBold, .traitItalic]) ?? base
    }
}

// MARK: - Tables with lines

/// A grid of lines, and which cells are merged.
struct RuledTable {
    struct Cell {
        var row: Int, column: Int, rowSpan: Int, columnSpan: Int
        var fill: String?
        var top: String?, left: String?, bottom: String?, right: String?
    }

    var xs: [CGFloat]
    var ys: [CGFloat]
    var cells: [Cell]

    var cellCount: Int { cells.count }
    /// Boxes joined by a connector look like a table with cells left open.
    var isPatchy: Bool {
        let open = cells.filter { [$0.top, $0.left, $0.bottom, $0.right].filter { $0 == nil }.count >= 2 }.count
        return open * 5 >= cells.count
    }
    var rect: CGRect { CGRect(x: xs[0], y: ys[0], width: xs.last! - xs[0], height: ys.last! - ys[0]) }

    static func find(_ rulings: [PDFRuling], fills: [PDFFill], page: CGSize) -> [RuledTable] {
        let lines = joined(rulings.filter { $0.length < 1.05 * max(page.width, page.height) })
        guard lines.count >= 4, lines.count < 3000 else { return [] }
        // Lines that touch belong to one grid.
        var group = Array(lines.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while group[index] != index {
                group[index] = group[group[index]]
                index = group[index]
            }
            return index
        }
        let slack: CGFloat = 3
        let horizontal = lines.indices.filter { lines[$0].isHorizontal }, vertical = lines.indices.filter { !lines[$0].isHorizontal }
        for h in horizontal {
            for v in vertical where lines[v].position > lines[h].start - slack && lines[v].position < lines[h].end + slack
                && lines[h].position > lines[v].start - slack && lines[h].position < lines[v].end + slack {
                group[root(h)] = root(v)
            }
        }
        return Dictionary(grouping: lines.indices, by: root).values.compactMap { members in
            table(members.map { lines[$0] }, fills: fills)
        }.sorted { $0.rect.minY < $1.rect.minY }
    }

    /// Joins pieces of one line (many apps draw each cell's edges separately).
    fileprivate static func joined(_ rulings: [PDFRuling]) -> [PDFRuling] {
        var result: [PDFRuling] = []
        for line in rulings.sorted(by: { ($0.isHorizontal ? 0 : 1, $0.position.rounded(), $0.start) < ($1.isHorizontal ? 0 : 1, $1.position.rounded(), $1.start) }) {
            if let last = result.last, last.isHorizontal == line.isHorizontal, abs(last.position - line.position) < 1.6, line.start <= last.end + 2 {
                result[result.count - 1].end = max(last.end, line.end)
            } else {
                result.append(line)
            }
        }
        return result
    }

    private static func distinct(_ values: [CGFloat]) -> [CGFloat] {
        var result: [CGFloat] = []
        for value in values.sorted() where result.last.map({ value - $0 > 4 }) ?? true { result.append(value) }
        return result
    }

    private static func table(_ lines: [PDFRuling], fills: [PDFFill]) -> RuledTable? {
        let horizontal = lines.filter(\.isHorizontal), vertical = lines.filter { !$0.isHorizontal }
        let xs = distinct(vertical.map(\.position)), ys = distinct(horizontal.map(\.position))
        guard xs.count >= 2, ys.count >= 2, xs.count <= 64, xs.last! - xs[0] > 20, ys.last! - ys[0] > 8 else { return nil }
        func line(_ candidates: [PDFRuling], at position: CGFloat, across middle: CGFloat) -> String? {
            candidates.first { abs($0.position - position) <= 4 && $0.start - 1 < middle && $0.end + 1 > middle }.map { $0.color ?? "000000" }
        }
        let rowCount = ys.count - 1, columnCount = xs.count - 1
        func midY(_ row: Int) -> CGFloat { (ys[row] + ys[row + 1]) / 2 }
        func midX(_ column: Int) -> CGFloat { (xs[column] + xs[column + 1]) / 2 }

        var taken = Set<Int>()
        var cells: [Cell] = []
        for row in 0..<rowCount {
            for column in 0..<columnCount where !taken.contains(row * columnCount + column) {
                var right = column + 1
                while right < columnCount, !taken.contains(row * columnCount + right), line(vertical, at: xs[right], across: midY(row)) == nil { right += 1 }
                var below = row + 1
                while below < rowCount, (column..<right).allSatisfy({ line(horizontal, at: ys[below], across: midX($0)) == nil }) { below += 1 }
                for r in row..<below { for c in column..<right { taken.insert(r * columnCount + c) } }
                let middle = CGPoint(x: (xs[column] + xs[right]) / 2, y: (ys[row] + ys[below]) / 2)
                let fill = fills.last { $0.rect.contains(middle) && $0.rect.width > 0.6 * (xs[right] - xs[column]) }?.color
                cells.append(Cell(row: row, column: column, rowSpan: below - row, columnSpan: right - column,
                                  fill: fill == "FFFFFF" ? nil : fill,
                                  top: line(horizontal, at: ys[row], across: midX(column)), left: line(vertical, at: xs[column], across: midY(row)),
                                  bottom: line(horizontal, at: ys[below], across: midX(column)), right: line(vertical, at: xs[right], across: midY(row))))
            }
        }
        return RuledTable(xs: xs, ys: ys, cells: cells)
    }

    func document(_ fragments: [PDFFragment], layout: PDFLayout, left: CGFloat) -> DocTable {
        var table = DocTable(leftIndent: xs[0] - left, columnWidths: zip(xs, xs.dropFirst()).map { $1 - $0 },
                             rows: zip(ys, ys.dropFirst()).map { (height: $1 - $0, cells: []) })
        var texts: [Int: [PDFFragment]] = [:]
        for fragment in fragments {
            let point = CGPoint(x: fragment.rect.midX, y: fragment.rect.midY)
            if let index = cells.firstIndex(where: { bounds($0).contains(point) }) { texts[index, default: []].append(fragment) }
        }
        for (index, cell) in cells.enumerated() {
            let area = bounds(cell)
            var new = DocCell(column: cell.column, columnSpan: cell.columnSpan, rowSpan: cell.rowSpan, fill: cell.fill,
                              top: cell.top, left: cell.left, bottom: cell.bottom, right: cell.right)
            if let inside = texts[index] {
                new.paragraphs = layout.cellParagraphs(inside, in: area)
                // Judge alignment by the whole column: one short cell alone
                // can look centred.
                let peers = cells.indices.filter { cells[$0].column == cell.column && cells[$0].columnSpan == cell.columnSpan }
                    .compactMap { peer in texts[peer].map { $0.dropFirst().reduce($0[0].rect) { $0.union($1.rect) } } }
                let extent = inside.dropFirst().reduce(inside[0].rect) { $0.union($1.rect) }
                let alignment = Self.alignment(extent, in: area, peers: peers)
                for p in new.paragraphs.indices where new.paragraphs[p].marker == nil && new.paragraphs[p].tabs.isEmpty {
                    new.paragraphs[p].alignment = alignment
                    if alignment != .left { PDFLayout.place(&new.paragraphs[p], extent, left: area.minX, right: area.maxX) }
                }
            }
            table.rows[cell.row].cells.append(new)
            for extra in 1..<max(cell.rowSpan, 1) {
                var continued = new
                continued.isContinued = true
                continued.paragraphs = []
                table.rows[cell.row + extra].cells.append(continued)
            }
        }
        for row in table.rows.indices { table.rows[row].cells.sort { $0.column < $1.column } }
        return table
    }

    private static func alignment(_ text: CGRect, in cell: CGRect, peers: [CGRect]) -> DocParagraph.Alignment {
        let left = text.minX - cell.minX, right = cell.maxX - text.maxX
        let sameLeft = peers.filter { abs($0.minX - text.minX) < 1.5 }.count, sameRight = peers.filter { abs($0.maxX - text.maxX) < 1.5 }.count
        if sameRight > sameLeft, sameRight >= 2, right < 14 { return .right }
        if sameLeft >= 2 || left < 3 { return .left }
        if abs(left - right) < 4 { return .center }
        return right < 14 && left > right + 6 ? .right : .left
    }

    private func bounds(_ cell: Cell) -> CGRect {
        CGRect(x: xs[cell.column], y: ys[cell.row], width: xs[cell.column + cell.columnSpan] - xs[cell.column],
               height: ys[cell.row + cell.rowSpan] - ys[cell.row])
    }
}
