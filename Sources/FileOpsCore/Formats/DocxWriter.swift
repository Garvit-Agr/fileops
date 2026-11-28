import Foundation

/// Writes a Word .docx (WordprocessingML) from a Doc. Styles are defined here from scratch.
public enum DocxWriter {
    public static func write(_ doc: Doc, to url: URL) throws {
        let zip = ZipWriter()
        var rels: [String] = []
        var media = 0
        var lists: [Bool] = []          // one numbering instance per list (true = ordered)
        var body = ""

        func rid() -> String { "rId\(rels.count + 10)" }

        func runs(_ rs: [Run]) -> String {
            rs.map { r in
                var pr = ""
                if r.bold { pr += "<w:b/>" }
                if r.italic { pr += "<w:i/>" }
                if r.underline || r.link != nil { pr += "<w:u w:val=\"single\"/>" }
                if r.link != nil { pr += "<w:color w:val=\"0563C1\"/>" }
                if r.mono { pr += "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\" w:cs=\"Menlo\"/>" }
                if let s = r.size { pr += "<w:sz w:val=\"\(Int(s * 2))\"/>" }
                let lines = r.text.components(separatedBy: "\n")
                let t = lines.map { "<w:t xml:space=\"preserve\">\($0.xml)</w:t>" }.joined(separator: "<w:br/>")
                let run = "<w:r>\(pr.isEmpty ? "" : "<w:rPr>\(pr)</w:rPr>")\(t)</w:r>"
                if let link = r.link {
                    let id = rid()
                    rels.append("<Relationship Id=\"\(id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(link.xml)\" TargetMode=\"External\"/>")
                    return "<w:hyperlink r:id=\"\(id)\">\(run)</w:hyperlink>"
                }
                return run
            }.joined()
        }
        func para(_ style: String?, _ content: String, extra: String = "") -> String {
            let pPr = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + extra
            return "<w:p>\(pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>")\(content)</w:p>\n"
        }

