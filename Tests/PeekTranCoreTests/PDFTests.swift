import CoreGraphics
import Foundation
import Testing
@testable import PeekTranCore

// The PDFs in Fixtures/PDF were made by real tools (Google Chrome, CUPS, macOS Core Graphics):
// see Scripts/make_pdf_fixtures.sh.

enum PDFFixture {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PDF")

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func read(_ name: String) throws -> [DocumentSegment] { try PDFTextReader.read(url(name)).segments }

    static func paragraphs(_ segments: [DocumentSegment]) -> [String] { segments.filter(\.isTranslatable).map(\.body) }

    static func output(_ segments: [DocumentSegment]) -> String { DocumentAssembler.assemble(segments, translations: [:]) }

    static func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-pdf-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func copy(_ name: String, as newName: String? = nil, to directory: URL = tempDirectory()) throws -> URL {
        let destination = directory.appendingPathComponent(newName ?? name)
        try FileManager.default.copyItem(at: url(name), to: destination)
        return destination
    }
}

// MARK: - Real files

struct PDFReadingTests {
    @Test func aChromeArticleKeepsItsHeadingsAndDropsTheBrowsersHeaderAndFooter() throws {
        let result = try PDFTextReader.read(PDFFixture.url("chrome-paper.pdf"))
        #expect(result.pageCount == 3)
        let text = PDFFixture.output(result.segments)
        #expect(text.contains("# A Study of Reading Order\n\nJane Doe, John Roe\n\n## 1. Introduction\n\n"))
        #expect(text.contains("## 2. Method"))
        // Chrome prints the date, the title and "file:///…/paper.html 1/3" on every page.
        #expect(!text.contains("file:///") && !text.contains("Reading Order Study") && !text.contains("PM"))
        #expect(!text.contains("1/3") && !text.contains("3/3"))
        #expect(text.contains("<a id=\"page-1\"></a>") && text.contains("**— 2 —**") && text.contains("**— 3 —**"))
        // The URL and the address stay whole (and are escaped only where Markdown would read them).
        #expect(text.contains("See https://example.com/paper for details. E-mail: a@b.org"))
    }

    @Test func linesBecomeParagraphsAcrossColumnsAndPageBreaks() throws {
        let paragraphs = PDFFixture.paragraphs(try PDFFixture.read("chrome-paper.pdf"))
        // Every paragraph of this article starts with a capital: one that starts in lower case
        // would be the rest of a paragraph cut by a column or a page break.
        for paragraph in paragraphs {
            #expect(paragraph.first?.isUppercase == true || paragraph.first?.isNumber == true, "\(paragraph.prefix(60))")
            #expect(!paragraph.contains("\n") && !paragraph.contains("  "))
        }
        // 1 title + 1 authors + 2 headings + 6 + 2 list items + 8 + 8 + 1, minus the paragraphs a break joined.
        #expect((20...30).contains(paragraphs.count), "\(paragraphs.count)")
        #expect(paragraphs.contains("First item of the list, which is a little longer than one line of text so that it wraps around onto a second line here."))
    }

    @Test func chineseTextSetInTwoFontsIsOneLinePerParagraphWithoutSpaces() throws {
        let segments = try PDFFixture.read("chrome-chinese.pdf")
        let paragraphs = PDFFixture.paragraphs(segments)
        #expect(paragraphs.count == 3)
        #expect(paragraphs[0] == "机器翻译简介")
        #expect(paragraphs[1].hasPrefix("机器翻译是利用计算机把一种自然语言") && paragraphs[1].hasSuffix("神经网络模型。"))
        #expect(!paragraphs[1].contains(" ") && !paragraphs[2].contains(" "))
        #expect(PDFFixture.output(segments).contains("# 机器翻译简介"))
    }

