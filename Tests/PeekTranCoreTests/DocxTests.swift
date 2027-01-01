import Foundation
import Testing
@testable import PeekTranCore

// MARK: - Fixtures

enum DocxFixture {
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/>\
    <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
    <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>\
    <Override PartName="/word/footnotes.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"/>\
    <Override PartName="/word/comments.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"/></Types>
    """

    static func part(_ body: String, root: String = "document") -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:\(root) xmlns:w="\(w)" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>\(body)</w:body></w:\(root)>
        """
    }

    static let body = """
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:rPr><w:b/></w:rPr><w:t>Service Agreement</w:t></w:r></w:p>\
    <w:p><w:r><w:t xml:space="preserve">The </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>Supplier</w:t></w:r><w:r><w:t xml:space="preserve"> shall deliver the goods.</w:t></w:r></w:p>\
    <w:p><w:r><w:t xml:space="preserve">See </w:t></w:r><w:hyperlink r:id="rId5"><w:r><w:t>the project page</w:t></w:r></w:hyperlink><w:r><w:t xml:space="preserve"> for details.</w:t></w:r></w:p>\
    <w:p><w:r><w:t>Name</w:t></w:r><w:r><w:tab/></w:r><w:r><w:t>Value</w:t></w:r></w:p>\
    <w:tbl><w:tr><w:tc><w:p><w:r><w:t>done</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>A</w:t></w:r></w:p></w:tc></w:tr></w:tbl>\
    <w:p><w:r><w:t>Line one</w:t><w:br/><w:t>Line two</w:t></w:r></w:p>\
    <w:p><w:r><w:drawing><wp:inline xmlns:wp="x"/></w:drawing></w:r></w:p>\
    <w:p><w:del w:id="1"><w:r><w:delText>Removed text</w:delText></w:r></w:del><w:r><w:t>Kept text</w:t></w:r></w:p>\
    <w:sectPr/>
    """

    static func entries() -> [(String, Data)] {
        [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("word/document.xml", Data(part(body).utf8)),
            ("word/header1.xml", Data(part("<w:p><w:r><w:t>Confidential</w:t></w:r></w:p>", root: "hdr").utf8)),
            ("word/footnotes.xml", Data(part("<w:p><w:r><w:t>Footnote text here</w:t></w:r></w:p>", root: "footnotes").utf8)),
            ("word/comments.xml", Data(part("<w:p><w:r><w:t>A reviewer comment</w:t></w:r></w:p>", root: "comments").utf8)),
            ("word/media/image1.png", Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3])),
        ]
    }

    static func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-docx-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A real archive made with the system `zip`.
    static func makeDocx(entries: [(String, Data)] = entries(), in dir: URL = tempDirectory(), name: String = "doc.docx") throws -> URL {
        let content = dir.appendingPathComponent("content-" + UUID().uuidString)
        for (entry, data) in entries {
            let file = content.appendingPathComponent(entry)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        let url = dir.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-X", "-q", url.path] + entries.map(\.0)
        process.currentDirectoryURL = content
        try process.run()
        process.waitUntilExit()
        return url
    }

    typealias RawEntry = (name: String, data: Data, declaredSize: Int?, mode: UInt32)

    /// A hand-built archive, for names and sizes `zip` would not write.
    static func rawZip(_ entries: [RawEntry], host: UInt16 = 3, flags: UInt16 = 0) -> Data {
        func crc(_ data: Data) -> UInt32 {
            var c: UInt32 = 0xFFFF_FFFF
            for byte in data {
                c ^= UInt32(byte)
                for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
            }
            return ~c
        }
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var out = Data(), central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let offset = UInt32(out.count)
            let size = UInt32(entry.declaredSize ?? entry.data.count)
            out += le(UInt32(0x04034b50)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0))
            out += le(crc(entry.data)) + le(UInt32(entry.data.count)) + le(size) + le(UInt16(name.count)) + le(UInt16(0)) + name + entry.data
            central += le(UInt32(0x02014b50)) + le(UInt16(host << 8 | 0x1E)) + le(UInt16(20)) + le(flags) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0))
            central += le(crc(entry.data)) + le(UInt32(entry.data.count)) + le(size) + le(UInt16(name.count)) + le(UInt16(0)) + le(UInt16(0))
            central += le(UInt16(0)) + le(UInt16(0)) + le(entry.mode << 16) + le(offset) + name
        }
        let start = UInt32(out.count)
        out += central
        out += le(UInt32(0x06054b50)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(entries.count)) + le(UInt16(entries.count))
        out += le(UInt32(central.count)) + le(start) + le(UInt16(0))
        return out
    }

    static func raw(_ entries: [(String, Data)]) -> [RawEntry] {
        entries.map { (name: $0.0, data: $0.1, declaredSize: nil, mode: UInt32(0o100644)) }
    }

    static func documentXML(of docx: URL) throws -> String {
        try String(decoding: ZipArchive(url: docx).read("word/document.xml"), as: UTF8.self)
    }
}

