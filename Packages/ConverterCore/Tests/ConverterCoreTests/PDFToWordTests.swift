import AppKit
import PDFKit
import XCTest
@testable import ConverterCore

/// PDF → Word on pages drawn here, so each test knows what the document
/// should have become: which lines are one paragraph, which are a table.
final class PDFToWordTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = try makeTemporaryFolder("PDFToWord")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Paragraphs

    func testLinesBecomeParagraphsAndKeepTheirStyle() async throws {
        let xml = try await convert { page in
            page.text("Annual Report", x: 60, y: 60, size: 24, font: "Arial-BoldMT", color: .blue)
            page.lines(["The first paragraph is long enough to need several lines, and its last word is bro-",
                        "ken by a hyphen. Қазақша мәтін де дұрыс шығуы керек, әрбір әріп өз орнында, and it",
                        "ends here."], x: 60, y: 110)
            page.lines(["A second paragraph starts after a gap and stays apart from the one above it, as it",
                        "should."], x: 60, y: 170)
        }
        XCTAssertEqual(xml.paragraphs, [
            "Annual Report",
            "The first paragraph is long enough to need several lines, and its last word is broken by a hyphen. "
                + "Қазақша мәтін де дұрыс шығуы керек, әрбір әріп өз орнында, and it ends here.",
            "A second paragraph starts after a gap and stays apart from the one above it, as it should.",
        ])
        XCTAssertTrue(xml.document.contains("<w:pStyle w:val=\"Heading1\"/>"))
        XCTAssertTrue(xml.document.contains("w:ascii=\"Arial\""))
        XCTAssertTrue(xml.document.contains("<w:b/>"))
    }

    /// PDFKit numbers letters and their places differently, and the two drift
    /// apart line by line; a long page is where that shows.
    func testEveryWordOfALongPageSurvivesInOrder() async throws {
        let lines = (1...48).map { "Line \($0) has an efficient office, a fifth flight and five waffles for \($0 * 7) people." }
        let xml = try await convert { page in
            page.lines(lines, x: 60, y: 60, size: 10, leading: 14)
            page.text("7", x: 300, y: 800, size: 9)
        }
        let words = { (text: String) in text.split(whereSeparator: \.isWhitespace).map(String.init) }
        XCTAssertEqual(words(xml.paragraphs.joined(separator: " ")), words(lines.joined(separator: " ") + " 7"))
    }

    func testListsAreLists() async throws {
        let xml = try await convert { page in
            page.text("Some words before the list.", x: 60, y: 60)
            for (index, item) in ["Apples", "Pears"].enumerated() {
                // A bullet drawn as a disc, as browsers do.
                page.context.setFillColor(.black)
                page.context.fillEllipse(in: page.flipped(CGRect(x: 66, y: 86.5 + CGFloat(index) * 16, width: 3.5, height: 3.5)))
                page.text(item, x: 80, y: 82 + CGFloat(index) * 16)
            }
            page.text("1. Wash", x: 66, y: 124)
            page.text("2. Eat", x: 66, y: 140)
        }
        XCTAssertEqual(xml.count(of: "<w:numId w:val=\"1\"/>"), 2)
        XCTAssertTrue(xml.paragraphs.contains("Apples"))
        XCTAssertTrue(xml.paragraphs.contains("1.\tWash"), "\(xml.paragraphs)")
    }

    func testIndexesAreRaisedAndLowered() async throws {
        let xml = try await convert { page in
            page.text("The area is 25 m", x: 60, y: 60, size: 12)
            page.text("2", x: 150.5, y: 59, size: 7)
            page.text("of H", x: 160, y: 60, size: 12)
            page.text("2", x: 183.5, y: 67.5, size: 7)
            page.text("O.", x: 187.5, y: 60, size: 12)
        }
        XCTAssertEqual(xml.paragraphs, ["The area is 25 m2 of H2O."])
        XCTAssertEqual(xml.count(of: "w:val=\"superscript\""), 1)
        XCTAssertEqual(xml.count(of: "w:val=\"subscript\""), 1)
    }

    func testWhatAClipHidesStaysHidden() async throws {
        let xml = try await convert { page in
            page.text("Seen on the page.", x: 60, y: 60)
            page.context.saveGState()
            page.context.clip(to: page.flipped(CGRect(x: 60, y: 100, width: 200, height: 40)))
            page.text("Inside the clip.", x: 60, y: 110)
            page.text("Cut off by it.", x: 60, y: 200)
            page.context.restoreGState()
        }
        XCTAssertEqual(xml.paragraphs, ["Seen on the page.", "Inside the clip."])
    }

    // MARK: Tables

    func testARuledTableKeepsItsMergedCells() async throws {
        let xml = try await convert { page in
            // Two header cells over three columns, then a plain row.
            page.box(CGRect(x: 60, y: 60, width: 200, height: 24)); page.text("Wide", x: 66, y: 66)
            page.box(CGRect(x: 260, y: 60, width: 100, height: 24)); page.text("Total", x: 266, y: 66)
            for (index, word) in ["One", "Two", "Three"].enumerated() {
                page.box(CGRect(x: 60 + CGFloat(index) * 100, y: 84, width: 100, height: 24))
                page.text(word, x: 66 + CGFloat(index) * 100, y: 90)
            }
        }
        XCTAssertEqual(xml.count(of: "<w:tbl>"), 1)
        XCTAssertEqual(xml.count(of: "<w:tr>"), 2)
        XCTAssertEqual(xml.count(of: "<w:gridSpan w:val=\"2\"/>"), 1)
        XCTAssertEqual(xml.paragraphs.filter { !$0.isEmpty }, ["Wide", "Total", "One", "Two", "Three"])
    }

    func testATableWithOnlyHorizontalLines() async throws {
        let rows = [["Model", "Score", "Cost"], ["Small", "24.6", "2.3"], ["Medium", "25.1", "9.6"], ["Large", "26.0", "12.0"]]
        let xml = try await convert { page in
            for y in [58.0, 78, 142] { page.line(from: CGPoint(x: 60, y: y), to: CGPoint(x: 360, y: y)) }
            for (r, row) in rows.enumerated() {
                for (c, cell) in row.enumerated() { page.text(cell, x: 66 + CGFloat(c) * 100, y: 62 + CGFloat(r) * 20) }
            }
        }
        XCTAssertEqual(xml.count(of: "<w:tbl>"), 1)
        XCTAssertEqual(xml.count(of: "<w:tr>"), 4)
        XCTAssertEqual(xml.count(of: "<w:tc>"), 12)
        XCTAssertEqual(xml.paragraphs.filter { !$0.isEmpty }, rows.flatMap { $0 })
    }

    func testAHeadingOverTwoColumnsLeavesThemApart() async throws {
        let xml = try await convert { page in
            for y in [58.0, 98, 162] { page.line(from: CGPoint(x: 60, y: y), to: CGPoint(x: 330, y: y)) }
            page.text("A heading over both", x: 188, y: 62)
            for (r, row) in [["", "Left", "Right"], ["First long label here", "24.6", "2.3"], ["Second", "25.1", "9.6"], ["Third", "26.0", "12.0"]].enumerated() {
                for (c, cell) in row.enumerated() where !cell.isEmpty { page.text(cell, x: [66, 200, 260][c], y: 82 + CGFloat(r) * 20) }
            }
        }
        XCTAssertEqual(xml.count(of: "<w:tr>"), 5)
        XCTAssertEqual(xml.count(of: "<w:gridSpan w:val=\"2\"/>"), 1)
        XCTAssertEqual(xml.paragraphs.filter { !$0.isEmpty },
                       ["A heading over both", "Left", "Right", "First long label here", "24.6", "2.3", "Second", "25.1", "9.6", "Third", "26.0", "12.0"])
    }

    /// The grid of a chart looks like the lines of a table. Word refuses a
    /// file with a table that has no rows.
    func testAChartIsAPictureNotATable() async throws {
        let xml = try await convert { page in
            page.text("Before the chart.", x: 60, y: 50)
            for y in stride(from: 100.0, through: 220, by: 30) { page.line(from: CGPoint(x: 80, y: y), to: CGPoint(x: 320, y: y)) }
            page.context.setStrokeColor(.black)
            page.context.move(to: CGPoint(x: 80, y: 842 - 210))
            for step in 1...12 { page.context.addQuadCurve(to: CGPoint(x: 80 + step * 20, y: 842 - 210 + step * 8), control: CGPoint(x: 72 + step * 20, y: 842 - 214 + step * 8)) }
            page.context.strokePath()
            page.text("After the chart.", x: 60, y: 250)
        }
        XCTAssertEqual(xml.count(of: "<w:tbl>"), 0)
        XCTAssertEqual(xml.count(of: "<wp:inline"), 1)
        XCTAssertEqual(xml.paragraphs.filter { !$0.isEmpty }, ["Before the chart.", "After the chart."])
    }

    // MARK: Pages

    func testTwoColumnsAreReadOneAfterTheOther() async throws {
        let left = (1...8).map { "Left column line number \($0) runs to the edge" }, right = (1...8).map { "Right column line number \($0) goes the same" }
        let xml = try await convert { page in
            page.lines(left, x: 60, y: 60, size: 10)
            page.lines(right, x: 310, y: 60, size: 10)
        }
        XCTAssertEqual(xml.count(of: "<w:cols w:num=\"2\""), 1)
        XCTAssertEqual(xml.count(of: "<w:tbl>"), 0)
        let text = xml.paragraphs.joined(separator: " ")
        let lastLeft = try XCTUnwrap(text.range(of: "Left column line number 8")), firstRight = try XCTUnwrap(text.range(of: "Right column line number 1"))
        XCTAssertLessThan(lastLeft.lowerBound, firstRight.lowerBound)
    }

    func testRepeatedLinesBecomeHeaderAndFooter() async throws {
        let xml = try await convert(pages: 3) { page in
            page.text("Annual plan", x: 60, y: 30, size: 9)
            page.text("Body of page \(["one", "two", "three"][page.number - 1]).", x: 60, y: 100)
            page.text("Page \(page.number)", x: 280, y: 805, size: 9)
        }
        XCTAssertEqual(xml.paragraphs.filter { !$0.isEmpty }, ["Body of page one.", "Body of page two.", "Body of page three."])
        XCTAssertTrue(xml.part("word/header1.xml").contains("Annual plan"))
        XCTAssertTrue(xml.part("word/footer1.xml").contains(" PAGE "))
        XCTAssertEqual(xml.count(of: "<w:pageBreakBefore/>"), 2)
    }

    /// Stored sideways and shown upright by /Rotate, or lying on its side.
    func testTurnedPagesReadLikeUprightOnes() async throws {
        let draw = { (page: PageCanvas) in
            page.text("A heading", x: 60, y: 60, size: 20)
            page.lines(["The words of this paragraph come out in the same order whichever way", "the sheet was turned when it was saved."], x: 60, y: 100)
        }
        let upright = try await convert(draw: draw).paragraphs
        XCTAssertEqual(upright.count, 2)
        for turn in [90, 180, 270] {
            let sideways = try await convert(edit: { $0.page(at: 0)!.rotation = turn }, draw: draw).paragraphs
            XCTAssertEqual(sideways.filter { !$0.isEmpty }, upright, "turned by \(turn)")
        }
        let stored = try await convert(storedSideways: true, edit: { $0.page(at: 0)!.rotation = 90 }, draw: draw).paragraphs
        XCTAssertEqual(stored.filter { !$0.isEmpty }, upright)
    }

    func testAPictureIsKept() async throws {
        let xml = try await convert { page in
            page.text("Before the picture.", x: 60, y: 60)
            page.context.draw(Samples.testCard(), in: page.flipped(CGRect(x: 60, y: 90, width: 160, height: 100)))
            page.text("After the picture.", x: 60, y: 210)
        }
        XCTAssertEqual(xml.count(of: "<wp:inline"), 1)
        XCTAssertEqual(xml.count(of: "cx=\"\(160 * 12700)\" cy=\"\(100 * 12700)\""), 2)
        XCTAssertGreaterThan(xml.size(of: "word/media/image1.jpeg"), 500)
    }

    func testAScanIsRead() async throws {
        let source = folder.appendingPathComponent("typed.pdf")
        try PageCanvas.write(to: source, pages: 1) { page in
            page.lines(["This page was scanned, so it holds a picture", "of words and no text at all."], x: 60, y: 80, size: 14)
        }
        let page = try XCTUnwrap(PDFDocument(url: source)?.page(at: 0)?.pageRef)
        let image = try PDFToImagesConverter.render(page, dpi: 150, opaque: true)
        let xml = try await convert { $0.context.draw(image, in: CGRect(origin: .zero, size: PageCanvas.size)) }
        XCTAssertTrue(xml.paragraphs.joined(separator: " ").contains("This page was scanned"), "\(xml.paragraphs)")
    }

    func testPasswordsAndEmptyPagesAreExplained() async throws {
        let locked = folder.appendingPathComponent("locked.pdf"), blank = folder.appendingPathComponent("blank.pdf")
        try PageCanvas.write(to: blank, pages: 1) { _ in }
        XCTAssertTrue(PDFDocument(url: blank)!.write(to: locked, withOptions: [.userPasswordOption: "a", .ownerPasswordOption: "b"]))
        for file in [locked, blank] {
            do {
                _ = try await JobRunner.run(PDFToWordConverter(), on: InputFile(url: file))
                XCTFail("\(file.lastPathComponent) should fail")
            } catch let error as ConversionError {
                XCTAssertTrue(error.localizedDescription.contains(file.lastPathComponent), error.localizedDescription)
            }
        }
    }

    // MARK: Helpers

    private func convert(pages: Int = 1, storedSideways: Bool = false, edit: ((PDFDocument) -> Void)? = nil,
                         draw: @escaping (PageCanvas) -> Void) async throws -> WordFile {
        let source = folder.appendingPathComponent("\(UUID().uuidString).pdf")
        try PageCanvas.write(to: source, pages: pages, sideways: storedSideways, draw: draw)
        if let edit {
            let document = try XCTUnwrap(PDFDocument(url: source))
            edit(document)
            // Not over the file PDFKit is still reading from.
            let edited = try XCTUnwrap(document.dataRepresentation())
            try edited.write(to: source)
        }
        return try WordFile(await JobRunner.run(PDFToWordConverter(), on: InputFile(url: source)))
    }
}

