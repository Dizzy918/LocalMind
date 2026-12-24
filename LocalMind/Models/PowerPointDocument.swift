//
//  PowerPointDocument.swift
//  LocalMind
//
//  A presentation as a .pptx, a zip of XML files, with real titles, points
//  and notes to go on with in PowerPoint, Keynote or Google Slides.
//

import Foundation

nonisolated enum PowerPointDocument {
    private static let head = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
    private static let spaces = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
    private static let types = "application/vnd.openxmlformats-officedocument.presentationml."
    private static let relation = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"

    static func data(for deck: Presentation) -> Data {
        var files: [(String, String)] = []
        let numbers = Array(1...max(deck.slides.count, 1))
        let slides = deck.slides.isEmpty ? [Slide(title: deck.title)] : deck.slides

        var content = #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>"#
        func part(_ path: String, _ type: String) { content += #"<Override PartName="/\#(path)" ContentType="\#(type)"/>"# }
        part("ppt/presentation.xml", types + "presentation.main+xml")
        part("ppt/slideMasters/slideMaster1.xml", types + "slideMaster+xml")
        part("ppt/notesMasters/notesMaster1.xml", types + "notesMaster+xml")
        for layout in 1...3 { part("ppt/slideLayouts/slideLayout\(layout).xml", types + "slideLayout+xml") }
        for theme in 1...2 { part("ppt/theme/theme\(theme).xml", "application/vnd.openxmlformats-officedocument.theme+xml") }
        for number in numbers {
            part("ppt/slides/slide\(number).xml", types + "slide+xml")
            part("ppt/notesSlides/notesSlide\(number).xml", types + "notesSlide+xml")
        }
        part("docProps/core.xml", "application/vnd.openxmlformats-package.core-properties+xml")
        files.append(("[Content_Types].xml", content + "</Types>"))

        files.append(("_rels/.rels", relations([
            ("officeDocument", "ppt/presentation.xml"),
            ("http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties", "docProps/core.xml")
        ])))
        let date = ISO8601DateFormatter().string(from: deck.createdAt)
        files.append(("docProps/core.xml", #"<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\#(escape(deck.title))</dc:title><dcterms:created xsi:type="dcterms:W3CDTF">\#(date)</dcterms:created></cp:coreProperties>"#))

        // The master, the notes' master, then the slides.
        let slideIDs = numbers.map { #"<p:sldId id="\#(255 + $0)" r:id="rId\#($0 + 2)"/>"# }.joined()
        files.append(("ppt/presentation.xml", "<p:presentation \(spaces)>"
            + #"<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:notesMasterIdLst><p:notesMasterId r:id="rId2"/></p:notesMasterIdLst>"#
            + "<p:sldIdLst>\(slideIDs)</p:sldIdLst>"
            + #"<p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>"#))
        files.append(("ppt/_rels/presentation.xml.rels", relations(
            [("slideMaster", "slideMasters/slideMaster1.xml"), ("notesMaster", "notesMasters/notesMaster1.xml")]
                + numbers.map { ("slide", "slides/slide\($0).xml") } + [("theme", "theme/theme1.xml")]
        )))
        for theme in 1...2 { files.append(("ppt/theme/theme\(theme).xml", self.theme(deck.look))) }

        files.append(("ppt/slideMasters/slideMaster1.xml", master(deck.look)))
        files.append(("ppt/slideMasters/_rels/slideMaster1.xml.rels", relations(
            (1...3).map { ("slideLayout", "../slideLayouts/slideLayout\($0).xml") } + [("theme", "../theme/theme1.xml")]
        )))
        for (index, layout) in [Presentation.Layout.opening, .points, .statement].enumerated() {
            files.append(("ppt/slideLayouts/slideLayout\(index + 1).xml", self.layout(layout)))
            files.append(("ppt/slideLayouts/_rels/slideLayout\(index + 1).xml.rels", relations([("slideMaster", "../slideMasters/slideMaster1.xml")])))
        }
        files.append(("ppt/notesMasters/notesMaster1.xml", notesMaster))
        files.append(("ppt/notesMasters/_rels/notesMaster1.xml.rels", relations([("theme", "../theme/theme2.xml")])))

        for (index, slide) in slides.enumerated() {
            let number = index + 1
            let layout = deck.layout(at: index)
            let layoutNumber = switch layout { case .opening: 1; case .points: 2; case .statement: 3 }
            files.append(("ppt/slides/slide\(number).xml", self.slide(slide, layout: layout)))
            files.append(("ppt/slides/_rels/slide\(number).xml.rels", relations([
                ("slideLayout", "../slideLayouts/slideLayout\(layoutNumber).xml"), ("notesSlide", "../notesSlides/notesSlide\(number).xml")
            ])))
            files.append(("ppt/notesSlides/notesSlide\(number).xml", notesSlide(slide.notes)))
            files.append(("ppt/notesSlides/_rels/notesSlide\(number).xml.rels", relations([
                ("notesMaster", "../notesMasters/notesMaster1.xml"), ("slide", "../slides/slide\(number).xml")
            ])))
        }
        return ZipWriter.archive(files.map { (name: $0.0, data: Data((head + $0.1).utf8)) })
    }

    // MARK: - Parts

    private static func relations(_ all: [(type: String, target: String)]) -> String {
        let rows = all.enumerated().map { index, one in
            let type = one.type.hasPrefix("http") ? one.type : relation + one.type
            return #"<Relationship Id="rId\#(index + 1)" Type="\#(type)" Target="\#(one.target)"/>"#
        }
        return #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"# + rows.joined() + "</Relationships>"
    }

    /// Where a box is, in points on a slide 960 by 540.
    private typealias Box = (x: Int, y: Int, width: Int, height: Int)

    private static func place(_ box: Box) -> String {
        #"<a:xfrm><a:off x="\#(box.x * 12700)" y="\#(box.y * 12700)"/><a:ext cx="\#(box.width * 12700)" cy="\#(box.height * 12700)"/></a:xfrm>"#
    }

    private static func holder(_ id: Int, _ name: String, _ kind: String, box: Box? = nil, anchor: String? = nil, body: String) -> String {
        let shape = box.map { "<p:spPr>\(place($0))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>" } ?? "<p:spPr/>"
        let sides = anchor.map { #"<a:bodyPr lIns="0" tIns="0" rIns="0" bIns="0" anchor="\#($0)"><a:normAutofit/></a:bodyPr>"# } ?? "<a:bodyPr/>"
        return #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="\#(name)"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph \#(kind)/></p:nvPr></p:nvSpPr>"#
            + shape + "<p:txBody>\(sides)<a:lstStyle/>\(body)</p:txBody></p:sp>"
    }

    private static func bar(_ id: Int, _ box: Box) -> String {
        #"<p:sp><p:nvSpPr><p:cNvPr id="\#(id)" name="Accent"/><p:cNvSpPr/><p:nvPr userDrawn="1"/></p:nvSpPr><p:spPr>"# + place(box)
            + #"<a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:solidFill><a:schemeClr val="accent1"/></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr/></a:p></p:txBody></p:sp>"#
    }

    private static func tree(_ shapes: String, background: String = "") -> String {
        "<p:cSld>\(background)<p:spTree>"
            + #"<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"#
            + shapes + "</p:spTree></p:cSld>"
    }

    private static func paragraph(_ text: String, size: Int? = nil) -> String {
        let size = size.map { #" sz="\#($0 * 100)""# } ?? ""
        return "<a:p><a:r><a:rPr\(size) dirty=\"0\"/><a:t>\(escape(text))</a:t></a:r></a:p>"
    }

    private static func slide(_ slide: Slide, layout: Presentation.Layout) -> String {
        var shapes = holder(2, "Title", layout == .opening ? #"type="ctrTitle""# : #"type="title""#,
                            body: paragraph(slide.title, size: Presentation.titleSize(for: slide.title, in: layout)))
        switch layout {
        case .opening:
            if let line = slide.points.first {
                shapes += holder(3, "Subtitle", #"type="subTitle" idx="1""#, body: paragraph(line))
            }
        case .points:
            let size = Presentation.pointSize(for: slide.points)
            shapes += holder(3, "Points", #"idx="1""#, body: slide.points.map { paragraph($0, size: size) }.joined())
        case .statement: break
        }
        return "<p:sld \(spaces)>\(tree(shapes))<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
    }

    private static func layout(_ layout: Presentation.Layout) -> String {
        let shapes: String, type: String, name: String
        switch layout {
        case .opening:
            (type, name) = ("title", "Opening")
            shapes = bar(4, (64, 170, 72, 6))
                + holder(2, "Title", #"type="ctrTitle""#, box: (64, 196, 832, 140), anchor: "t", body: paragraph("Title"))
                + holder(3, "Subtitle", #"type="subTitle" idx="1""#, box: (64, 346, 832, 90), anchor: "t", body: paragraph("Subtitle"))
                .replacingOccurrences(of: "<a:lstStyle/>", with: #"<a:lstStyle><a:lvl1pPr marL="0" indent="0"><a:buNone/><a:defRPr sz="2400"/></a:lvl1pPr></a:lstStyle>"#)
        case .points:
            (type, name) = ("obj", "Points")
            shapes = holder(2, "Title", #"type="title""#, body: paragraph("Title")) + holder(3, "Points", #"idx="1""#, body: paragraph("Point"))
        case .statement:
            (type, name) = ("titleOnly", "Statement")
            shapes = bar(4, (64, 150, 72, 6))
                + holder(2, "Title", #"type="title""#, box: (64, 176, 832, 220), anchor: "t", body: paragraph("Title"))
        }
        // The master's own bar belongs to slides with points.
        let own = layout == .points ? "" : #" showMasterSp="0""#
        return "<p:sldLayout \(spaces) type=\"\(type)\"\(own)>"
            + tree(shapes).replacingOccurrences(of: "<p:cSld>", with: "<p:cSld name=\"\(name)\">")
            + "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
    }

    private static let colours = #"bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink""#

    private static func master(_ look: Presentation.Look) -> String {
        let background = #"<p:bg><p:bgPr><a:solidFill><a:schemeClr val="bg1"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"#
        let shapes = bar(4, (0, 0, 10, 540))
            + holder(2, "Title", #"type="title""#, box: (64, 40, 832, 84), anchor: "b", body: paragraph("Title"))
            + holder(3, "Points", #"type="body" idx="1""#, box: (64, 146, 832, 354), anchor: "t", body: paragraph("Point"))
        let ink = #"<a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/>"#
        let titles = #"<p:titleStyle><a:lvl1pPr algn="l"><a:lnSpc><a:spcPct val="95000"/></a:lnSpc><a:buNone/><a:defRPr sz="3600" b="1"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mj-lt"/></a:defRPr></a:lvl1pPr></p:titleStyle>"#
        let body = #"<p:bodyStyle><a:lvl1pPr marL="342900" indent="-342900" algn="l"><a:spcBef><a:spcPct val="45000"/></a:spcBef><a:buClr><a:schemeClr val="accent1"/></a:buClr><a:buFont typeface="Arial"/><a:buChar char="•"/><a:defRPr sz="2400">\#(ink)</a:defRPr></a:lvl1pPr></p:bodyStyle>"#
        return "<p:sldMaster \(spaces)>" + tree(shapes, background: background) + "<p:clrMap \(colours)/>"
            + #"<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/><p:sldLayoutId id="2147483650" r:id="rId2"/><p:sldLayoutId id="2147483651" r:id="rId3"/></p:sldLayoutIdLst>"#
            + "<p:txStyles>\(titles)\(body)<p:otherStyle/></p:txStyles></p:sldMaster>"
    }

    private static let picture = #"<p:sp><p:nvSpPr><p:cNvPr id="2" name="Slide"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr>"#

    private static var notesMaster: String {
        "<p:notesMaster \(spaces)>" + tree(
            picture + "<p:spPr>\(place((57, 90, 426, 240)))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:sp>"
                + holder(3, "Notes", #"type="body" idx="1""#, box: (54, 346, 432, 324), body: paragraph("Notes")),
            background: #"<p:bg><p:bgPr><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"#
        ) + "<p:clrMap \(colours)/>"
            + #"<p:notesStyle><a:lvl1pPr><a:defRPr sz="1200"><a:solidFill><a:srgbClr val="000000"/></a:solidFill></a:defRPr></a:lvl1pPr></p:notesStyle></p:notesMaster>"#
    }

    private static func notesSlide(_ notes: String) -> String {
        "<p:notes \(spaces)>" + tree(picture + "<p:spPr/></p:sp>" + holder(3, "Notes", #"type="body" idx="1""#, body: paragraph(notes)))
            + "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>"
    }

    private static func theme(_ look: Presentation.Look) -> String {
        func colour(_ name: String, _ hex: String) -> String { "<a:\(name)><a:srgbClr val=\"\(hex)\"/></a:\(name)>" }
        let scheme = [
            ("dk1", look.text), ("lt1", look.background), ("dk2", look.text), ("lt2", look.background), ("accent1", look.accent),
            ("accent2", "2A9D8F"), ("accent3", "E9A23B"), ("accent4", "D1495B"), ("accent5", "3D7DCA"), ("accent6", "7A6C9D"),
            ("hlink", look.accent), ("folHlink", look.accent)
        ].map { colour($0.0, $0.1) }.joined()
        func font(_ name: String) -> String { "<a:\(name)><a:latin typeface=\"\(look.font)\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:\(name)>" }
        let fill = #"<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>"#
        let fills = String(repeating: fill, count: 3)
        let lines = String(repeating: "<a:ln w=\"6350\">\(fill)</a:ln>", count: 3)
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        return #"<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="\#(look.name)"><a:themeElements>"#
            + "<a:clrScheme name=\"\(look.name)\">\(scheme)</a:clrScheme>"
            + "<a:fontScheme name=\"\(look.name)\">\(font("majorFont"))\(font("minorFont"))</a:fontScheme>"
            + "<a:fmtScheme name=\"\(look.name)\"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst>"
            + "<a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>"
    }

    /// XML's own characters, and without those it can't hold at all.
    private static func escape(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