        for b in doc.blocks {
            switch b {
            case .heading(let l, let r): body += para("Heading\(min(max(l, 1), 6))", runs(r))
            case .paragraph(let r): body += para(nil, runs(r))
            case .quote(let r): body += para("Quote", runs(r))
            case .code(let s): body += s.components(separatedBy: "\n").map { para("Code", runs([Run($0, mono: true)])) }.joined()
            case .list(let ordered, let items):
                lists.append(ordered)
                let num = lists.count
                for it in items { body += para("ListParagraph", runs(it), extra: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"\(num)\"/></w:numPr>") }
            case .pageBreak:
                body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>\n"
            case .table(let rows):
                let cols = rows.map(\.count).max() ?? 0
                guard cols > 0 else { continue }
                let w = 9000 / cols
                body += "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"0\" w:type=\"auto\"/><w:tblBorders>" + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"999999\"/>" }.joined() + "</w:tblBorders></w:tblPr><w:tblGrid>"
                body += String(repeating: "<w:gridCol w:w=\"\(w)\"/>", count: cols) + "</w:tblGrid>"
                for (i, row) in rows.enumerated() {
                    body += "<w:tr>"
                    for c in 0..<cols {
                        let text = c < row.count ? row[c] : ""
                        body += "<w:tc><w:tcPr><w:tcW w:w=\"\(w)\" w:type=\"dxa\"/></w:tcPr>" + para(nil, runs([Run(text, bold: i == 0)])) + "</w:tc>"
                    }
                    body += "</w:tr>"
                }
                body += "</w:tbl>\n" + para(nil, "")
            case .image(let data, let ext, var w, var h):
                media += 1
                let name = "image\(media).\(ext == "jpeg" ? "jpg" : ext)"
                zip.add("word/media/\(name)", data, store: true)
                let id = rid()
                rels.append("<Relationship Id=\"\(id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\(name)\"/>")
                let maxW = 451.0   // text width of an A4/Letter page with 1" margins
                if w > maxW { h = h * maxW / w; w = maxW }
                let cx = Int(w * 12700), cy = Int(h * 12700)
                body += para(nil, """
                <w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0"><wp:extent cx="\(cx)" cy="\(cy)"/>\
                <wp:docPr id="\(media)" name="Picture \(media)"/><a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">\
                <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">\
                <pic:nvPicPr><pic:cNvPr id="\(media)" name="\(name)"/><pic:cNvPicPr/></pic:nvPicPr>\
                <pic:blipFill><a:blip r:embed="\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
                <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>\
                </pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
                """)
            }
        }

        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">
        <w:body>
        \(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>
        </w:body></w:document>
        """

        var numbering = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>
        <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>

        """
        for (i, ordered) in lists.enumerated() {
            numbering += "<w:num w:numId=\"\(i + 1)\"><w:abstractNumId w:val=\"\(ordered ? 1 : 0)\"/><w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"1\"/></w:lvlOverride></w:num>\n"
        }
        numbering += "</w:numbering>"

        zip.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/>
        <Default Extension="jpeg" ContentType="image/jpeg"/><Default Extension="gif" ContentType="image/gif"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
        <Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>
        <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
        <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        </Types>
        """)
        zip.add("_rels/.rels", OOXML.packageRels(main: "word/document.xml"))
        zip.add("docProps/core.xml", OOXML.core(title: doc.title, author: doc.author))
        zip.add("docProps/app.xml", OOXML.app())
        zip.add("word/document.xml", document)
        zip.add("word/styles.xml", styles)
        zip.add("word/numbering.xml", numbering)
        zip.add("word/_rels/document.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>
        \(rels.joined(separator: "\n"))
        </Relationships>
        """)
        try zip.write(to: url)
    }

    static let styles: String = {
        let sizes = [1: 32, 2: 26, 3: 24, 4: 22, 5: 22, 6: 22]   // half-points
        var headings = ""
        for l in 1...6 {
            headings += """
            <w:style w:type="paragraph" w:styleId="Heading\(l)"><w:name w:val="heading \(l)"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:keepNext/><w:spacing w:before="\(l <= 2 ? 360 : 240)" w:after="120"/><w:outlineLvl w:val="\(l - 1)"/></w:pPr>\
            <w:rPr><w:b/><w:sz w:val="\(sizes[l]!)"/>\(l >= 4 ? "<w:i/>" : "")</w:rPr></w:style>

            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:lang w:val="en-US"/></w:rPr></w:rPrDefault>
        <w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
        \(headings)<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="720"/></w:pPr><w:rPr><w:i/><w:color w:val="555555"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="0"/></w:pPr><w:rPr><w:rFonts w:ascii="Menlo" w:hAnsi="Menlo"/><w:sz w:val="18"/></w:rPr></w:style>
        <w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:pPr><w:spacing w:after="60"/><w:ind w:left="720"/></w:pPr></w:style>
        <w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:tblPr><w:tblBorders>\
        <w:top w:val="single" w:sz="4" w:space="0" w:color="999999"/><w:left w:val="single" w:sz="4" w:space="0" w:color="999999"/>\
        <w:bottom w:val="single" w:sz="4" w:space="0" w:color="999999"/><w:right w:val="single" w:sz="4" w:space="0" w:color="999999"/>\
        <w:insideH w:val="single" w:sz="4" w:space="0" w:color="999999"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="999999"/>\
        </w:tblBorders><w:tblCellMar><w:left w:w="100" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>
        </w:styles>
        """
    }()
}

/// Package parts shared by DOCX/XLSX/PPTX writers.
enum OOXML {
    static func packageRels(main: String) -> String {
        let type = main.hasPrefix("word") || main.hasPrefix("xl") || main.hasPrefix("ppt")
            ? "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" : ""
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="\(type)" Target="\(main)"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
        <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        </Relationships>
        """
    }

    static func core(title: String, author: String) -> String {
        let now = ISO8601DateFormatter().string(from: Date())
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" \
        xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        <dc:title>\(title.xml)</dc:title>\(author.isEmpty ? "" : "<dc:creator>\(author.xml)</dc:creator>")
        <dcterms:created xsi:type="dcterms:W3CDTF">\(now)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(now)</dcterms:modified>
        </cp:coreProperties>
        """
    }

    static func app() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>FileOps</Application></Properties>
        """
    }
}