/// An A4 PDF page to draw on, measured from the top left.
private struct PageCanvas {
    static let size = CGSize(width: 595, height: 842)
    let context: CGContext
    let number: Int

    static func write(to url: URL, pages: Int, sideways: Bool = false, draw: (PageCanvas) -> Void) throws {
        var box = CGRect(origin: .zero, size: sideways ? CGSize(width: size.height, height: size.width) : size)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for number in 1...pages {
            context.beginPDFPage(nil)
            if sideways {
                context.translateBy(x: box.width, y: 0)
                context.rotate(by: .pi / 2)
            }
            draw(PageCanvas(context: context, number: number))
            context.endPDFPage()
        }
        context.closePDF()
    }

    func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: Self.size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    func text(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat = 11, font: String = "ArialMT", color: NSColor = .black) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: NSFont(name: font, size: size)!, .foregroundColor: color,
        ]))
        context.textPosition = CGPoint(x: x, y: Self.size.height - y - size * 0.9)
        CTLineDraw(line, context)
    }

    func lines(_ strings: [String], x: CGFloat, y: CGFloat, size: CGFloat = 11, leading: CGFloat? = nil) {
        for (index, string) in strings.enumerated() { text(string, x: x, y: y + CGFloat(index) * (leading ?? size * 1.3), size: size) }
    }

    func line(from start: CGPoint, to end: CGPoint) {
        context.setStrokeColor(.black)
        context.strokeLineSegments(between: [start, end].map { CGPoint(x: $0.x, y: Self.size.height - $0.y) })
    }

    func box(_ rect: CGRect) {
        context.setStrokeColor(.black)
        context.stroke(flipped(rect))
    }
}

