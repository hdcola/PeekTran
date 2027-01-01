import Foundation
import Testing
@testable import PeekTranCore

// The bilingual Word file: every translated paragraph is followed by a copy of itself that holds the
// translation. The samples in `Fixtures/Docx/` were made by python-docx, textutil and pandoc
// (`Scripts/make_docx_fixtures.sh`); the hand-built ones only cover what those tools do not write.

private final class Prefixing: TextTranslator, @unchecked Sendable {
    func translate(_ request: TranslationRequest) async throws -> String { "译" + request.text }
}

private struct Provider: TextTranslatorProvider {
    let translator: TextTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

private let mark = "译"

private enum Word {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Docx")
    static let realSamples = ["python-docx-contract.docx", "textutil-report.docx", "pandoc-paper.docx"]

    static func fixture(_ name: String) -> URL { fixtures.appendingPathComponent(name) }

    static func translations(_ package: DocxPackage) -> [Int: String] {
        Dictionary(uniqueKeysWithValues: package.segments.enumerated().map { ($0.offset, mark + $0.element.body) })
    }

    static func bilingual(_ source: URL) throws -> (package: DocxPackage, output: URL) {
        let package = try DocxPackage.open(source)
        let output = DocxFixture.tempDirectory().appendingPathComponent("out.docx")
        try package.render(translations: translations(package), bilingual: true).write(to: output)
        return (package, output)
    }

    static func part(_ name: String, of docx: URL) throws -> XMLDocument {
        try XMLDocument(data: ZipArchive(url: docx).read(name), options: [])
    }

    static func elements(_ root: XMLElement?, _ name: String) -> [XMLElement] {
        var found: [XMLElement] = []
        func walk(_ element: XMLElement) {
            if element.localName == name { found.append(element) }
            for case let child as XMLElement in element.children ?? [] { walk(child) }
        }
        if let root { walk(root) }
        return found
    }

    static func elements(_ document: XMLDocument, _ name: String) -> [XMLElement] { elements(document.rootElement(), name) }

    static func xml(_ element: XMLElement) -> String { element.xmlString(options: [.nodeCompactEmptyElement]) }

    static func text(_ paragraph: XMLElement) -> String { elements(paragraph, "t").map { $0.stringValue ?? "" }.joined() }

    static func paragraphTexts(_ document: XMLDocument) -> [String] { elements(document, "p").map(text) }

    static func textutil(_ docx: URL) throws -> String? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") else { return nil }
        let out = DocxFixture.tempDirectory().appendingPathComponent("o.txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "txt", "-output", out.path, docx.path]
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { return "" }
        return try String(contentsOf: out, encoding: .utf8)
    }

    static func partNames(_ docx: URL) throws -> [String] {
        let types = try part("[Content_Types].xml", of: docx)
        return elements(types, "Override").compactMap { $0.attribute(forName: "PartName")?.stringValue }
            .map { String($0.dropFirst()) }
            .filter { name in name.hasPrefix("word/") && ["document", "header", "footer", "footnotes", "endnotes"].contains { name.contains($0) } }
    }

    static func count(_ name: String, in docx: URL) throws -> Int {
        try partNames(docx).reduce(0) { $0 + elements(try part($1, of: docx), name).count }
    }
}

struct DocxBilingualTests {
    @Test func realFilesFromPythonDocxTextutilAndPandocAreOpened() throws {
        for name in Word.realSamples {
            let package = try DocxPackage.open(Word.fixture(name))
            #expect(!package.segments.isEmpty, "\(name) has text")
        }
    }

