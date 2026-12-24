import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

/// PDF → an editable Word document: paragraphs that reflow, headings,
/// lists, tables, columns, pictures, links, headers and footers. Scanned
/// pages are read with Vision first. All on this Mac.
public struct PDFToWordConverter: Converter {
    public init() {}

    public var id: String { "pdf.docx" }
    public var title: String { "Word" }
    public var role: ConverterRole { .format }
    public var isAvailable: Bool { true }

    public func accepts(_ input: InputFile) -> Bool {
        PDFFiles.isPDF(input)
    }

    public func output(for input: InputFile) -> OutputSpec {
        OutputSpec(fileExtension: "docx")
    }

    public func convert(_ input: InputFile, to destination: URL, options: ConversionOptions, progress: ProgressHandler) async throws {
        var document = try PDFFiles.open(input)
        guard document.pageCount > 0 else { throw ConversionError.nothingToDo("\(input.url.lastPathComponent) has no pages.") }
        if let upright = Self.turnedUpright(document) { document = upright }
        var layouts: [PDFLayout] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            // PDFKit's objects pile up otherwise in a document of hundreds of pages.
            try autoreleasepool {
                var content = PDFPageReader.read(page)
                if Self.isScan(content), let cgPage = page.pageRef { try Self.recognize(cgPage, into: &content) }
                layouts.append(PDFLayout(content))
            }
            progress(0.6 * Double(index + 1) / Double(document.pageCount))
        }
        guard layouts.contains(where: { !$0.fragments.isEmpty || !$0.pictures.isEmpty }) else {
            throw ConversionError.nothingToDo("No text or pictures found in \(input.url.lastPathComponent).")
        }