private final class Prefixing: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var calls: [String] { lock.withLock { stored } }
    func translate(_ request: TranslationRequest) async throws -> String {
        lock.withLock { stored.append(request.text) }
        return "译" + request.text
    }
}

private struct Provider: TextTranslatorProvider {
    let translator: TextTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

// MARK: - Tests

struct DocxPackageTests {
    @Test func unitsAreCutAtLinksTabsBreaksAndPicturesAndHeadersAndNotesAreRead() throws {
        let package = try DocxPackage.open(DocxFixture.makeDocx())
        #expect(package.segments.map(\.body) == [
            "Service Agreement", "The Supplier shall deliver the goods.", "See [the project page](link-1) for details.",
            "Name", "Value", "done", "Line one", "Line two", "Kept text",
            "Confidential", "Footnote text here",
        ])
        // The comment and the tracked deletion are not translated; a lone letter has no segment.
        #expect(!package.segments.map(\.body).contains("A reviewer comment"))
        #expect(!package.segments.map(\.body).contains("Removed text"))
    }

    @Test func translatedTextGoesIntoTheFirstRunAndEverythingElseStays() throws {
        let source = try DocxFixture.makeDocx()
        let package = try DocxPackage.open(source)
        var translations: [Int: String] = [:]
        for (index, segment) in package.segments.enumerated() { translations[index] = "译" + segment.body }
        let data = try package.render(translations: translations)
        let out = DocxFixture.tempDirectory().appendingPathComponent("out.docx")
        try data.write(to: out)

        let xml = try DocxFixture.documentXML(of: out)
        #expect(xml.contains("译The Supplier shall deliver the goods."))
        #expect(!xml.contains(">Supplier<"))                       // the other runs of the unit are emptied
        #expect(xml.contains("<w:b/>"))                            // run formatting of the first run stays
        #expect(xml.contains("w:pStyle"))                          // paragraph styles stay
        #expect(xml.contains("r:id=\"rId5\"") && xml.contains("译See ") && xml.contains("<w:t>the project page</w:t>") && xml.contains("> for details.<"))
        #expect(xml.contains("<w:tab/>") && xml.contains("<w:br/>") && xml.contains("<w:drawing>"))
        #expect(xml.contains("Removed text"))                      // tracked deletion untouched
        #expect(xml.contains("<w:t>A</w:t>"))                       // a single letter is not translated
        #expect(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"))

        // The other entries are still there, byte for byte.
        let original = try ZipArchive(url: source), result = try ZipArchive(url: out)
        #expect(result.entries.map(\.name).sorted() == original.entries.map(\.name).sorted())
        #expect(try result.read("word/media/image1.png") == original.read("word/media/image1.png"))
        #expect(try result.read("word/comments.xml") == original.read("word/comments.xml"))
        #expect(try result.read("[Content_Types].xml") == original.read("[Content_Types].xml"))
        #expect(String(decoding: try result.read("word/header1.xml"), as: UTF8.self).contains("译Confidential"))

        // And it is a valid archive that opens again with the same units.
        let reopened = try DocxPackage.open(out)
        #expect(reopened.segments.count == package.segments.count)
        #expect(reopened.segments.first?.body == "译Service Agreement")
    }

    private func linkSentence(_ translation: String) throws -> String {
        let body = "<w:p><w:r><w:t xml:space=\"preserve\">See </w:t></w:r><w:hyperlink r:id=\"rId5\"><w:r><w:rPr><w:rStyle w:val=\"Hyperlink\"/></w:rPr><w:t>the project page</w:t></w:r></w:hyperlink><w:r><w:t xml:space=\"preserve\"> for details.</w:t></w:r></w:p>"
        let source = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)), ("word/document.xml", Data(DocxFixture.part(body).utf8)),
        ])
        let package = try DocxPackage.open(source)
        #expect(package.segments.map(\.body) == ["See [the project page](link-1) for details."])
        let out = DocxFixture.tempDirectory().appendingPathComponent("l.docx")
        try package.render(translations: [0: translation]).write(to: out)
        return try DocxFixture.documentXML(of: out)
    }

    @Test func aTranslatedSentenceWithALinkPutsEachPartBackWhereItBelongs() throws {
        let xml = try linkSentence("详情请见[项目页面](link-1)。")
        #expect(xml.contains("<w:t>详情请见</w:t>") || xml.contains("详情请见"))
        #expect(xml.contains("<w:hyperlink r:id=\"rId5\"><w:r><w:rPr><w:rStyle w:val=\"Hyperlink\"/></w:rPr><w:t>项目页面</w:t></w:r></w:hyperlink>"))
        #expect(xml.contains(">。<"))
        // The text in front of the link and behind it each have their own run.
        #expect(!xml.contains("项目页面。"))
    }

    @Test func aBackendThatDropsTheLinkStillGivesAReadableSentence() throws {
        let xml = try linkSentence("详情请见项目页面。")
        #expect(xml.contains("详情请见项目页面。"))
        #expect(xml.contains("<w:hyperlink r:id=\"rId5\">"))
    }

    @Test func notTranslatingKeepsTheTextOfEveryUnit() throws {
        let source = try DocxFixture.makeDocx()
        let package = try DocxPackage.open(source)
        let same = Dictionary(uniqueKeysWithValues: package.segments.enumerated().map { ($0.offset, $0.element.body) })
        let out = DocxFixture.tempDirectory().appendingPathComponent("same.docx")
        try package.render(translations: same).write(to: out)
        #expect(try DocxPackage.open(out).segments == package.segments)
        // Nothing translated at all: the file is the original.
        #expect(try package.render(translations: [:]) == Data(contentsOf: source))
    }

    @Test func spacesAndXMLSpecialCharactersSurvive() throws {
        let body = "<w:p><w:r><w:t xml:space=\"preserve\"> Fish &amp; chips </w:t></w:r></w:p>"
        let source = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)), ("word/document.xml", Data(DocxFixture.part(body).utf8)),
        ])
        let package = try DocxPackage.open(source)
        #expect(package.segments.map(\.body) == ["Fish & chips"])
        let out = DocxFixture.tempDirectory().appendingPathComponent("o.docx")
        try package.render(translations: [0: "炸鱼 <&> 薯条\u{0}"]).write(to: out)
        let xml = try DocxFixture.documentXML(of: out)
        #expect(xml.contains("xml:space=\"preserve\"") && xml.contains("&lt;&amp;&gt;"))
        #expect(try DocxPackage.open(out).segments.map(\.body) == ["炸鱼 <&> 薯条"])
    }

    // MARK: Untrusted input

    @Test func pathTraversalAbsoluteNamesAndLinksAreRefused() throws {
        let dir = DocxFixture.tempDirectory()
        let base = DocxFixture.raw(DocxFixture.entries())
        for bad in ["../evil.xml", "word/../../evil.xml", "/etc/passwd", "word\\..\\evil.xml", "a//b.xml"] {
            let url = dir.appendingPathComponent("bad.docx")
            try DocxFixture.rawZip(base + [(name: bad, data: Data("x".utf8), declaredSize: nil, mode: 0o100644)]).write(to: url)
            #expect(throws: DocumentError.unsafeDocument, "\(bad)") { _ = try DocxPackage.open(url) }
        }
        let link = dir.appendingPathComponent("link.docx")
        try DocxFixture.rawZip(base + [(name: "word/link", data: Data("/etc/passwd".utf8), declaredSize: nil, mode: 0o120777)]).write(to: link)
        #expect(throws: DocumentError.unsafeDocument) { _ = try DocxPackage.open(link) }
    }

    @Test func aBombIsRefusedWithoutBeingUnpacked() throws {
        let dir = DocxFixture.tempDirectory()
        // Declares more than the limit in total.
        let lying = dir.appendingPathComponent("declared.docx")
        let base = DocxFixture.raw(DocxFixture.entries())
        try DocxFixture.rawZip(base + [(name: "word/big.bin", data: Data("x".utf8), declaredSize: 600 * 1024 * 1024, mode: 0o100644)]).write(to: lying)
        #expect(throws: DocumentError.unsafeDocument) { _ = try DocxPackage.open(lying) }

        // A real part that unpacks to more than a part may be (spaces compress to almost nothing).
        let huge = Data(repeating: 0x20, count: 40 * 1024 * 1024)
        let bomb = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)),
            ("word/document.xml", Data(DocxFixture.part("<w:p/>").utf8) + huge),
        ], in: dir, name: "bomb.docx")
        #expect((try bomb.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 1024 * 1024)
        #expect(throws: DocumentError.notAWordFile) { _ = try DocxPackage.open(bomb) }

        // Too many entries.
        let many = dir.appendingPathComponent("many.docx")
        let files = (0..<(ZipArchive.maximumEntries + 5)).map { (name: "word/f\($0).bin", data: Data(), declaredSize: Int?.none, mode: UInt32(0o100644)) }
        try DocxFixture.rawZip(files).write(to: many)
        #expect(throws: DocumentError.unsafeDocument) { _ = try DocxPackage.open(many) }
    }

    @Test func aDocumentTypeDeclarationIsRefused() throws {
        let xml = "<?xml version=\"1.0\"?><!DOCTYPE d [<!ENTITY x \"boom\">]><w:document xmlns:w=\"\(DocxFixture.w)\"><w:body><w:p><w:r><w:t>&x;</w:t></w:r></w:p></w:body></w:document>"
        let url = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)), ("word/document.xml", Data(xml.utf8)),
        ])
        #expect(throws: DocumentError.unsafeDocument) { _ = try DocxPackage.open(url) }
    }

    @Test func notAWordFileIsUnreadable() throws {
        let dir = DocxFixture.tempDirectory()
        let junk = dir.appendingPathComponent("junk.docx")
        try Data("this is not a zip".utf8).write(to: junk)
        #expect(throws: DocumentError.notAWordFile) { _ = try DocxPackage.open(junk) }
        let noWord = try DocxFixture.makeDocx(entries: [("hello.txt", Data("hi".utf8))], in: dir, name: "none.docx")
        #expect(throws: DocumentError.notAWordFile) { _ = try DocxPackage.open(noWord) }
        let badXML = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)), ("word/document.xml", Data("<w:document".utf8)),
        ], in: dir, name: "bad.docx")
        #expect(throws: DocumentError.notAWordFile) { _ = try DocxPackage.open(badXML) }
    }

    @Test func archivesFromOtherToolsWithDOSAttributesAreRead() throws {
        // Word, python-docx and textutil write "made by FAT/DOS" entries with attributes such as 0x20
        // or none; `unzip -Z` shows them as "-rw----" or "?rw-------".
        let dir = DocxFixture.tempDirectory()
        let url = dir.appendingPathComponent("fat.docx")
        let entries = DocxFixture.entries().map { (name: $0.0, data: $0.1, declaredSize: Int?.none, mode: UInt32(0x20)) }
        try DocxFixture.rawZip(entries, host: 0).write(to: url)
        let archive = try ZipArchive(url: url)
        #expect(archive.entries.count == DocxFixture.entries().count)
        let package = try DocxPackage.open(url)
        #expect(package.segments.count == 11)
        // An entry with a link mode only counts as a link when it was made on Unix.
        let fakeLink = dir.appendingPathComponent("fakelink.docx")
        try DocxFixture.rawZip(entries + [(name: "word/x.bin", data: Data(), declaredSize: Int?.none, mode: 0xA000 << 16)], host: 0).write(to: fakeLink)
        #expect(throws: Never.self) { _ = try ZipArchive(url: fakeLink) }
        // Translating a file of this kind works and keeps it a valid archive.
        let out = dir.appendingPathComponent("fat-out.docx")
        try package.render(translations: [0: "译"]).write(to: out)
        #expect(try DocxPackage.open(out).segments.first?.body == "译")
    }

    @Test func aRealDocumentFromTextutilCanBeOpenedTranslatedAndOpenedAgain() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/textutil") else { return }
        let dir = DocxFixture.tempDirectory()
        let html = dir.appendingPathComponent("in.html")
        try Data("""
        <html><body><h1>Service Agreement</h1><p>The <b>Supplier</b> shall deliver the goods. See <a href="https://example.com/docs">the project page</a> for details.</p>\
        <table border="1"><tr><td>Status</td><td>Note</td></tr><tr><td>done</td><td>A</td></tr></table><p><i>Closing paragraph, plain text.</i></p></body></html>
        """.utf8).write(to: html)
        let docx = dir.appendingPathComponent("real.docx")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", "docx", "-output", docx.path, html.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let package = try DocxPackage.open(docx)
        let bodies = package.segments.map(\.body)
        #expect(bodies.contains("Service Agreement") && bodies.contains("done") && !bodies.contains("A"))
        #expect(bodies.contains { $0.hasPrefix("The Supplier shall deliver the goods. See the project page for details.") })
        let out = dir.appendingPathComponent("real-out.docx")
        var translations: [Int: String] = [:]
        for (index, body) in bodies.enumerated() { translations[index] = "译" + body }
        try package.render(translations: translations).write(to: out)
        #expect(try DocxPackage.open(out).segments.count == bodies.count)
        // The system's own reader still opens the result.
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        check.arguments = ["-convert", "txt", "-output", dir.appendingPathComponent("o.txt").path, out.path]
        try check.run(); check.waitUntilExit()
        #expect(check.terminationStatus == 0)
        #expect(try String(contentsOf: dir.appendingPathComponent("o.txt"), encoding: .utf8).contains("译Service Agreement"))
    }

    @Test func passwordProtectedAndDamagedWordFilesSayWhich() throws {
        let dir = DocxFixture.tempDirectory()
        // A password-protected Word file is an OLE container, not a ZIP.
        let ole = dir.appendingPathComponent("ole.docx")
        try (Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 600)).write(to: ole)
        #expect(throws: DocumentError.encryptedWordFile) { _ = try DocxPackage.open(ole) }
        // A ZIP whose entries are flagged as encrypted.
        let locked = dir.appendingPathComponent("locked.docx")
        try DocxFixture.rawZip(DocxFixture.raw(DocxFixture.entries()), flags: 1).write(to: locked)
        #expect(throws: DocumentError.encryptedWordFile) { _ = try DocxPackage.open(locked) }
        // Cut off: the end of the archive is missing.
        let whole = try Data(contentsOf: DocxFixture.makeDocx())
        let cut = dir.appendingPathComponent("cut.docx")
        try whole.prefix(whole.count / 2).write(to: cut)
        #expect(throws: DocumentError.notAWordFile) { _ = try DocxPackage.open(cut) }
        // Two entries with one name are ambiguous and refused.
        let twin = dir.appendingPathComponent("twin.docx")
        let base = DocxFixture.raw(DocxFixture.entries())
        try DocxFixture.rawZip(base + [base[1]]).write(to: twin)
        #expect(throws: DocumentError.unsafeDocument) { _ = try DocxPackage.open(twin) }
        #expect(DocumentError.notAWordFile.errorDescription?.contains("read as text") == false)
        #expect(DocumentError.encryptedWordFile.errorDescription?.contains("password") == true)
    }

    @Test func entryNamesThatLookLikePatternsAreReadAsNames() throws {
        let archive = try ZipArchive(url: DocxFixture.makeDocx())
        #expect(try archive.read("[Content_Types].xml") == Data(DocxFixture.contentTypes.utf8))
        #expect(ZipArchive.isSafe("word/document.xml") && !ZipArchive.isSafe("../x") && !ZipArchive.isSafe("word/./x"))
    }
}