    @Test func aPlainTextPdfFromCups() throws {
        let segments = try PDFFixture.read("cups-text.pdf")
        #expect(PDFFixture.paragraphs(segments) == [
            "Quarterly report",
            "This is a short plain text file that was turned into a PDF by the CUPS text filter. It has a few lines of ordinary prose so that the reader can find them.",
            "Second paragraph of the file.",
        ])
    }

    @Test func aReportFromQuartzLosesItsRunningHeaderAndPageNumbersAndKeepsItsBullets() throws {
        let segments = try PDFFixture.read("quartz-report.pdf")
        let text = PDFFixture.output(segments)
        #expect(!text.contains("Acme Supply Agreement") && !text.contains("confidential"))
        // The page number line is gone: after each marker the next thing is the heading.
        #expect(text.contains("**— 1 —**\n\n# Delivery and payment\n\n"))
        #expect(text.contains("**— 4 —**\n\n# Terms, part 4\n\n"))
        #expect(!text.contains("\n\n4\n\n") && !text.contains("\n\n1\n\n"))
        let items = segments.filter { $0.prefix == "- " }.map(\.body)
        #expect(items == Array(repeating: ["Inspect the consignment on arrival.", "Report damage within five working days.", "Keep the delivery note for your records."], count: 4).flatMap { $0 })
        #expect(PDFFixture.paragraphs(segments).count == 4 * (1 + 3 + 3))
    }

    @Test func twoColumnsAreReadOneAfterTheOtherAndAHyphenatedWordIsJoined() throws {
        let paragraphs = PDFFixture.paragraphs(try PDFFixture.read("quartz-columns.pdf"))
        #expect(paragraphs == [
            "Machine translation has become part of everyday work. A translation system reads a sentence, predicts the words of the other language and gives the result back to the reader.",
            "Most mistakes are found in proper names and in very long sentences.",
            "In the second column the text goes on with another paragraph. It is shorter than the first one.",
            "The last paragraph of the page ends here.",
        ])
    }
}

struct PDFRefusalTests {
    private func error(of url: URL) -> DocumentError? {
        do { _ = try PDFTextReader.read(url) } catch let error as DocumentError { return error } catch { return nil }
        return nil
    }

    @Test func aScanWithoutATextLayerIsSaidToBeAScan() {
        #expect(error(of: PDFFixture.url("cups-scan.pdf")) == .scannedPDF)
    }

    @Test func aPasswordProtectedFileIsSaidToBeProtected() {
        #expect(error(of: PDFFixture.url("quartz-locked.pdf")) == .encryptedPDF)
    }

    @Test func aFileThatForbidsCopyingItsTextIsNotRead() {
        #expect(error(of: PDFFixture.url("quartz-no-copying.pdf")) == .copyRestrictedPDF)
    }