    @Test func everyTranslatedParagraphOfARealFileIsFollowedByItsTranslation() throws {
        for name in Word.realSamples {
            let source = Word.fixture(name)
            let (package, output) = try Word.bilingual(source)
            let original = try Word.paragraphTexts(Word.part("word/document.xml", of: source))
            let result = try Word.paragraphTexts(Word.part("word/document.xml", of: output))
            // (textutil writes typed list labels, "1\t…": a copy keeps the label in front of the translation.)
            // Each original paragraph is still there, in order, and a paragraph with text is followed by its copy.
            let bodies = package.segments.map { $0.body.replacing(#/\[([^\]]*)\]\(link-\d+\)/#) { String($0.output.1) } }
            var cursor = 0
            for text in original {
                guard cursor < result.count else { Issue.record("\(name): output ends early"); break }
                #expect(result[cursor] == text, "\(name): original paragraph kept: \(result[cursor]) vs \(text)")
                cursor += 1
                if !text.isEmpty, bodies.contains(where: { text.contains($0) }) {
                    #expect(cursor < result.count && result[cursor].contains(mark), "\(name): copy follows '\(text)': \(result[cursor...].prefix(2))")
                    cursor += 1
                }
            }
            #expect(cursor == result.count, "\(name): no paragraph that was not asked for")
        }
    }

    @Test func theSystemReaderOpensRealBilingualFilesAndShowsBothTexts() throws {
        for name in Word.realSamples {
            let (_, output) = try Word.bilingual(Word.fixture(name))
            guard let text = try Word.textutil(output) else { return }
            #expect(!text.isEmpty, "\(name) opens in textutil")
            let firstOriginal = try Word.paragraphTexts(Word.part("word/document.xml", of: Word.fixture(name))).first { !$0.isEmpty }!
            let original = text.range(of: firstOriginal)
            let translated = text.range(of: mark + firstOriginal)
            #expect(original != nil && translated != nil && original!.lowerBound < translated!.lowerBound)
        }
    }

    /// A second real reader, when pandoc is installed (skipped otherwise; CI has only textutil).
    @Test func pandocReadsTheBilingualFilesToo() throws {
        guard let pandoc = ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"].first(where: FileManager.default.isExecutableFile) else { return }
        for name in Word.realSamples {
            let (_, output) = try Word.bilingual(Word.fixture(name))
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: pandoc)
            process.arguments = ["-f", "docx", "-t", "plain", output.path]
            process.standardOutput = pipe
            try process.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            #expect(process.terminationStatus == 0, "\(name) opens in pandoc")
            #expect(text.contains(mark), "\(name) has translations")
        }
    }

    @Test func thingsThatExistOnceInAFileAreNotCopied() throws {
        for name in Word.realSamples {
            let source = Word.fixture(name)
            let (_, output) = try Word.bilingual(source)
            for element in ["bookmarkStart", "bookmarkEnd", "footnoteReference", "sectPr", "drawing"] {
                let before = try Word.count(element, in: source)
                let after = try Word.count(element, in: output)
                #expect(after == before, "\(name): \(element) \(before) → \(after)")
            }
            // No two bookmarks share an id; no paragraph id repeats.
            let document = try Word.part("word/document.xml", of: output)
            let ids = Word.elements(document, "bookmarkStart").compactMap { $0.attribute(forName: "w:id")?.stringValue }
            #expect(Set(ids).count == ids.count)
            let paraIDs = Word.elements(document, "p").compactMap { $0.attributes?.first { $0.localName == "paraId" }?.stringValue }
            #expect(Set(paraIDs).count == paraIDs.count)
        }
    }

    @Test func numberedListsAreNotNumberedTwice() throws {
        func listItems(_ document: XMLDocument) -> Int {
            Word.elements(document, "numId").filter { $0.attribute(forName: "w:val")?.stringValue != "0" }.count
        }
        // pandoc: numbering written in the paragraphs.
        let source = Word.fixture("pandoc-paper.docx")
        let (_, output) = try Word.bilingual(source)
        let original = try listItems(Word.part("word/document.xml", of: source))
        #expect(original == 2)
        #expect(try listItems(Word.part("word/document.xml", of: output)) == original)
        // python-docx: numbering comes from the paragraph styles; the copies switch it off.
        let contract = try Word.bilingual(Word.fixture("python-docx-contract.docx")).output
        let paragraphs = Word.elements(try Word.part("word/document.xml", of: contract), "p")
        let lists = paragraphs.filter { Word.xml($0).contains("ListNumber") || Word.xml($0).contains("ListBullet") }
        #expect(lists.count == 10)
        for (index, paragraph) in lists.enumerated() {
            #expect(Word.xml(paragraph).contains("<w:numId w:val=\"0\"/>") == (index % 2 == 1), "every second one is a copy")
        }
    }

    @Test func aSectionBreakStaysAfterTheLastParagraphOfItsSection() throws {
        let (_, output) = try Word.bilingual(Word.fixture("python-docx-contract.docx"))
        let paragraphs = Word.elements(try Word.part("word/document.xml", of: output), "p")
        // python-docx ends a section with an empty paragraph that holds the break: it stays after the text and its copy.
        let index = try #require(paragraphs.firstIndex { !Word.elements($0, "sectPr").isEmpty })
        #expect(Word.text(paragraphs[index - 2]) == "The end of the first section.")
        #expect(Word.text(paragraphs[index - 1]) == mark + "The end of the first section.")
        #expect(Word.text(paragraphs[index + 1]) == "A second section starts with this sentence.")
    }

    @Test func headersFootersTablesAndFootnotesGetTheirCopiesInPlace() throws {
        let contract = try Word.bilingual(Word.fixture("python-docx-contract.docx")).output
        let header = try Word.paragraphTexts(Word.part("word/header1.xml", of: contract)).filter { !$0.isEmpty }
        #expect(header == ["Confidential draft", mark + "Confidential draft"])
        let footer = try Word.paragraphTexts(Word.part("word/footer1.xml", of: contract)).filter { !$0.isEmpty }
        #expect(footer == ["Prepared for internal review", mark + "Prepared for internal review"])
        // Table: the original above the translation, inside the same cell.
        let cells = Word.elements(try Word.part("word/document.xml", of: contract), "tc").map { cell in
            Word.elements(cell, "p").map(Word.text)
        }
        #expect(cells.contains(["Widget", mark + "Widget"]) && cells.contains(["A small mechanical device.", mark + "A small mechanical device."]))
        let paper = try Word.bilingual(Word.fixture("pandoc-paper.docx")).output
        let notes = try Word.paragraphTexts(Word.part("word/footnotes.xml", of: paper)).filter { !$0.isEmpty }
        #expect(notes.map { $0.trimmingCharacters(in: .whitespaces) }.contains("A footnote that explains the claim.") && notes.contains { $0.hasSuffix(mark + "A footnote that explains the claim.") || $0.hasPrefix(mark + " A footnote") || $0.contains(mark + "A footnote that explains the claim.") })
    }

    @Test func theTranslationOnlyFileOfARealSampleIsStillJustTheTranslation() throws {
        let source = Word.fixture("python-docx-contract.docx")
        let package = try DocxPackage.open(source)
        let output = DocxFixture.tempDirectory().appendingPathComponent("t.docx")
        try package.render(translations: Word.translations(package)).write(to: output)
        let count = try Word.elements(Word.part("word/document.xml", of: output), "p").count
        #expect(count == Word.elements(try Word.part("word/document.xml", of: source), "p").count)
        #expect(try Word.textutil(output)?.contains(mark + "Service Agreement") != false)
    }

    // MARK: - Hand-built cases (what the tools above do not write)

    private func render(_ body: String, translations: [Int: String]? = nil) throws -> (paragraphs: [XMLElement], xml: String) {
        var entries = DocxFixture.entries().filter { $0.0 != "word/document.xml" }
        entries.append(("word/document.xml", Data(DocxFixture.part(body).utf8)))
        let url = try DocxFixture.makeDocx(entries: entries)
        let package = try DocxPackage.open(url)
        let out = DocxFixture.tempDirectory().appendingPathComponent("b.docx")
        try package.render(translations: translations ?? Word.translations(package), bilingual: true).write(to: out)
        let document = try Word.part("word/document.xml", of: out)
        return (Word.elements(document, "p"), document.xmlString)
    }

    @Test func aParagraphWithoutTranslationOrWithTheSameTextIsNotRepeated() throws {
        let body = "<w:p><w:r><w:t>Hello there</w:t></w:r></w:p><w:p><w:r><w:t>Unchanged name</w:t></w:r></w:p><w:p><w:r><w:t>12345</w:t></w:r></w:p>"
        let result = try render(body, translations: [0: "你好", 1: "Unchanged name"])
        #expect(result.paragraphs.map(Word.text) == ["Hello there", "你好", "Unchanged name", "12345"])
        let missing = try render(body, translations: [:])
        #expect(missing.paragraphs.count == 3)
    }

    @Test func listNumberingBookmarksNotesPageBreaksAndFieldsAreHandledInTheCopy() throws {
        let body = """
        <w:p w14:paraId="0A0B0C0D" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"><w:pPr><w:pStyle w:val="ListParagraph"/><w:pageBreakBefore/><w:numPr><w:ilvl w:val="0"/><w:numId w:val="3"/></w:numPr><w:jc w:val="left"/></w:pPr>\
        <w:bookmarkStart w:id="5" w:name="clause"/><w:r><w:t>First clause</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r><w:r><w:br w:type="page"/></w:r><w:r><w:br/></w:r>\
        <w:commentRangeStart w:id="9"/><w:r><w:commentReference w:id="9"/></w:r><w:bookmarkEnd w:id="5"/></w:p>\
        <w:p><w:r><w:t xml:space="preserve">Half </w:t></w:r><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText>REF x</w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>result</w:t></w:r></w:p>\
        <w:p><w:r><w:t>Other half</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>\
        <w:p><w:r><w:t xml:space="preserve">Page </w:t></w:r><w:fldSimple w:instr="PAGE"><w:r><w:t>1</w:t></w:r></w:fldSimple><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText>NUMPAGES</w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>2</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
        """
        let result = try render(body)
        let copy = result.paragraphs[1]
        let xml = Word.xml(copy)
        #expect(Word.text(copy) == mark + "First clause")
        #expect(!xml.contains("bookmark") && !xml.contains("footnoteReference") && !xml.contains("commentRange") && !xml.contains("commentReference"))
        #expect(!xml.contains("pageBreakBefore") && !xml.contains("w:type=\"page\"") && !xml.contains("paraId"))
        #expect(xml.contains("<w:br/>") && xml.contains("w:pStyle") && xml.contains("w:jc"))
        // Numbering is cancelled in the copy, in the schema's place (after pStyle, before jc).
        #expect(xml.contains("<w:numId w:val=\"0\"/>") && !xml.contains("w:val=\"3\""))
        let style = try #require(xml.range(of: "w:pStyle")), numbering = try #require(xml.range(of: "<w:numPr>")), alignment = try #require(xml.range(of: "<w:jc"))
        #expect(style.lowerBound < numbering.lowerBound && numbering.lowerBound < alignment.lowerBound)
        // The original keeps all of it.
        let original = Word.xml(result.paragraphs[0])
        #expect(original.contains("bookmarkStart") && original.contains("footnoteReference") && original.contains("w:val=\"3\"") && original.contains("pageBreakBefore"))
        // A field cut by the paragraph's end loses its field characters in the copy, a whole one keeps them.
        let halves = result.paragraphs.filter { Word.text($0).hasPrefix(mark + "Half") || Word.text($0).hasPrefix(mark + "Other") }
        #expect(halves.count == 2 && halves.allSatisfy { !Word.xml($0).contains("fldChar") && !Word.xml($0).contains("instrText") })
        let page = try #require(result.paragraphs.last { Word.text($0).hasPrefix(mark + "Page") })
        #expect(Word.xml(page).contains("fldSimple") && Word.xml(page).components(separatedBy: "<w:fldChar ").count == 4)
    }

    @Test func aParagraphThatEndsASectionHandsTheBreakToItsCopy() throws {
        let body = "<w:p><w:pPr><w:pStyle w:val=\"BodyText\"/><w:sectPr><w:pgSz w:w=\"100\"/></w:sectPr></w:pPr><w:r><w:t>Last line of the section</w:t></w:r></w:p><w:p><w:r><w:t>First line of the next</w:t></w:r></w:p>"
        let result = try render(body)
        #expect(result.paragraphs.map(Word.text) == ["Last line of the section", mark + "Last line of the section", "First line of the next", mark + "First line of the next"])
        #expect(!Word.xml(result.paragraphs[0]).contains("sectPr") && Word.xml(result.paragraphs[1]).contains("sectPr"))
        #expect(result.xml.components(separatedBy: "<w:sectPr").count == 2)
    }

    @Test func aParagraphWithPicturesRevisionsAndContentControlsIsCopiedWithoutThem() throws {
        let body = """
        <w:p><w:r><w:t>Caption text</w:t></w:r><w:r><w:drawing><wp:inline xmlns:wp="x"><wp:docPr id="1" name="Picture 1"/></wp:inline></w:drawing></w:r>\
        <w:ins w:id="7" w:author="A"><w:r><w:t xml:space="preserve"> inserted</w:t></w:r></w:ins><w:del w:id="8" w:author="A"><w:r><w:delText>gone</w:delText></w:r></w:del>\
        <w:sdt><w:sdtPr><w:id w:val="42"/></w:sdtPr><w:sdtContent><w:r><w:t xml:space="preserve"> in a control</w:t></w:r></w:sdtContent></w:sdt></w:p>
        """
        let result = try render(body)
        let copy = result.paragraphs[1]
        let xml = Word.xml(copy)
        #expect(!xml.contains("drawing") && !xml.contains("docPr") && !xml.contains("w:ins") && !xml.contains("w:del") && !xml.contains("sdt"))
        #expect(Word.text(copy).contains("inserted") && Word.text(copy).contains("in a control") && !Word.text(copy).contains("gone"))
        #expect(Word.xml(result.paragraphs[0]).contains("drawing") && Word.xml(result.paragraphs[0]).contains("w:sdt"))
    }

    @Test func linesOfATableOfContentsAreNotRepeated() throws {
        let body = """
        <w:p><w:pPr><w:pStyle w:val="TOC1"/></w:pPr><w:hyperlink w:anchor="_Toc1"><w:r><w:t>Introduction</w:t></w:r></w:hyperlink></w:p>\
        <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText> TOC \\o "1-3" </w:instrText></w:r><w:r><w:t>Methods chapter</w:t></w:r></w:p>\
        <w:p><w:r><w:t>Body text of the file</w:t></w:r></w:p>
        """
        let result = try render(body)
        #expect(result.paragraphs.map(Word.text) == ["Introduction", "Methods chapter", "Body text of the file", mark + "Body text of the file"])
    }

    @Test func aLinkIsKeptInTheCopyAndTheOriginalHyperlinkIsUntouched() throws {
        let body = "<w:p><w:r><w:t xml:space=\"preserve\">See </w:t></w:r><w:hyperlink r:id=\"rId5\"><w:r><w:t>the project page</w:t></w:r></w:hyperlink><w:r><w:t xml:space=\"preserve\"> for details.</w:t></w:r></w:p>"
        let result = try render(body, translations: [0: "参见[项目页面](link-1)了解详情。"])
        #expect(result.paragraphs.map(Word.text) == ["See the project page for details.", "参见项目页面了解详情。"])
        #expect(result.paragraphs.allSatisfy { Word.xml($0).contains("r:id=\"rId5\"") })
    }

    @Test func textBoxParagraphsAreCopiedInsideTheirBoxAndTheHostIsCopiedWithoutTheBox() throws {
        let body = """
        <w:p><w:r><w:t>Host paragraph</w:t></w:r><w:r><w:pict><v:shape xmlns:v="urn:v"><v:textbox><w:txbxContent><w:p><w:r><w:t>Inside the box</w:t></w:r></w:p></w:txbxContent></v:textbox></v:shape></w:pict></w:r></w:p>
        """
        let result = try render(body)
        #expect(result.xml.components(separatedBy: "<w:txbxContent>").count == 2)   // one box
        #expect(result.xml.components(separatedBy: "<w:pict>").count == 2)          // the host's picture is not repeated
        let box = Word.elements(result.paragraphs[0], "txbxContent").first
        #expect(Word.elements(box, "p").map(Word.text) == ["Inside the box", mark + "Inside the box"])
        #expect(result.paragraphs.map(Word.text).contains(mark + "Host paragraph"))
    }
}

@MainActor
struct DocxBilingualJobTests {
    private func languages() -> LanguagePreferences { LanguagePreferences(defaults: makeTestDefaults()) }