        var writer = Self.document(layouts) { index, picture in
            guard let page = document.page(at: index)?.pageRef else { return nil }
            return try autoreleasepool { try Self.render(picture, of: page) }
        }
        let data = try writer.data { progress(0.6 + 0.35 * $0) }
        try data.write(to: destination)
    }

    /// Pages whose text lies on its side, turned so it can be read and
    /// edited. Nil if there are none.
    private static func turnedUpright(_ document: PDFDocument) -> PDFDocument? {
        var turned = false
        for index in 0..<document.pageCount {
            autoreleasepool {
                guard let page = document.page(at: index), let cgPage = page.pageRef else { return }
                let turn = PDFPageReader.textTurn(cgPage, page)
                guard turn != 0 else { return }
                page.rotation = (page.rotation - turn * 90 + 720) % 360
                turned = true
            }
        }
        return turned ? document.dataRepresentation().flatMap(PDFDocument.init(data:)) : nil
    }

    // MARK: - Assembling

    static func document(_ pages: [PDFLayout], picture: @escaping (Int, DocPicture) throws -> (data: Data, fileExtension: String)?) -> DocxWriter {
        var pages = pages
        let running = RunningText(&pages)

        // The size most letters are set in, and the larger ones used for headings.
        var letters: [PDFTextStyle: Int] = [:], sizes: [CGFloat: Int] = [:]
        for page in pages {
            for fragment in page.fragments {
                for glyph in fragment.glyphs where !glyph.isSpace {
                    var style = PDFTextStyle()
                    (style.family, style.size) = (glyph.style.family, glyph.style.size)
                    letters[style, default: 0] += 1
                }
                sizes[fragment.size, default: 0] += fragment.glyphs.count
            }
        }
        let body = letters.max { ($0.value, $1.key.size) < ($1.value, $0.key.size) }?.key ?? PDFTextStyle()
        let total = sizes.values.reduce(0, +)
        let headings = sizes.filter { $0.key >= body.size * 1.14 && $0.value * 4 < max(total, 1) }.keys.sorted(by: >)

        var words = Set<String>()
        for page in pages {
            var isBroken = false
            for fragment in page.fragments {
                var parts = fragment.text.lowercased().split(separator: " ")
                // Halves of a word broken at a line's end aren't words.
                if isBroken, !parts.isEmpty { parts.removeFirst() }
                isBroken = fragment.text.hasSuffix("-")
                if isBroken, !parts.isEmpty { parts.removeLast() }
                for word in parts { words.insert(word.trimmingCharacters(in: .punctuationCharacters)) }
            }
        }

        var result: [DocxWriter.Page] = []
        for index in pages.indices {
            pages[index].bodySize = body.size
            pages[index].headingSizes = headings
            pages[index].words = words
        }
        let margins = Dictionary(grouping: pages, by: { [$0.size.width.rounded(), $0.size.height.rounded()] }).mapValues { Self.margins($0, running) }
        for page in pages {
            let m = margins[[page.size.width.rounded(), page.size.height.rounded()]]!
            result.append(.init(size: page.size, margins: m,
                                sections: page.sections(left: m.left, right: page.size.width - m.right, top: m.top)))
        }
        var writer = DocxWriter(pages: result, picture: picture)
        writer.bodyStyle = body
        writer.firstPageNumber = running.firstPageNumber
        writer.firstPageIsPlain = running.firstPageIsPlain
        if let first = pages.first, let m = result.first?.margins {
            writer.header = running.header.isEmpty ? [] : first.running(running.header, left: m.left, right: first.size.width - m.right)
            writer.footer = running.footer.isEmpty ? [] : first.running(running.footer, left: m.left, right: first.size.width - m.right)
        }
        return writer
    }

    /// The text edges shared by pages of one size.
    private static func margins(_ pages: [PDFLayout], _ running: RunningText) -> DocxWriter.Margins {
        let size = pages[0].size
        var box = CGRect.null
        for page in pages {
            for rect in page.fragments.map(\.rect) + page.tables.map(\.rect) + page.pictures.filter({ !$0.isDrawing }).map(\.rect) { box = box.union(rect) }
        }
        var margins = DocxWriter.Margins()
        guard !box.isNull else { return margins }
        margins.left = min(max(box.minX, 0), size.width * 0.4)
        margins.right = min(max(size.width - box.maxX, 0), size.width * 0.4)
        margins.top = min(max(box.minY - 2, 0), size.height * 0.5)
        // Slack, so a line that comes out a little taller doesn't spill over.
        margins.bottom = max(8, min(size.height - box.maxY - 40, 72))
        margins.header = running.header.map(\.rect.minY).min() ?? 0
        margins.footer = max(0, running.footer.map(\.rect.maxY).max().map { size.height - $0 - 2 } ?? 0)
        return margins
    }

    // MARK: - Pictures

    /// Draws just the picture's part of the page, so masks, colour spaces
    /// and soft edges come out as the PDF shows them.
    private static func render(_ picture: DocPicture, of page: CGPDFPage) throws -> (data: Data, fileExtension: String)? {
        let longest = max(picture.rect.width, picture.rect.height)
        let dpi = min(220, 72 * 3000 / max(longest, 1))
        let whole = try PDFToImagesConverter.render(page, dpi: dpi, opaque: true)
        let scale = dpi / 72
        let area = CGRect(x: picture.rect.minX * scale, y: picture.rect.minY * scale,
                          width: picture.rect.width * scale, height: picture.rect.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: whole.width, height: whole.height))
        guard !area.isEmpty, let image = whole.cropping(to: area) else { return nil }
        let data = NSMutableData()
        // Photos as JPEG, drawings as PNG, so lines stay crisp.
        let type = picture.isDrawing ? "public.png" : "public.jpeg"
        guard let file = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { return nil }
        return (data as Data, picture.isDrawing ? "png" : "jpeg")
    }

    // MARK: - Scans

    private static func isScan(_ content: PDFPageContent) -> Bool {
        content.glyphs.filter { !$0.isSpace }.count < 10
            && content.images.contains { $0.width * $0.height > 0.5 * content.size.width * content.size.height }
    }

    /// Reads a scanned page and adds its text as glyphs, each line's width
    /// shared out among its letters.
    private static func recognize(_ page: CGPDFPage, into content: inout PDFPageContent) throws {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: PDFToImagesConverter.render(page, dpi: 200, opaque: true)).perform([request])
        let size = content.size
        let lines: [(text: String, rect: CGRect)] = (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let b = result.boundingBox
            return (text, CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height))
        }
        guard !lines.isEmpty else { return }
        // How wide a line is says more about its size than how tall its box is.
        func measured(_ line: (text: String, rect: CGRect)) -> CGFloat {
            var style = PDFTextStyle()
            (style.family, style.size) = ("Arial", 1)
            let natural = line.text.reduce(CGFloat(0)) { width, character in
                width + (FontMetrics.width(PDFGlyph(text: String(character), rect: .zero, baseline: 0, style: style)) ?? 0.55)
            }
            let byHeight = line.rect.height * 0.78, byWidth = line.rect.width / max(natural, 0.1)
            return line.text.count >= 4 && byWidth > 0.6 * byHeight && byWidth < 1.6 * byHeight ? byWidth : byHeight
        }
        // Most lines share a size.
        let usual = (PDFLayout.median(lines.map(measured)) * 2).rounded() / 2
        for line in lines {
            var style = PDFTextStyle()
            style.family = "Arial"
            let own = (measured(line) * 2).rounded() / 2
            style.size = max(5, abs(own - usual) < (line.text.count < 8 ? 0.35 : 0.15) * usual ? usual : own)
            let baseline = line.rect.maxY - 0.2 * line.rect.height
            let step = line.rect.width / CGFloat(line.text.count)
            for (index, character) in line.text.enumerated() {
                let isSpace = character.isWhitespace
                content.glyphs.append(PDFGlyph(text: String(character),
                                               rect: CGRect(x: line.rect.minX + CGFloat(index) * step, y: baseline - (isSpace ? 0 : 0.7 * style.size),
                                                            width: step, height: isSpace ? 0 : 0.7 * style.size),
                                               baseline: baseline, style: style))
            }
        }
        content.images = []
        content.drawings = []
    }
}