    @Test func aDamagedFileIsNotAPDF() throws {
        let dir = PDFFixture.tempDirectory()
        // Cut in the middle, with the header intact.
        let whole = try Data(contentsOf: PDFFixture.url("chrome-paper.pdf"))
        let cut = dir.appendingPathComponent("cut.pdf")
        try whole.prefix(whole.count / 3).write(to: cut)
        // Bytes that are not a PDF, a header with nothing after it, an empty file, and a text file with a .pdf name.
        let garbage = dir.appendingPathComponent("garbage.pdf")
        try Data((0..<2000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: garbage)
        let headerOnly = dir.appendingPathComponent("header.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: headerOnly)
        let empty = dir.appendingPathComponent("empty.pdf")
        try Data().write(to: empty)
        let text = dir.appendingPathComponent("text.pdf")
        try Data("Just a text file with the wrong name.\n".utf8).write(to: text)
        for url in [cut, garbage, headerOnly, empty, text] {
            let problem = error(of: url)
            // A cut file may still hold a first page that PDFKit can rebuild; anything that opens must not crash.
            if url == cut, problem == nil { continue }
            #expect(problem == .notAPDFFile || problem == .scannedPDF && url == cut, "\(url.lastPathComponent): \(String(describing: problem))")
        }
        #expect(error(of: garbage) == .notAPDFFile && error(of: text) == .notAPDFFile && error(of: empty) == .notAPDFFile)
    }

    @Test func everyRefusalHasItsOwnMessage() {
        let errors: [DocumentError] = [.scannedPDF, .encryptedPDF, .copyRestrictedPDF, .notAPDFFile, .tooManyPages(5)]
        let messages = errors.compactMap(\.errorDescription)
        #expect(messages.count == 5 && Set(messages).count == 5)
        #expect(DocumentError.copyRestrictedPDF.errorDescription?.hasSuffix(".") == true)
        #expect(DocumentError.scannedPDF.errorDescription?.contains("scan") == true)
        #expect(DocumentError.encryptedPDF.errorDescription?.contains("password") == true)
    }
}

// MARK: - The geometry rules on plain lines

struct PDFParagraphBuilderTests {
    private func line(_ text: String, x: CGFloat = 72, top: CGFloat, width: CGFloat = 400, height: CGFloat = 12) -> PDFParagraphBuilder.Line {
        PDFParagraphBuilder.Line(text: text, bounds: CGRect(x: x, y: top - height, width: width, height: height))
    }

    @Test func aGapBiggerThanTheLineSpacingStartsAParagraph() {
        let lines = [
            line("One line of text that", top: 700), line("goes on here.", top: 685, width: 90),
            line("Another paragraph starts", top: 660), line("and ends here", top: 645),
        ]
        let paragraphs = PDFParagraphBuilder.paragraphs(in: lines, bodyHeight: 12)
        #expect(paragraphs.map(\.body) == ["One line of text that goes on here.", "Another paragraph starts and ends here"])
    }

    @Test func aFirstLineIndentAndAShortLastLineStartAParagraphWithoutAGap() {
        let lines = [
            line("A paragraph whose last line is short.", top: 700, width: 200),
            line("Next paragraph, flush left, follows.", top: 685, width: 400),
            line("Indented beginning of a third", x: 96, top: 670, width: 376),
            line("one that continues.", top: 655, width: 100),
        ]
        // Line 2 follows a short line that ends a sentence; line 3 is indented.
        #expect(PDFParagraphBuilder.paragraphs(in: lines, bodyHeight: 12).count == 3)
    }

    @Test func piecesOnOneBaselineAreOneLineButAnotherColumnIsNot() {
        let pieces = [line("机器翻译是利", x: 72, top: 700, width: 72), line("用计算机把一种", x: 144, top: 700, width: 84)]
        let merged = PDFParagraphBuilder.mergingFragments(pieces)
        #expect(merged.map(\.text) == ["机器翻译是利用计算机把一种"])
        let columns = [line("left column", x: 72, top: 700, width: 150), line("right column", x: 330, top: 700, width: 150)]
        #expect(PDFParagraphBuilder.mergingFragments(columns).count == 2)
        let words = [line("bold", x: 72, top: 700, width: 30), line("word", x: 106, top: 700, width: 30)]
        #expect(PDFParagraphBuilder.mergingFragments(words).map(\.text) == ["bold word"])
    }

    @Test func largeTextIsAHeadingAndListMarkersBecomeMarkdown() {
        let lines = [
            line("Big Title", top: 740, width: 200, height: 24),
            line("Body text of the first paragraph.", top: 700),
            line("• first item", top: 670), line("• second item", top: 655), line("2) numbered", top: 640),
        ]
        let paragraphs = PDFParagraphBuilder.paragraphs(in: lines, bodyHeight: 12)
        #expect(paragraphs == [
            .init(prefix: "# ", body: "Big Title"), .init(prefix: "", body: "Body text of the first paragraph."),
            .init(prefix: "- ", body: "first item"), .init(prefix: "- ", body: "second item"), .init(prefix: "2) ", body: "numbered"),
        ])
    }