    @Test func bothWordFilesAreSavedFromOneTranslationAndTheOriginalIsUntouched() async throws {
        let dir = DocxFixture.tempDirectory()
        let source = dir.appendingPathComponent("合同.docx")
        try FileManager.default.copyItem(at: Word.fixture("python-docx-contract.docx"), to: source)
        let before = try Data(contentsOf: source)
        let job = try DocumentTranslationJob(
            sourceURL: source, provider: Provider(translator: Prefixing()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: DocxFixture.tempDirectory(), retryDelay: 0)
        #expect(job.supports(.bilingual))
        job.start()
        for _ in 0..<500 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(job.phase == .translated(failed: 0))
        let bilingual = try job.save(.bilingual)
        let plain = try job.save(.translation)
        #expect(bilingual.lastPathComponent.hasSuffix(".bilingual.docx") || bilingual.lastPathComponent.hasSuffix(".对照.docx"))
        #expect(plain.pathExtension == "docx" && plain != bilingual)
        #expect(try Data(contentsOf: source) == before)
        // Saving again does not overwrite and does not translate again.
        let second = try job.save(.bilingual)
        #expect(second != bilingual && FileManager.default.fileExists(atPath: bilingual.path))
        let bilingualTexts = try Word.paragraphTexts(Word.part("word/document.xml", of: bilingual))
        let plainTexts = try Word.paragraphTexts(Word.part("word/document.xml", of: plain))
        #expect(bilingualTexts.count > plainTexts.count)
        #expect(bilingualTexts.contains("Service Agreement") && bilingualTexts.contains(mark + "Service Agreement"))
        #expect(!plainTexts.contains("Service Agreement") && plainTexts.contains(mark + "Service Agreement"))
        #expect(try Word.textutil(bilingual)?.contains(mark + "Service Agreement") != false)
    }
}
