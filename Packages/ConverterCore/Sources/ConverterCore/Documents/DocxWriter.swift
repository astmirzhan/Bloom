import CoreGraphics
import Foundation

/// Writes the paragraphs, tables and pictures found in a PDF as a Word
/// document. Sizes are exact (line heights, gaps, column widths), so each
/// page breaks where the PDF's did.
struct DocxWriter {
    struct Margins: Equatable {
        var top: CGFloat = 72, left: CGFloat = 72, bottom: CGFloat = 72, right: CGFloat = 72
        var header: CGFloat = 36, footer: CGFloat = 36
    }

    struct Page {
        var size: CGSize
        var margins: Margins
        var sections: [DocSection]
    }

    /// Stands for the page number in header and footer text.
    static let pageNumber = "\u{E000}"

    var pages: [Page]
    var header: [DocParagraph] = []
    var footer: [DocParagraph] = []
    var firstPageNumber = 1
    var firstPageIsPlain = false
    var bodyStyle = PDFTextStyle()
    /// Renders a part of page `index`; returns the file and its extension.
    var picture: (_ page: Int, _ picture: DocPicture) throws -> (data: Data, fileExtension: String)?

    private var media: [(name: String, data: Data)] = []
    private var links: [String] = []
    private var body = ""
    private var floating: [String] = []
    private var pictureCount = 0

    init(pages: [Page], picture: @escaping (Int, DocPicture) throws -> (data: Data, fileExtension: String)?) {
        self.pages = pages
        self.picture = picture
    }

    // MARK: - Package