    @Test func largeSentencesAndRepeatedFigureLabelsAreNotHeadings() {
        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        func big(_ text: String, top: CGFloat, size: CGFloat = 16) -> PDFParagraphBuilder.Line {
            PDFParagraphBuilder.Line(text: text, bounds: CGRect(x: 72, y: top - size, width: 400, height: size), size: size)
        }
        func body(top: CGFloat) -> [PDFParagraphBuilder.Line] {
            (0..<4).map { PDFParagraphBuilder.Line(text: "Body text of the paper line \($0) goes here.", bounds: CGRect(x: 72, y: top - CGFloat($0) * 15, width: 400, height: 12)) }
        }
        // arXiv licence notice, set larger than the body.
        let notice = [
            big("Provided proper attribution is provided, Google hereby grants permission to reproduce the tables and figures in this paper solely for use in journalistic or", top: 740),
            big("scholarly works.", top: 722),
        ]
        let title = big("Attention Is All You Need", top: 680, size: 24)
        let text = PDFFixture.output(PDFParagraphBuilder.segments(pages: [PDFParagraphBuilder.Page(number: 1, box: box, lines: notice + [title] + body(top: 600))]))
        #expect(!text.contains("## Provided") && !text.contains("## scholarly") && !text.contains("# Provided"))
        #expect(text.contains("Provided proper attribution"))
        #expect(text.contains("# Attention Is All You Need"))
        // Labels inside a figure, repeated once per panel.
        let figure = (0..<4).flatMap { [big("Input-Input Layer5", top: 700 - CGFloat($0) * 120)] + body(top: 670 - CGFloat($0) * 120).prefix(1) }
        let figureText = PDFFixture.output(PDFParagraphBuilder.segments(pages: [PDFParagraphBuilder.Page(number: 2, box: box, lines: figure + body(top: 100))]))
        #expect(!figureText.contains("# Input-Input"))
        #expect(figureText.contains("Input-Input Layer5"))
        // A real section heading and a heading that is a question are still headings.
        let sections = [big("3 Model Architecture", top: 700), big("What Is Attention?", top: 500)]
        let sectionText = PDFFixture.output(PDFParagraphBuilder.segments(pages: [PDFParagraphBuilder.Page(number: 3, box: box, lines: sections + body(top: 650) + body(top: 450))]))
        #expect(sectionText.contains("## 3 Model Architecture") && sectionText.contains("## What Is Attention?"))
        #expect(PDFParagraphBuilder.looksLikeHeadingText("机器翻译的历史") && !PDFParagraphBuilder.looksLikeHeadingText("这是一个很长的句子。"))
    }

    @Test func sidewaysMarginTextAndTallSuperscriptLinesAreNotHeadings() {
        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        // arXiv: a stamp down the left margin (box 300 tall, 14 wide) and an author line whose superscripts make its box tall.
        let stamp = PDFParagraphBuilder.Line(text: "arXiv:1706.03762v7 [cs.CL] 2 Aug 2023", bounds: CGRect(x: 10, y: 200, width: 14, height: 300))
        let authors = PDFParagraphBuilder.Line(text: "Ashish Vaswani∗ Noam Shazeer∗", bounds: CGRect(x: 100, y: 600, width: 300, height: 19), size: 12)
        let body = (0..<4).map { PDFParagraphBuilder.Line(text: "Body text of the paper line \($0) goes here.", bounds: CGRect(x: 72, y: 500 - CGFloat($0) * 15, width: 400, height: 12)) }
        let segments = PDFParagraphBuilder.segments(pages: [PDFParagraphBuilder.Page(number: 1, box: box, lines: [stamp, authors] + body)])
        let text = PDFFixture.output(segments)
        #expect(!text.contains("arXiv:1706"))
        #expect(text.contains("\n\nAshish Vaswani∗ Noam Shazeer∗\n\n") && !text.contains("## Ashish"))
        // A real heading is still one.
        let title = PDFParagraphBuilder.Line(text: "Attention Is All You Need", bounds: CGRect(x: 100, y: 650, width: 300, height: 24), size: 24)
        #expect(PDFFixture.output(PDFParagraphBuilder.segments(pages: [PDFParagraphBuilder.Page(number: 1, box: box, lines: [title] + body)])).contains("# Attention Is All You Need"))
    }

    @Test func aBulletSetApartFromItsTextJoinsIt() {
        let pieces = [line("•", x: 72, top: 700, width: 6, height: 8), line("First item", x: 90, top: 700, width: 80)]
        #expect(PDFParagraphBuilder.mergingFragments(pieces).map(\.text) == ["• First item"])
        let paragraphs = PDFParagraphBuilder.paragraphs(in: pieces + [line("• Second item", top: 685, width: 90)], bodyHeight: 12)
        #expect(paragraphs == [.init(prefix: "- ", body: "First item"), .init(prefix: "- ", body: "Second item")])
    }

    @Test func hyphenatedWordsAreJoinedButACompoundKeepsItsHyphen() {
        #expect(PDFParagraphBuilder.join(["a translation sys-", "tem reads"]) == "a translation system reads")
        #expect(PDFParagraphBuilder.join(["a state-of-the-", "art system"]) == "a state-of-the-art system")
        #expect(PDFParagraphBuilder.join(["translate English-", "to-German text"]) == "translate English-to-German text")
        #expect(PDFParagraphBuilder.join(["ends with a dash -", "Next"]) == "ends with a dash - Next")
        #expect(PDFParagraphBuilder.join(["soft hy\u{AD}", "phen"]) == "soft hyphen")
        #expect(PDFParagraphBuilder.join(["日本語の文章が", "続きます"]) == "日本語の文章が続きます")
        #expect(PDFParagraphBuilder.join(["tabs\tand\u{A0}spaces ", " collapse"]) == "tabs and spaces collapse")
    }

