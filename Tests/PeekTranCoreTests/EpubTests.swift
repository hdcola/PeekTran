import Foundation
import Testing
@testable import PeekTranCore

// EPUB translation. The samples in `Fixtures/Epub/` were made by pandoc (`Scripts/make_epub_fixtures.sh`);
// the hand-built books only cover what pandoc does not write (DRM, odd paths, entities, inline markup).

private let mark = "译"

private final class Prefixing: TextTranslator, @unchecked Sendable {
    func translate(_ request: TranslationRequest) async throws -> String { mark + request.text }
}

private struct Provider: TextTranslatorProvider {
    let translator: TextTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

enum EpubFixture {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Epub")
    static func fixture(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func tempDirectory() -> URL { DocxFixture.tempDirectory() }

    static let container = """
    <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\
    <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
    """

    static func opf(spine: [String] = ["ch1"], extraItems: String = "") -> String {
        """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">\
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Hand Made Book</dc:title><dc:identifier id="id">x</dc:identifier><dc:language>en</dc:language></metadata>\
        <manifest><item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>\
        <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>\
        <item id="pic" href="images/pic.png" media-type="image/png"/>\(extraItems)</manifest>\
        <spine>\(spine.map { "<itemref idref=\"\($0)\"/>" }.joined())</spine></package>
        """
    }

    static func chapter(_ body: String, doctype: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>\(doctype)
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Chapter title</title></head><body>\(body)</body></html>
        """
    }

    static func entries(chapter1: String? = nil, extra: [(String, Data)] = []) -> [(String, Data)] {
        [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf().utf8)),
            ("OEBPS/ch1.xhtml", Data((chapter1 ?? chapter("<h1>Chapter One</h1><p>The captain looked at the sea.</p>")).utf8)),
            ("OEBPS/text/ch2.xhtml", Data(chapter("<p>Second chapter text.</p>").utf8)),
            ("OEBPS/images/pic.png", Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3])),
        ] + extra
    }

    /// A real archive made with the system `zip`, the `mimetype` entry first and stored.
    static func make(_ entries: [(String, Data)] = entries(), name: String = "book.epub") throws -> URL {
        let dir = tempDirectory()
        let content = dir.appendingPathComponent("content")
        for (entry, data) in entries {
            let file = content.appendingPathComponent(entry)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        let url = dir.appendingPathComponent(name)
        func zip(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.arguments = arguments
            process.currentDirectoryURL = content
            try process.run()
            process.waitUntilExit()
        }
        if entries.contains(where: { $0.0 == "mimetype" }) { try zip(["-X0q", url.path, "mimetype"]) }
        try zip(["-Xq", url.path] + entries.map(\.0).filter { $0 != "mimetype" })
        return url
    }

    static func translations(_ package: EpubPackage) -> [Int: String] {
        Dictionary(uniqueKeysWithValues: package.segments.enumerated().map { ($0.offset, mark + $0.element.body) })
    }

    static func render(_ source: URL, bilingual: Bool = false) throws -> (package: EpubPackage, output: URL) {
        let package = try EpubPackage.open(source)
        let output = tempDirectory().appendingPathComponent("out.epub")
        try package.render(translations: translations(package), bilingual: bilingual).write(to: output)
        return (package, output)
    }

    static func names(_ epub: URL) throws -> [String] { try ZipArchive(url: epub).entries.map(\.name) }
    static func read(_ name: String, of epub: URL) throws -> String { String(decoding: try ZipArchive(url: epub).read(name), as: UTF8.self) }
    static func bytes(_ name: String, of epub: URL) throws -> Data { try ZipArchive(url: epub).read(name) }

    static func pandocText(_ epub: URL) throws -> String? {
        let tool = "/opt/homebrew/bin/pandoc"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let data = try SystemProcess.run(tool, ["-f", "epub", "-t", "plain", "--wrap=none", epub.path], outputLimit: 8 * 1024 * 1024)
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether the entry at `name` is the first one and stored (EPUB requires it for `mimetype`).
    static func firstEntryIsStoredMimetype(_ epub: URL) throws -> Bool {
        let data = try Data(contentsOf: epub)
        guard data.count > 38 else { return false }
        let method = Int(data[8]) | Int(data[9]) << 8
        let nameLength = Int(data[26]) | Int(data[27]) << 8
        let name = String(decoding: data[30..<(30 + nameLength)], as: UTF8.self)
        return method == 0 && name == "mimetype"
    }
}

struct EpubTests {
    @Test func epubIsASupportedFormat() {
        #expect(DocumentFormat(fileExtension: "epub") == .epub)
        #expect(DocumentFormat(fileExtension: "EPUB") == .epub)
        #expect(DocumentFormat.supportedExtensions.contains("epub"))
        #expect(DocumentFormat.epub.outputExtension == nil)
    }

    @Test func aPandocBookIsReadChapterByChapter() throws {
        let package = try EpubPackage.open(EpubFixture.fixture("pandoc-book.epub"))
        let bodies = package.segments.map(\.body)
        #expect(bodies.contains("The First Chapter"))
        #expect(bodies.contains { $0.hasPrefix("The journey began on a quiet morning. The old captain looked at the sea.") })
        #expect(bodies.contains("See [the project page](link-1) for details."))
        #expect(bodies.contains("Pack the bags") && bodies.contains("Check the map"))
        #expect(bodies.contains("Cold and windy") && bodies.contains("Warm and sunny"))
        #expect(bodies.contains("The sea was calm that day."))
        #expect(bodies.contains("The Second Chapter"))
        // Chapters come in reading order, and the table of contents (nav and NCX) is translated too.
        #expect(bodies.firstIndex(of: "The First Chapter")! < bodies.firstIndex(of: "The Second Chapter")!)
        #expect(bodies.filter { $0 == "The Second Chapter" }.count >= 2)
        // The XHTML <title> and the package metadata are not text of the book.
                #expect(!bodies.contains("ch001.xhtml") && !bodies.contains("en"))
        #expect(package.segments.allSatisfy { $0.isTranslatable })
    }

    @Test func aTranslatedBookKeepsItsStructurePicturesAndStyles() throws {
        let source = EpubFixture.fixture("pandoc-book.epub")
        let (package, output) = try EpubFixture.render(source)
        #expect(!package.segments.isEmpty)
        let before = try EpubFixture.names(source), after = try EpubFixture.names(output)
        #expect(before == after)
        #expect(try EpubFixture.firstEntryIsStoredMimetype(output))
        for name in before where !name.hasSuffix("/") && !(name.contains("ch00") || name.contains("title_page") || name.hasSuffix("nav.xhtml") || name.hasSuffix(".ncx")) {
            let same = try EpubFixture.bytes(name, of: source) == EpubFixture.bytes(name, of: output)
            #expect(same, "\(name) changed")
        }
        let chapter = try EpubFixture.read("EPUB/text/ch001.xhtml", of: output)
        #expect(chapter.contains(mark + "The First Chapter"))
        #expect(chapter.contains("<img src=\"../media/file0.png\""))
        #expect(chapter.contains("<a href=\"https://example.com/project\">") && chapter.contains(mark + "See"))
        #expect(!chapter.contains(">The First Chapter<"))
        let ncx = try EpubFixture.read("EPUB/toc.ncx", of: output)
        #expect(ncx.contains(mark + "The First Chapter"))
        #expect(try EpubFixture.read("EPUB/nav.xhtml", of: output).contains(mark + "The Second Chapter"))
        // Every part is still well-formed XML.
        for name in after where name.hasSuffix(".xhtml") || name.hasSuffix(".ncx") || name.hasSuffix(".opf") {
            _ = try XMLDocument(data: EpubFixture.bytes(name, of: output), options: [.nodeLoadExternalEntitiesNever])
        }
    }

    @Test func pandocReadsTheTranslatedBookBack() throws {
        let (_, output) = try EpubFixture.render(EpubFixture.fixture("pandoc-book.epub"))
        guard let text = try EpubFixture.pandocText(output) else { return }
        #expect(text.contains(mark + "The First Chapter") && text.contains(mark + "She said:"))
        #expect(text.contains(mark + "Cold and windy"))
    }

    @Test func anEpub2BookWithADoctypeAndNamedEntitiesIsRead() throws {
        let source = EpubFixture.fixture("pandoc-book2.epub")
        let package = try EpubPackage.open(source)
        #expect(package.segments.map(\.body).contains("The First Chapter"))
        let (_, output) = try EpubFixture.render(source)
        let chapter = try EpubFixture.read("EPUB/text/ch001.xhtml", of: output)
        #expect(chapter.contains("<!DOCTYPE html PUBLIC"))
        #expect(chapter.contains(mark + "The First Chapter"))
        if let text = try EpubFixture.pandocText(output) { #expect(text.contains(mark + "The First Chapter")) }
    }

    @Test func namedHtmlEntitiesAreReadAndEmptyElementsStayOpenTags() throws {
        let doctype = "\n<!DOCTYPE html PUBLIC \"-//W3C//DTD XHTML 1.1//EN\" \"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd\">"
        let body = "<p>Tom&nbsp;&amp;&nbsp;Jerry &mdash; a &ldquo;cat&rdquo; story</p><div class=\"spacer\"></div><script src=\"x.js\"></script><br/>"
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter(body, doctype: doctype)))
        let package = try EpubPackage.open(source)
        #expect(package.segments.first?.body == "Tom\u{A0}&\u{A0}Jerry — a “cat” story")
        let (_, output) = try EpubFixture.render(source)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        #expect(xhtml.contains("<div class=\"spacer\"></div>") && xhtml.contains("<script src=\"x.js\"></script>"))
        #expect(xhtml.contains("<br />"))
        #expect(xhtml.contains("&amp;"))
    }

    @Test func inlineMarkupCodeAndPreAreHandledAroundTheSentence() throws {
        let body = "<p>Use <code>npm install</code> to <em>install</em> the <strong>tool</strong> today.</p><pre>keep this code</pre>"
            + "<p>Line one<br/>Line two</p><ul><li>Outer text<ul><li>Inner item</li></ul></li></ul>"
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter(body)))
        let package = try EpubPackage.open(source)
        let bodies = package.segments.map(\.body)
        #expect(bodies.contains("Use") && bodies.contains("to install the tool today."))
        #expect(bodies.contains("Line one") && bodies.contains("Line two"))
        #expect(bodies.contains("Outer text") && bodies.contains("Inner item"))
        #expect(!bodies.contains { $0.contains("keep this code") || $0.contains("npm install") })
        let (_, output) = try EpubFixture.render(source)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        #expect(xhtml.contains("<code>npm install</code>") && xhtml.contains("<pre>keep this code</pre>"))
        #expect(xhtml.contains("<br />"))
    }

    @Test func aLostLinkKeepsTheTargetAndTheSentence() throws {
        let source = try EpubFixture.make(EpubFixture.entries(
            chapter1: EpubFixture.chapter("<p>See <a href=\"https://example.com/a\">the page</a> now.</p>")))
        let package = try EpubPackage.open(source)
        let index = try #require(package.segments.firstIndex { $0.body.contains("link-1") })
        let data = try package.render(translations: [index: "请现在查看页面。"])
        let output = EpubFixture.tempDirectory().appendingPathComponent("o.epub")
        try data.write(to: output)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        #expect(xhtml.contains("请现在查看页面。") && xhtml.contains("href=\"https://example.com/a\""))
        let moved = try package.render(translations: [index: "现在查看[该页面](link-1)。"])
        try moved.write(to: output.deletingLastPathComponent().appendingPathComponent("p.epub"))
        let movedXHTML = try EpubFixture.read("OEBPS/ch1.xhtml", of: output.deletingLastPathComponent().appendingPathComponent("p.epub"))
        #expect(movedXHTML.contains("<a href=\"https://example.com/a\">该页面</a>"))
    }

    // MARK: Bilingual

    @Test func theBilingualBookHasEachTranslatedBlockAfterItsOriginal() throws {
        let (_, output) = try EpubFixture.render(EpubFixture.fixture("pandoc-book.epub"), bilingual: true)
        let chapter = try EpubFixture.read("EPUB/text/ch001.xhtml", of: output)
        let original = try #require(chapter.range(of: "<h1>The First Chapter</h1>"))
        let copy = try #require(chapter.range(of: "<h1>" + mark + "The First Chapter</h1>"))
        #expect(original.upperBound <= copy.lowerBound)
        // A list keeps its items (the translation goes under the original in the same item, so the
        // numbering is not doubled), the picture is not repeated, ids stay unique.
        #expect(chapter.components(separatedBy: "<li>").count - 1 == 2)
        #expect(chapter.contains("<li>Pack the bags<br />" + mark + "Pack the bags</li>"))
        // A figure has one caption.
        #expect(chapter.components(separatedBy: "<figcaption").count - 1 == 1)
        #expect(chapter.contains("A blue square<br />" + mark + "A blue square</figcaption>"))
        // The footnote mark's id exists once (the copy's `<a epub:type="noteref">` has none).
        #expect(chapter.components(separatedBy: "id=\"fnref1\"").count - 1 == 1)
        #expect(chapter.components(separatedBy: "<img ").count - 1 == 1)
        let document = try XMLDocument(data: EpubFixture.bytes("EPUB/text/ch001.xhtml", of: output), options: [.nodeLoadExternalEntitiesNever])
        let ids = try document.nodes(forXPath: "//@id").compactMap(\.stringValue)
        #expect(Set(ids).count == ids.count)
        // The table of contents keeps the original labels everywhere: nav and NCX, not doubled.
        let nav = try EpubFixture.read("EPUB/nav.xhtml", of: output)
        #expect(nav.components(separatedBy: "The First Chapter").count - 1 == 1 && !nav.contains(mark))
        let ncx = try EpubFixture.read("EPUB/toc.ncx", of: output)
        #expect(ncx.contains(">The First Chapter<") && !ncx.contains(mark))
        #expect(try EpubFixture.firstEntryIsStoredMimetype(output))
        if let text = try EpubFixture.pandocText(output) {
            #expect(text.contains("The First Chapter") && text.contains(mark + "The First Chapter"))
        }
    }

    @Test func aTableCellKeepsItsTranslationInTheSameCell() throws {
        let body = "<table><tr><td>Region</td><td>Result</td></tr></table>"
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter(body)))
        let (_, output) = try EpubFixture.render(source, bilingual: true)
        let document = try XMLDocument(data: EpubFixture.bytes("OEBPS/ch1.xhtml", of: output), options: [])
        #expect(try document.nodes(forXPath: "//*[local-name()='td']").count == 2)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        #expect(xhtml.contains("<td>Region<br />" + mark + "Region</td>"))
    }

    @Test func anEmptiedInlineElementIsDroppedButOneWithAnIdStays() throws {
        let body = "<p>The <em>old captain</em> saw <span id=\"anchor\">the</span> <b>sea</b>.</p>"
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter(body)))
        let (_, output) = try EpubFixture.render(source)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        #expect(!xhtml.contains("<em></em>") && !xhtml.contains("<b></b>") && xhtml.contains("<span id=\"anchor\"></span>"))
        #expect(xhtml.contains(mark + "The old captain saw"))
    }

    @Test func aCopyDoesNotRepeatIdsEvenOnNamespacedElements() throws {
        let body = "<p>Note text here.<a href=\"#n1\" id=\"r1\" epub:type=\"noteref\">1</a></p><figure><img src=\"images/pic.png\" alt=\"\"/>"
            + "<figcaption id=\"cap\">Caption text</figcaption></figure><ol><li id=\"i1\">First item</li></ol>"
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter(body)))
        let (_, output) = try EpubFixture.render(source, bilingual: true)
        let xhtml = try EpubFixture.read("OEBPS/ch1.xhtml", of: output)
        for id in ["r1", "cap", "i1"] { #expect(xhtml.components(separatedBy: "id=\"\(id)\"").count - 1 == 1, "\(id)") }
        #expect(xhtml.components(separatedBy: "<figcaption").count - 1 == 1 && xhtml.components(separatedBy: "<li").count - 1 == 1)
    }

    @Test func aBlockWhoseTranslationIsTheSameIsNotRepeated() throws {
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter("<p>Hello again</p>")))
        let package = try EpubPackage.open(source)
        let data = try package.render(translations: [0: "Hello again"], bilingual: true)
        let output = EpubFixture.tempDirectory().appendingPathComponent("o.epub")
        try data.write(to: output)
        #expect(try EpubFixture.read("OEBPS/ch1.xhtml", of: output).components(separatedBy: "Hello again").count - 1 == 1)
    }

    // MARK: Refusals

    @Test func aBookWithDRMIsRefusedWithAClearMessage() throws {
        let encryption = """
        <?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">\
        <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>\
        <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>
        """
        let source = try EpubFixture.make(EpubFixture.entries(extra: [("META-INF/encryption.xml", Data(encryption.utf8))]))
        #expect(throws: DocumentError.encryptedEpub) { try EpubPackage.open(source) }
        #expect(DocumentError.encryptedEpub.errorDescription?.contains("DRM") == true)
        #expect(throws: DocumentError.encryptedEpub) { try DocumentTranslationJob.readSource(source) }
    }

    @Test func adeptAndFairPlayMarkersAreDRMToo() throws {
        for marker in ["META-INF/rights.xml", "META-INF/sinf.xml"] {
            let source = try EpubFixture.make(EpubFixture.entries(extra: [(marker, Data("<rights/>".utf8))]))
            #expect(throws: DocumentError.encryptedEpub) { try EpubPackage.open(source) }
        }
    }

    @Test func obfuscatedFontsAreNotDRM() throws {
        let encryption = """
        <?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">\
        <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>\
        <enc:CipherData><enc:CipherReference URI="OEBPS/fonts/f.otf"/></enc:CipherData></enc:EncryptedData></encryption>
        """
        let font = Data([1, 2, 3, 4, 5])
        let source = try EpubFixture.make(EpubFixture.entries(extra: [
            ("META-INF/encryption.xml", Data(encryption.utf8)), ("OEBPS/fonts/f.otf", font)]))
        let (package, output) = try EpubFixture.render(source)
        #expect(!package.segments.isEmpty)
        #expect(try EpubFixture.bytes("OEBPS/fonts/f.otf", of: output) == font)
        #expect(try EpubFixture.bytes("META-INF/encryption.xml", of: output) == Data(encryption.utf8))
    }

    @Test func aPasswordProtectedArchiveIsDRM() throws {
        let dir = EpubFixture.tempDirectory()
        try Data("secret chapter".utf8).write(to: dir.appendingPathComponent("a.txt"))
        let url = dir.appendingPathComponent("locked.epub")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-X", "-q", "-P", "pw", url.path, "a.txt"]
        process.currentDirectoryURL = dir
        try process.run()
        process.waitUntilExit()
        #expect(throws: DocumentError.encryptedEpub) { try EpubPackage.open(url) }
    }

    @Test func thingsThatAreNotBooksAreRefused() throws {
        let dir = EpubFixture.tempDirectory()
        let text = dir.appendingPathComponent("plain.epub")
        try Data("not a zip at all, just text".utf8).write(to: text)
        #expect(throws: DocumentError.notAnEpubFile) { try EpubPackage.open(text) }

        let docx = try DocxFixture.makeDocx(name: "word.epub")
        #expect(throws: DocumentError.notAnEpubFile) { try EpubPackage.open(docx) }

        // A ZIP with a container that names a package that is not there, and one with an empty spine.
        let dangling = try EpubFixture.make([("mimetype", Data("application/epub+zip".utf8)), ("META-INF/container.xml", Data(EpubFixture.container.utf8))])
        #expect(throws: DocumentError.notAnEpubFile) { try EpubPackage.open(dangling) }
        let emptySpine = try EpubFixture.make(EpubFixture.entries().map {
            $0.0 == "OEBPS/content.opf" ? ($0.0, Data(EpubFixture.opf(spine: []).utf8)) : $0
        })
        #expect(throws: DocumentError.notAnEpubFile) { try EpubPackage.open(emptySpine) }
    }

    @Test func aBookWithoutTextHasNothingToTranslate() async throws {
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: EpubFixture.chapter("<p>12</p><img src=\"images/pic.png\" alt=\"\"/>"))
            .map { $0.0 == "OEBPS/text/ch2.xhtml" ? ($0.0, Data(EpubFixture.chapter("<p>3</p>").utf8)) : $0 })
        await MainActor.run {
            #expect(throws: DocumentError.nothingToTranslate) {
                _ = try DocumentTranslationJob(
                    sourceURL: source, provider: Provider(translator: Prefixing()), languages: LanguagePreferences(defaults: makeTestDefaults()),
                    backendIdentity: "t", maxConcurrency: 1, storeRoot: EpubFixture.tempDirectory())
            }
        }
    }

    @Test func entityDeclarationsAndPathTricksAreRefused() throws {
        let evil = EpubFixture.chapter("<p>&xxe;</p>", doctype: "\n<!DOCTYPE html [<!ENTITY xxe \"boom\">]>")
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: evil))
        #expect(throws: DocumentError.unsafeEpub) { try EpubPackage.open(source) }

        // A manifest that points outside the book is ignored, not followed.
        #expect(EpubPackage.normalized("../../etc/passwd", relativeTo: "OEBPS") == nil)
        #expect(EpubPackage.normalized("https://example.com/x.xhtml", relativeTo: "OEBPS") == nil)
        #expect(EpubPackage.normalized("/abs.xhtml", relativeTo: "OEBPS") == nil)
        #expect(EpubPackage.normalized("text/ch%201.xhtml#a", relativeTo: "OEBPS") == "OEBPS/text/ch 1.xhtml")
        #expect(EpubPackage.normalized("../images/a.png", relativeTo: "OEBPS/text") == "OEBPS/images/a.png")
    }

    @Test func aChapterThatDoesNotParseIsLeftAlone() throws {
        let source = try EpubFixture.make(EpubFixture.entries(chapter1: "<html><body><p>broken <b></p></body>"))
        let (package, output) = try EpubFixture.render(source)
        #expect(package.segments.map(\.body) == ["Second chapter text."])
        #expect(try EpubFixture.read("OEBPS/ch1.xhtml", of: output) == "<html><body><p>broken <b></p></body>")
    }
}

@MainActor
struct EpubJobTests {
    private func languages() -> LanguagePreferences { LanguagePreferences(defaults: makeTestDefaults()) }

    @Test func aBookIsLoadedInTheBackgroundTranslatedAndSavedAsEpubAndBilingual() async throws {
        let dir = EpubFixture.tempDirectory()
        let source = dir.appendingPathComponent("小书.epub")
        try FileManager.default.copyItem(at: EpubFixture.fixture("pandoc-book.epub"), to: source)
        let before = try Data(contentsOf: source)
        let job = try await DocumentTranslationJob.load(
            sourceURL: source, provider: Provider(translator: Prefixing()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 2, storeRoot: EpubFixture.tempDirectory(), retryDelay: 0)
        #expect(job.format == .epub && job.supports(.bilingual))
        job.start()
        for _ in 0..<500 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(job.phase == .translated(failed: 0))
        let plain = try job.save(.translation)
        let bilingual = try job.save(.bilingual)
        #expect(plain.pathExtension == "epub" && bilingual.pathExtension == "epub" && plain != bilingual)
        #expect(try Data(contentsOf: source) == before)
        #expect(try EpubFixture.read("EPUB/text/ch001.xhtml", of: plain).contains(mark + "The First Chapter"))
        #expect(try EpubFixture.firstEntryIsStoredMimetype(plain) && EpubFixture.firstEntryIsStoredMimetype(bilingual))
        #expect(try EpubFixture.read("EPUB/text/ch001.xhtml", of: bilingual).contains("<h1>The First Chapter</h1>"))
    }

    @Test func anUnsavedEpubTranslationIsListedAndRecoveredFromTheOriginal() async throws {
        let dir = EpubFixture.tempDirectory()
        let source = dir.appendingPathComponent("book.epub")
        try FileManager.default.copyItem(at: EpubFixture.fixture("pandoc-book.epub"), to: source)
        let root = EpubFixture.tempDirectory()
        let first = try await DocumentTranslationJob.load(
            sourceURL: source, provider: Provider(translator: Prefixing()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 2, storeRoot: root, retryDelay: 0)
        first.start()
        for _ in 0..<500 where first.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(first.phase == .translated(failed: 0) && first.hasUnsavedTranslation)
        // The window is closed without saving: the translation stays on disk and is listed.
        first.finish()
        let item = try #require(DocumentJobStore.listSavedProgress(root: root).first)
        #expect(item.sourceName == "book.epub" && item.canRecover && item.sourceURL == URL(fileURLWithPath: source.path))
        #expect(item.translatedCount > 0)
        // Opening the original again (what "recover" does) finds it all translated, ready to save as an EPUB.
        let again = try await DocumentTranslationJob.load(
            sourceURL: try #require(item.sourceURL), provider: Provider(translator: Prefixing()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 2, storeRoot: root, retryDelay: 0)
        #expect(again.phase == .translated(failed: 0) && again.resumedFromSavedProgress == again.total)
        let saved = try again.save(.translation)
        #expect(saved.pathExtension == "epub")
        #expect(try EpubFixture.read("EPUB/text/ch001.xhtml", of: saved).contains(mark + "The First Chapter"))
        again.finish()
        #expect(DocumentJobStore.listSavedProgress(root: root).isEmpty)
    }

    @Test func aBookWithDRMFailsToLoadWithTheClearError() async throws {
        let encryption = """
        <?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">\
        <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>\
        <enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData></enc:EncryptedData></encryption>
        """
        let source = try EpubFixture.make(EpubFixture.entries(extra: [("META-INF/encryption.xml", Data(encryption.utf8))]))
        do {
            _ = try await DocumentTranslationJob.load(
                sourceURL: source, provider: Provider(translator: Prefixing()), languages: languages(),
                backendIdentity: "t", maxConcurrency: 1, storeRoot: EpubFixture.tempDirectory())
            Issue.record("expected a DRM error")
        } catch {
            #expect(error as? DocumentError == .encryptedEpub)
        }
    }
}