    mutating func data(progress: (Double) -> Void) throws -> Data {
        try writeBody(progress: progress)
        var zip = ZipWriter()
        let main = "application/vnd.openxmlformats-officedocument.wordprocessingml."
        var types = """
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>\
        <Default Extension="jpeg" ContentType="image/jpeg"/>\
        <Override PartName="/word/document.xml" ContentType="\(main)document.main+xml"/>\
        <Override PartName="/word/styles.xml" ContentType="\(main)styles+xml"/>\
        <Override PartName="/word/settings.xml" ContentType="\(main)settings+xml"/>\
        <Override PartName="/word/numbering.xml" ContentType="\(main)numbering+xml"/>
        """
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        var relations = ""
        func relate(_ id: String, _ type: String, _ target: String, external: Bool = false) {
            relations += "<Relationship Id=\"\(id)\" Type=\"\(office)/\(type)\" Target=\"\(Self.escape(target))\"\(external ? " TargetMode=\"External\"" : "")/>"
        }
        relate("styles", "styles", "styles.xml")
        relate("settings", "settings", "settings.xml")
        relate("numbering", "numbering", "numbering.xml")
        for (index, item) in media.enumerated() { relate("image\(index + 1)", "image", "media/\(item.name)") }
        for (index, link) in links.enumerated() { relate("link\(index + 1)", "hyperlink", link, external: true) }
        for (name, tag, paragraphs) in [("header", "hdr", header), ("footer", "ftr", footer)] where !paragraphs.isEmpty {
            types += "<Override PartName=\"/word/\(name)1.xml\" ContentType=\"\(main)\(name)+xml\"/>"
            relate(name, name, "\(name)1.xml")
            // Links would need the part's own relationships; keep the text.
            let xml = paragraphs.map { paragraph in
                var plain = paragraph
                for index in plain.runs.indices { plain.runs[index].style.link = nil }
                return paragraphXML(plain)
            }.joined()
            zip.add("word/\(name)1.xml", Self.part("<w:\(tag) \(Self.namespaces)>\(xml)</w:\(tag)>"))
        }
        zip.add("[Content_Types].xml", Self.part("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\(types)</Types>"))
        zip.add("_rels/.rels", Self.part("""
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="document" Type="\(office)/officeDocument" Target="word/document.xml"/></Relationships>
        """))
        zip.add("word/_rels/document.xml.rels", Self.part("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(relations)</Relationships>"))
        zip.add("word/document.xml", Self.part("<w:document \(Self.namespaces)><w:body>\(body)</w:body></w:document>"))
        zip.add("word/styles.xml", Self.part(styles))
        zip.add("word/settings.xml", Self.part("""
        <w:settings \(Self.namespaces)><w:defaultTabStop w:val="720"/><w:characterSpacingControl w:val="doNotCompress"/>\
        <w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
        """))
        zip.add("word/numbering.xml", Self.part("""
        <w:numbering \(Self.namespaces)><w:abstractNum w:abstractNumId="0"><w:nsid w:val="1A2B3C4D"/><w:multiLevelType w:val="singleLevel"/><w:tmpl w:val="5E6F7A8B"/>\
        <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/>\
        <w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>\
        <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>
        """))
        for item in media { zip.add("word/media/\(item.name)", item.data) }
        return zip.finished()
    }

    private static let namespaces = """
    xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
    """

    private static func part(_ xml: String) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + xml).utf8)
    }

    private var styles: String {
        let base = bodyStyle
        let headings = (1...3).map { level in
            """
            <w:style w:type="paragraph" w:styleId="Heading\(level)"><w:name w:val="heading \(level)"/><w:basedOn w:val="Normal"/>\
            <w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="\(level - 1)"/></w:pPr></w:style>
            """
        }.joined()
        return """
        <w:styles \(Self.namespaces)><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts \(Self.fonts(base.family))/>\
        <w:sz w:val="\(Self.half(base.size))"/><w:szCs w:val="\(Self.half(base.size))"/></w:rPr></w:rPrDefault>\
        <w:pPrDefault><w:pPr><w:widowControl w:val="0"/><w:spacing w:before="0" w:after="0"/></w:pPr></w:pPrDefault></w:docDefaults>\
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>\
        \(headings)<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:qFormat/></w:style>\
        </w:styles>
        """
    }

    // MARK: - Body

    /// One flow of text: the section that's open, waiting for its properties.
    private struct Flow: Equatable {
        var size: CGSize
        var margins: Margins
        var columns: [CGFloat] = []
        var gutter: CGFloat = 0
    }

    private mutating func writeBody(progress: (Double) -> Void) throws {
        var open: Flow?
        var openStartsPage = true, openPage = 0
        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            var startsPage = true
            let sections = page.sections.isEmpty ? [DocSection(columns: [[]])] : page.sections
            for section in sections {
                var flow = Flow(size: page.size, margins: page.margins)
                if section.columns.count > 1 {
                    let width = page.size.width - page.margins.left - page.margins.right
                    flow.columns = [section.leftWidth, width - section.leftWidth - section.gutter]
                    flow.gutter = section.gutter
                }
                // Single-column pages share a section, with a page break between.
                let joins = open == flow && flow.columns.isEmpty && startsPage
                if let previous = open, !joins {
                    body += "<w:p><w:pPr>\(Self.tinyLine)\(sectionXML(previous, startsPage: openStartsPage, isFirst: openPage == 0))</w:pPr></w:p>"
                    openStartsPage = startsPage
                    openPage = index
                }
                open = flow
                var breakBefore = joins && index > 0
                for (column, blocks) in section.columns.enumerated() {
                    if column > 0 { body += "<w:p><w:pPr>\(Self.tinyLine)</w:pPr><w:r><w:br w:type=\"column\"/></w:r></w:p>" }
                    try write(blocks, page: index, breakBefore: &breakBefore)
                }
                if breakBefore { body += Self.emptyParagraph(breakBefore: true) }
                startsPage = false
            }
            progress(Double(index + 1) / Double(pages.count))
        }
        if let open { body += sectionXML(open, startsPage: openStartsPage, isFirst: openPage == 0) }
    }

    private mutating func write(_ blocks: [DocBlock], page: Int, breakBefore: inout Bool) throws {
        var afterTable = false
        // Pictures placed on the page hang on the first text that follows.
        for case .picture(let picture) in blocks where picture.isFloating {
            if let xml = try pictureXML(picture, page: page) { floating.append(xml) }
        }
        for block in blocks {
            switch block {
            case .paragraph(let paragraph):
                body += paragraphXML(paragraph, breakBefore: breakBefore)
                breakBefore = false
                afterTable = false
            case .rule(let rule):
                // A border on an empty line one point high.
                let color = rule.color ?? "auto", size = max(2, min(48, Int((rule.thickness * 8).rounded())))
                body += "<w:p><w:pPr>\(breakBefore ? "<w:pageBreakBefore/>" : "")<w:pBdr><w:top w:val=\"single\" w:sz=\"\(size)\" w:space=\"0\" w:color=\"\(color)\"/></w:pBdr>"
                    + "<w:spacing w:before=\"\(Self.twips(rule.spaceBefore))\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/>"
                    + "<w:ind w:left=\"\(Self.twips(rule.leftIndent))\" w:right=\"\(Self.twips(rule.rightIndent))\"/></w:pPr></w:p>"
                breakBefore = false
                afterTable = false
            case .table(let table):
                // Neighbouring tables merge without a paragraph between them.
                if afterTable || breakBefore || table.spaceBefore > 1 || !floating.isEmpty {
                    let anchors = floating.map { "<w:r>\($0)</w:r>" }.joined()
                    floating = []
                    let gap = max(1, table.spaceBefore)
                    body += "<w:p><w:pPr>\(breakBefore ? "<w:pageBreakBefore/>" : "")<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"\(Self.twips(gap))\" w:lineRule=\"exact\"/></w:pPr>\(anchors)</w:p>"
                }
                body += tableXML(table)
                breakBefore = false
                afterTable = true
            case .picture(let picture):
                guard !picture.isFloating, let xml = try pictureXML(picture, page: page) else { continue }
                body += "<w:p><w:pPr>\(breakBefore ? "<w:pageBreakBefore/>" : "")<w:spacing w:before=\"\(Self.twips(picture.spaceBefore))\" w:after=\"0\"/>"
                    + "<w:ind w:left=\"\(Self.twips(picture.rect.minX - picture.regionLeft))\"/><w:rPr><w:sz w:val=\"2\"/><w:szCs w:val=\"2\"/></w:rPr></w:pPr><w:r><w:rPr><w:sz w:val=\"2\"/></w:rPr>\(xml)</w:r></w:p>"
                breakBefore = false
                afterTable = false
            }
        }
        if afterTable || !floating.isEmpty {
            let anchors = floating.map { "<w:r>\($0)</w:r>" }.joined()
            floating = []
            body += "<w:p><w:pPr>\(breakBefore ? "<w:pageBreakBefore/>" : "")\(Self.tinyLine)</w:pPr>\(anchors)</w:p>"
            breakBefore = false
        }
    }

    private static let tinyLine = "<w:spacing w:before=\"0\" w:after=\"0\" w:line=\"20\" w:lineRule=\"exact\"/>"

    private static func emptyParagraph(breakBefore: Bool) -> String {
        "<w:p><w:pPr>\(breakBefore ? "<w:pageBreakBefore/>" : "")\(tinyLine)</w:pPr></w:p>"
    }

    private func sectionXML(_ flow: Flow, startsPage: Bool, isFirst: Bool) -> String {
        let m = flow.margins
        var xml = "<w:sectPr>"
        if !header.isEmpty { xml += "<w:headerReference w:type=\"default\" r:id=\"header\"/>" }
        if !footer.isEmpty { xml += "<w:footerReference w:type=\"default\" r:id=\"footer\"/>" }
        xml += "<w:type w:val=\"\(startsPage ? "nextPage" : "continuous")\"/>"
        xml += "<w:pgSz w:w=\"\(Self.twips(flow.size.width))\" w:h=\"\(Self.twips(flow.size.height))\"\(flow.size.width > flow.size.height ? " w:orient=\"landscape\"" : "")/>"
        xml += "<w:pgMar w:top=\"\(Self.twips(m.top))\" w:right=\"\(Self.twips(m.right))\" w:bottom=\"\(Self.twips(m.bottom))\" w:left=\"\(Self.twips(m.left))\" w:header=\"\(Self.twips(m.header))\" w:footer=\"\(Self.twips(m.footer))\" w:gutter=\"0\"/>"
        if firstPageNumber != 1, flow == Flow(size: pages[0].size, margins: pages[0].margins) { xml += "<w:pgNumType w:start=\"\(firstPageNumber)\"/>" }
        if flow.columns.isEmpty {
            xml += "<w:cols w:space=\"720\"/>"
        } else {
            xml += "<w:cols w:num=\"2\" w:equalWidth=\"0\"><w:col w:w=\"\(Self.twips(flow.columns[0]))\" w:space=\"\(Self.twips(flow.gutter))\"/><w:col w:w=\"\(Self.twips(flow.columns[1]))\"/></w:cols>"
        }
        if isFirst && firstPageIsPlain { xml += "<w:titlePg/>" }
        return xml + "</w:sectPr>"
    }

    // MARK: - Paragraphs

    private mutating func paragraphXML(_ paragraph: DocParagraph, breakBefore: Bool = false) -> String {
        var xml = "<w:p><w:pPr>"
        if let heading = paragraph.heading {
            xml += "<w:pStyle w:val=\"Heading\(heading)\"/>"
        } else if paragraph.marker != nil {
            xml += "<w:pStyle w:val=\"ListParagraph\"/>"
        }
        if breakBefore { xml += "<w:pageBreakBefore/>" }
        if paragraph.marker == .bullet { xml += "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>" }
        if case .typed = paragraph.marker {
            xml += "<w:tabs><w:tab w:val=\"left\" w:pos=\"\(Self.twips(paragraph.leftIndent))\"/></w:tabs>"
        } else if !paragraph.tabs.isEmpty {
            xml += "<w:tabs>" + paragraph.tabs.map { "<w:tab w:val=\"\($0.isRight ? "right" : "left")\" w:pos=\"\(Self.twips($0.position))\"/>" }.joined() + "</w:tabs>"
        }
        if paragraph.isRightToLeft { xml += "<w:bidi/>" }
        xml += "<w:spacing w:before=\"\(Self.twips(paragraph.spaceBefore))\" w:after=\"0\" w:line=\"\(max(20, Self.twips(paragraph.lineHeight)))\" w:lineRule=\"exact\"/>"
        var indent = "w:left=\"\(Self.twips(paragraph.leftIndent))\" w:right=\"\(Self.twips(paragraph.rightIndent))\""
        if paragraph.firstIndent < 0 { indent += " w:hanging=\"\(Self.twips(-paragraph.firstIndent))\"" }
        if paragraph.firstIndent > 0 { indent += " w:firstLine=\"\(Self.twips(paragraph.firstIndent))\"" }
        if paragraph.marker != nil && paragraph.firstIndent == 0 { indent += " w:hanging=\"0\"" }
        xml += "<w:ind \(indent)/><w:jc w:val=\"\(paragraph.alignment.rawValue)\"/>"
        // The bullet takes its size and colour from the paragraph mark.
        if paragraph.marker != nil, let style = paragraph.runs.first?.style { xml += "<w:rPr>\(Self.properties(plain(style)))</w:rPr>" }
        xml += "</w:pPr>"
        xml += floating.map { "<w:r>\($0)</w:r>" }.joined()
        floating = []

        var runs = paragraph.runs
        if case .typed(let marker) = paragraph.marker {
            runs.insert(DocRun(text: marker + "\t", style: plain(runs.first?.style ?? bodyStyle)), at: 0)
        }
        for run in runs {
            var content = runXML(run, spacing: paragraph.letterSpacing)
            if paragraph.isRightToLeft { content = content.replacingOccurrences(of: "</w:rPr>", with: "<w:rtl/></w:rPr>") }
            if let link = run.style.link {
                let index = links.firstIndex(of: link) ?? links.count
                if index == links.count { links.append(link) }
                xml += "<w:hyperlink r:id=\"link\(index + 1)\">\(content)</w:hyperlink>"
            } else {
                xml += content
            }
        }
        return xml + "</w:p>"
    }

    private func plain(_ style: PDFTextStyle) -> PDFTextStyle {
        var style = style
        style.link = nil
        style.underline = false
        (style.superscript, style.isSubscript) = (false, false)
        return style
    }

    private func runXML(_ run: DocRun, spacing: CGFloat) -> String {
        let properties = "<w:rPr>\(Self.properties(run.style, spacing: spacing))</w:rPr>"
        var xml = "", text = ""
        func flush() {
            if !text.isEmpty { xml += "<w:r>\(properties)<w:t xml:space=\"preserve\">\(Self.escape(text))</w:t></w:r>" }
            text = ""
        }
        for character in run.text {
            if character == "\t" {
                flush()
                xml += "<w:r>\(properties)<w:tab/></w:r>"
            } else if String(character) == Self.pageNumber {
                flush()
                xml += "<w:r>\(properties)<w:fldChar w:fldCharType=\"begin\"/></w:r><w:r>\(properties)<w:instrText xml:space=\"preserve\"> PAGE </w:instrText></w:r>"
                    + "<w:r>\(properties)<w:fldChar w:fldCharType=\"separate\"/></w:r><w:r>\(properties)<w:t>1</w:t></w:r><w:r>\(properties)<w:fldChar w:fldCharType=\"end\"/></w:r>"
            } else {
                text.append(character)
            }
        }
        flush()
        return xml
    }

    private static func properties(_ style: PDFTextStyle, spacing: CGFloat = 0) -> String {
        var xml = "<w:rFonts \(fonts(style.family))/>"
        if style.bold { xml += "<w:b/><w:bCs/>" }
        if style.italic { xml += "<w:i/><w:iCs/>" }
        if let color = style.color { xml += "<w:color w:val=\"\(color)\"/>" }
        let twentieths = Int((spacing * 20).rounded())
        if twentieths != 0 { xml += "<w:spacing w:val=\"\(twentieths)\"/>" }
        xml += "<w:sz w:val=\"\(half(style.size))\"/><w:szCs w:val=\"\(half(style.size))\"/>"
        if style.underline { xml += "<w:u w:val=\"single\"/>" }
        if style.superscript { xml += "<w:vertAlign w:val=\"superscript\"/>" }
        if style.isSubscript { xml += "<w:vertAlign w:val=\"subscript\"/>" }
        return xml
    }

    private static func fonts(_ family: String) -> String {
        let name = escape(family)
        return "w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:cs=\"\(name)\" w:eastAsia=\"\(name)\""
    }

    // MARK: - Tables

    private mutating func tableXML(_ table: DocTable) -> String {
        let width = table.columnWidths.reduce(0, +)
        var xml = "<w:tbl><w:tblPr><w:tblW w:w=\"\(Self.twips(width))\" w:type=\"dxa\"/><w:tblInd w:w=\"\(Self.twips(table.leftIndent))\" w:type=\"dxa\"/>"
        xml += "<w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:left w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"0\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
        xml += table.columnWidths.map { "<w:gridCol w:w=\"\(Self.twips($0))\"/>" }.joined() + "</w:tblGrid>"
        for row in table.rows {
            xml += "<w:tr><w:trPr><w:cantSplit/><w:trHeight w:val=\"\(Self.twips(row.height))\" w:hRule=\"atLeast\"/></w:trPr>"
            for cell in row.cells {
                let cellWidth = table.columnWidths[cell.column..<(cell.column + cell.columnSpan)].reduce(0, +)
                xml += "<w:tc><w:tcPr><w:tcW w:w=\"\(Self.twips(cellWidth))\" w:type=\"dxa\"/>"
                if cell.columnSpan > 1 { xml += "<w:gridSpan w:val=\"\(cell.columnSpan)\"/>" }
                if cell.rowSpan > 1 { xml += cell.isContinued ? "<w:vMerge/>" : "<w:vMerge w:val=\"restart\"/>" }
                let sides = [("top", cell.top), ("left", cell.left), ("bottom", cell.bottom), ("right", cell.right)]
                if sides.contains(where: { $0.1 != nil }) {
                    xml += "<w:tcBorders>" + sides.compactMap { side, color in
                        color.map { "<w:\(side) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"\($0)\"/>" }
                    }.joined() + "</w:tcBorders>"
                }
                if let fill = cell.fill { xml += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(fill)\"/>" }
                xml += "</w:tcPr>"
                xml += cell.paragraphs.isEmpty ? "<w:p><w:pPr>\(Self.tinyLine)</w:pPr></w:p>" : cell.paragraphs.map { paragraphXML($0) }.joined()
                xml += "</w:tc>"
            }
            xml += "</w:tr>"
        }
        return xml + "</w:tbl>"
    }

    // MARK: - Pictures

    private mutating func pictureXML(_ item: DocPicture, page: Int) throws -> String? {
        guard let file = try picture(page, item) else { return nil }
        pictureCount += 1
        let name = "image\(media.count + 1).\(file.fileExtension)"
        media.append((name, file.data))
        let w = Self.emu(item.rect.width), h = Self.emu(item.rect.height)
        let info = "<wp:docPr id=\"\(pictureCount)\" name=\"Picture \(pictureCount)\"/>"
        let graphic = """
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr>\
        <pic:cNvPr id="\(pictureCount)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="image\(media.count)"/>\
        <a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(w)" cy="\(h)"/></a:xfrm>\
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>
        """
        guard item.isFloating else {
            return "<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(w)\" cy=\"\(h)\"/>\(info)\(graphic)</wp:inline></w:drawing>"
        }
        return """
        <w:drawing><wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="\(pictureCount)" behindDoc="1" \
        locked="0" layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="page"><wp:posOffset>\(Self.emu(item.rect.minX))</wp:posOffset></wp:positionH>\
        <wp:positionV relativeFrom="page"><wp:posOffset>\(Self.emu(item.rect.minY))</wp:posOffset></wp:positionV><wp:extent cx="\(w)" cy="\(h)"/><wp:wrapNone/>\(info)\(graphic)</wp:anchor></w:drawing>
        """
    }

    // MARK: - Units

    private static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }
    private static func half(_ points: CGFloat) -> Int { max(2, Int((points * 2).rounded())) }
    private static func emu(_ points: CGFloat) -> Int { Int((points * 12700).rounded()) }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