@MainActor
struct DocxJobTests {
    private func languages() -> LanguagePreferences { LanguagePreferences(defaults: makeTestDefaults()) }

    @Test func aWordFileIsTranslatedBesideTheOriginalAndTheOriginalIsUntouched() async throws {
        let dir = DocxFixture.tempDirectory()
        let source = try DocxFixture.makeDocx(in: dir, name: "contract.docx")
        let before = try Data(contentsOf: source)
        let fake = Prefixing()
        let job = try DocumentTranslationJob(
            sourceURL: source, provider: Provider(translator: fake), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: DocxFixture.tempDirectory(), retryDelay: 0)
        #expect(!job.supportsBilingual && job.supports(.translation) && !job.supports(.bilingual))
        #expect(job.total == 11)
        job.start()
        for _ in 0..<500 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(job.phase == .translated(failed: 0))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".docx") } == ["contract.docx"])
        let output = try job.save(.translation)
        #expect(output.lastPathComponent == "contract.zh-Hans.docx")
        #expect(try Data(contentsOf: source) == before)
        #expect(try DocxFixture.documentXML(of: output).contains("译Service Agreement"))

        // A second run goes to " 2": nothing is overwritten.
        let again = try DocumentTranslationJob(
            sourceURL: source, provider: Provider(translator: Prefixing()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: DocxFixture.tempDirectory(), retryDelay: 0)
        again.start()
        for _ in 0..<500 where again.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        let second = try again.save(.translation)
        #expect(second.lastPathComponent == "contract.zh-Hans 2.docx")
    }

    @Test func aWordFileWithNothingToTranslateIsSaidSo() throws {
        let url = try DocxFixture.makeDocx(entries: [
            ("[Content_Types].xml", Data(DocxFixture.contentTypes.utf8)),
            ("word/document.xml", Data(DocxFixture.part("<w:p><w:r><w:t>123</w:t></w:r></w:p>").utf8)),
        ])
        #expect(throws: DocumentError.nothingToTranslate) {
            _ = try DocumentTranslationJob(
                sourceURL: url, provider: Provider(translator: Prefixing()), languages: languages(),
                backendIdentity: "t", maxConcurrency: 1, storeRoot: DocxFixture.tempDirectory())
        }
    }
}