/// Text repeated at the top or bottom of the pages, taken out of them to
/// become Word's header and footer.
struct RunningText {
    private(set) var header: [PDFFragment] = []
    private(set) var footer: [PDFFragment] = []
    private(set) var firstPageNumber = 1
    /// A title page without the header and footer the others have.
    private(set) var firstPageIsPlain = false

    init(_ pages: inout [PDFLayout]) {
        guard pages.count >= 2 else { return }
        defer { if (header + footer).isEmpty { firstPageIsPlain = false } }
        for isHeader in [true, false] {
            func inBand(_ fragment: PDFFragment, _ page: PDFLayout) -> Bool {
                isHeader ? fragment.rect.maxY < 0.1 * page.size.height : fragment.rect.minY > 0.9 * page.size.height
            }
            func key(_ fragment: PDFFragment) -> String {
                fragment.text.map { $0.isNumber ? "#" : String($0) }.joined().replacingOccurrences(of: "#+", with: "#", options: .regularExpression)
                    + "@\(Int((fragment.baseline / 4).rounded()))"
            }
            var seen: [String: [Int]] = [:]
            for (index, page) in pages.enumerated() {
                for name in Set(page.fragments.filter { inBand($0, page) }.map(key)) { seen[name, default: []].append(index) }
            }
            // On most pages; a title page often has none.
            let repeated = seen.filter { $0.value.count >= max(2, Int((Double(pages.count) * 0.6).rounded(.up))) }
            guard !repeated.isEmpty, let model = pages.indices.last(where: { index in repeated.values.allSatisfy { $0.contains(index) } }) else { continue }
            var found = pages[model].fragments.filter { inBand($0, pages[model]) && repeated[key($0)] != nil }
            for index in found.indices {
                if let first = Self.numberPages(&found[index], key: key(found[index]), on: model, of: pages, matching: key) { firstPageNumber = first }
            }
            if isHeader { header = found } else { footer = found }
            if repeated.values.allSatisfy({ !$0.contains(0) }) { firstPageIsPlain = true }
            for index in pages.indices {
                let page = pages[index]
                pages[index].fragments.removeAll { inBand($0, page) && repeated[key($0)] != nil }
            }
        }
    }

    /// Replaces the number that counts up with the page by a field. Returns
    /// the first page's number.
    private static func numberPages(_ fragment: inout PDFFragment, key: String, on model: Int, of pages: [PDFLayout],
                                    matching: (PDFFragment) -> String) -> Int? {
        func numbers(_ text: String) -> [Int] { text.split { !($0.isASCII && $0.isNumber) }.compactMap { Int($0) } }
        let samples = pages.enumerated().compactMap { index, page in
            page.fragments.first { matching($0) == key }.map { (index, numbers($0.text)) }
        }
        guard let count = samples.first?.1.count, count > 0, samples.count >= 2, samples.allSatisfy({ $0.1.count == count }) else { return nil }
        guard let position = (0..<count).first(where: { slot in Set(samples.map { $0.1[slot] - $0.0 }).count == 1 }) else { return nil }
        // Find that number's glyphs and put the field in their place.
        var slot = -1, wasDigit = false, range: Range<Int>?
        for (index, glyph) in fragment.glyphs.enumerated() {
            let isDigit = glyph.text.allSatisfy { $0.isASCII && $0.isNumber }
            if isDigit && !wasDigit { slot += 1 }
            if isDigit && slot == position { range = (range?.lowerBound ?? index)..<(index + 1) }
            wasDigit = isDigit
        }
        guard let range else { return nil }
        var field = fragment.glyphs[range.lowerBound]
        field.text = DocxWriter.pageNumber
        field.rect = fragment.glyphs[range].dropFirst().reduce(field.rect) { $0.union($1.rect) }
        fragment.glyphs.replaceSubrange(range, with: [field])
        return samples[0].1[position] - samples[0].0
    }
}