/// The parts of a .docx, unpacked with the system's unzip so a broken
/// archive is noticed.
private struct WordFile {
    let url: URL
    let document: String

    init(_ url: URL) throws {
        self.url = url
        document = String(decoding: Self.unzip(url, "word/document.xml"), as: UTF8.self)
        let xml = try XMLDocument(xmlString: document)
        XCTAssertEqual(try xml.nodes(forXPath: "//w:tbl[not(w:tr)] | //w:tc[not(w:p)]").count, 0, "Word calls such a file damaged")
        XCTAssertFalse(document.isEmpty)
    }

    /// Text of each paragraph, tabs included, in document order.
    var paragraphs: [String] {
        guard let xml = try? XMLDocument(xmlString: document), let nodes = try? xml.nodes(forXPath: "//w:p") else { return [] }
        return nodes.map(Self.text)
    }

    /// `.//w:t` from a node also finds what comes after it, so walk instead.
    private static func text(_ node: XMLNode) -> String {
        if node.name == "w:t" { return node.stringValue ?? "" }
        if node.name == "w:tab", node.parent?.name == "w:r" { return "\t" }
        return (node.children ?? []).map(text).joined()
    }

    func count(of string: String) -> Int { document.components(separatedBy: string).count - 1 }
    func part(_ name: String) -> String { String(decoding: Self.unzip(url, name), as: UTF8.self) }
    func size(of name: String) -> Int { Self.unzip(url, name).count }

    private static func unzip(_ url: URL, _ name: String) -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, name]
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "unzip \(name)")
        return data
    }
}