    @Test func repeatedMarginTextAndPageNumbersAreRemovedButBodyTextIsNot() {
        func page(_ number: Int, _ body: String) -> PDFParagraphBuilder.Page {
            PDFParagraphBuilder.Page(number: number, box: CGRect(x: 0, y: 0, width: 612, height: 792), lines: [
                line("ACME Quarterly — Page \(number)", top: 780, width: 200),
                line(body, top: 400),
                line("Page \(number)", top: 40, width: 50),
            ])
        }
        let pages = (1...4).map { page($0, "Body of page \($0).") }
        let text = PDFFixture.output(PDFParagraphBuilder.segments(pages: pages))
        #expect(!text.contains("ACME") && !text.contains("\nPage "))
        #expect(text.contains("Body of page 3."))
        // One page alone has no "again on other pages": only its page number goes.
        let single = PDFFixture.output(PDFParagraphBuilder.segments(pages: [page(1, "Only page.")]))
        #expect(single.contains("ACME Quarterly") && single.contains("Only page.") && !single.contains("\nPage 1"))
        #expect(PDFParagraphBuilder.isPageNumber("- 12 -") && PDFParagraphBuilder.isPageNumber("3 / 10") && PDFParagraphBuilder.isPageNumber("iv"))
        #expect(!PDFParagraphBuilder.isPageNumber("Section 3") && !PDFParagraphBuilder.isPageNumber("2024 results"))
    }

    @Test func aParagraphCutByAPageBreakIsOneParagraphButASentenceEndIsNot() {
        let box = CGRect(x: 0, y: 0, width: 612, height: 792)
        func page(_ n: Int, _ text: String) -> PDFParagraphBuilder.Page {
            PDFParagraphBuilder.Page(number: n, box: box, lines: [line(text, top: 500)])
        }
        let joined = PDFParagraphBuilder.segments(pages: [page(1, "The text goes on and"), page(2, "continues on the next page.")])
        #expect(PDFFixture.paragraphs(joined) == ["The text goes on and continues on the next page."])
        let separate = PDFParagraphBuilder.segments(pages: [page(1, "The text ends."), page(2, "continues with a lower case.")])
        #expect(PDFFixture.paragraphs(separate).count == 2)
    }

    @Test func plainTextIsEscapedSoMarkdownDoesNotReadItAsFormatting() {
        #expect(MarkdownEscaping.escape("2 * 3 = 6 and a_b and _x_") == "2 \\* 3 = 6 and a_b and \\_x\\_")
        #expect(MarkdownEscaping.escape("# not a heading") == "\\# not a heading")
        #expect(MarkdownEscaping.escape("- not a list, but a-b is fine") == "\\- not a list, but a-b is fine")
        #expect(MarkdownEscaping.escape("<b>[1]</b> `x` \\") == "\\<b>\\[1\\]\\</b> \\`x\\` \\\\")
        let segments: [DocumentSegment] = [.text("Use *stars* here", escapesMarkdown: true)]
        #expect(DocumentAssembler.assemble(segments, translations: [0: "这里用 *星号*"]) == "这里用 \\*星号\\*")
        #expect(DocumentAssembler.assemble(segments, translations: [0: "译"], bilingual: true) == "Use \\*stars\\* here\n\n译")
    }
}

// MARK: - Through the job

private final class PrefixingTranslator: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var calls: [String] { lock.withLock { stored } }
    func translate(_ request: TranslationRequest) async throws -> String {
        lock.withLock { stored.append(request.text) }
        return "译" + request.text
    }
}

private struct PDFProvider: TextTranslatorProvider {
    let translator: TextTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

@MainActor
struct PDFJobTests {
    private func languages() -> LanguagePreferences { LanguagePreferences(defaults: makeTestDefaults()) }

    private func makeJob(_ source: URL, translator: TextTranslator = PrefixingTranslator(), store: URL = PDFFixture.tempDirectory()) throws -> DocumentTranslationJob {
        try DocumentTranslationJob(
            sourceURL: source, provider: PDFProvider(translator: translator), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: store, retryDelay: 0)
    }

    private func finish(_ job: DocumentTranslationJob) async throws {
        for _ in 0..<1000 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @Test func aPDFIsTranslatedIntoAReadingVersionBesideTheOriginal() async throws {
        let dir = PDFFixture.tempDirectory()
        let source = try PDFFixture.copy("quartz-report.pdf", as: "contract.pdf", to: dir)
        let before = try Data(contentsOf: source)
        let fake = PrefixingTranslator()
        let job = try makeJob(source, translator: fake)
        #expect(job.format == .pdf && job.supportsBilingual && job.supports(.bilingual))
        #expect(job.total == 28)
        job.start()
        try await finish(job)
        #expect(job.phase == .translated(failed: 0))
        #expect(fake.calls.count == 10)   // the text repeated on every page (3 paragraphs, 3 bullets) is asked once; 4 headings differ
        let output = try job.save(.translation)
        #expect(output.lastPathComponent == "contract.zh-Hans.md")
        let text = try String(contentsOf: output, encoding: .utf8)
        #expect(text.hasPrefix("<a id=\"page-1\"></a>\n\n**— 1 —**\n\n# 译Delivery and payment\n\n"))
        #expect(text.contains("- 译Inspect the consignment on arrival.\n\n"))
        #expect(text.contains("**— 4 —**"))
        #expect(try Data(contentsOf: source) == before)

        let bilingual = try job.save(.bilingual)
        #expect(bilingual.lastPathComponent == "contract.zh-Hans.bilingual.md" || bilingual.lastPathComponent == "contract.zh-Hans.对照.md")
        let both = try String(contentsOf: bilingual, encoding: .utf8)
        #expect(both.contains("# Delivery and payment\n\n# 译Delivery and payment"))
        // Nothing is overwritten: the translation saved again gets a number.
        #expect(try job.save(.translation).lastPathComponent == "contract.zh-Hans 2.md")
        #expect(try Data(contentsOf: source) == before)
    }

    @Test func theTargetLanguageNamesTheOutputAndChineseSourceGoesToEnglish() async throws {
        let source = try PDFFixture.copy("chrome-chinese.pdf")
        let job = try makeJob(source)
        #expect(job.detectedSourceCode != nil)
        job.setTarget("en")
        job.start()
        try await finish(job)
        #expect(try job.save(.translation).lastPathComponent == "chrome-chinese.en.md")
    }

    @Test func savedProgressMakesTheSameFileReadyToSaveAgain() async throws {
        let store = PDFFixture.tempDirectory()
        let source = try PDFFixture.copy("cups-text.pdf")
        let first = try makeJob(source, store: store)
        first.start()
        try await finish(first)
        #expect(first.phase == .translated(failed: 0))
        first.finish()   // not saved: progress is kept
        let second = try makeJob(source, store: store)
        #expect(second.phase == .translated(failed: 0) && second.resumedFromSavedProgress == 3)
        #expect(try String(contentsOf: second.save(.translation), encoding: .utf8).contains("译Second paragraph of the file."))
    }

    @Test func refusedFilesSayWhyWhenTheyAreLoaded() throws {
        #expect(throws: DocumentError.scannedPDF) { _ = try makeJob(PDFFixture.url("cups-scan.pdf")) }
        #expect(throws: DocumentError.encryptedPDF) { _ = try makeJob(PDFFixture.url("quartz-locked.pdf")) }
        #expect(throws: DocumentError.copyRestrictedPDF) { _ = try makeJob(PDFFixture.url("quartz-no-copying.pdf")) }
    }

    @Test func pdfIsInTheSupportedFormatsAndNamesMarkdownAsItsOutput() {
        #expect(DocumentFormat(fileExtension: "PDF") == .pdf && DocumentFormat.supportedExtensions.contains("pdf"))
        #expect(DocumentFormat.pdf.outputExtension == "md" && DocumentFormat.docx.outputExtension == nil)
        let url = DocumentOutput.candidateURL(for: URL(fileURLWithPath: "/tmp/a b.pdf"), targetCode: "zh-Hans", number: 2, fileExtension: "md")
        #expect(url.lastPathComponent == "a b.zh-Hans 2.md")
    }
}
