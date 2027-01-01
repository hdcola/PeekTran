import Foundation
import Testing
@testable import PeekTranCore

/// Answers "T(<text>)"; can fail chosen texts, count calls, or fail N times first.
private final class FakeTranslator: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var failing: Set<String> = []
    var failAll = false
    var transform: (@Sendable (String) -> String)?
    var failuresBeforeSuccess = 0
    var calls: [String] { lock.withLock { stored } }

    func translate(_ request: TranslationRequest) async throws -> String {
        let shouldFail: Bool = lock.withLock {
            stored.append(request.text)
            if failuresBeforeSuccess > 0 { failuresBeforeSuccess -= 1; return true }
            return false
        }
        if shouldFail { throw TranslationError.http(429) }
        if failAll || failing.contains(request.text) { throw TranslationError.notConfigured }
        return transform?(request.text) ?? "T(\(request.text))"
    }
}

private final class TruncatingOnce: TextTranslator, @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    func translate(_ request: TranslationRequest) async throws -> String {
        let isFirst = lock.withLock { defer { first = false }; return first }
        if isFirst { throw TranslationError.truncated }
        return "完成"
    }
}

private struct Provider: TextTranslatorProvider {
    let translator: FakeTranslator
    func makeTranslator() throws -> TextTranslator { translator }
}

private func tempDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-doc-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func joined(_ segments: [DocumentSegment]) -> String {
    DocumentAssembler.assemble(segments, translations: [:])
}

@Suite struct DocumentParserTests {
    @Test func plainTextRoundTripsAndKeepsLayout() {
        let text = "Title\n\n- first item\n- second item\n\n12345\nLast line.\n"
        let segments = DocumentParser.parse(text, format: .plainText)
        #expect(joined(segments) == text)
        // The list markers are layout; numbers alone are not sent to a backend.
        #expect(segments.filter(\.isTranslatable).map(\.body) == ["Title", "first item", "second item", "Last line."])
    }

    @Test func markdownRoundTripsWithoutTranslating() {
        let text = """
        ---
        title: Hello
        ---

        # Heading One

        A paragraph of text.

        > quoted words

        - item one
        - [ ] task two
          1. nested thing

        ```swift
        let greeting = "do not translate"
        ```

        | Name | Qty |
        | --- | --- |
        | Apple | 3 |

        ---
        [ref]: https://example.com/page
        <div>html block</div>

        """
        #expect(joined(DocumentParser.parse(text, format: .markdown)) == text)
    }

    @Test func markdownSendsOnlyProseToTheBackend() {
        let text = """
        ---
        title: Hello
        ---
        # Heading One
        Some prose here.
        ```
        code line
        ```
            indented code
        | Name | Qty |
        | --- | --- |
        | Apple | 3 |
        ***
        [ref]: https://example.com
        - list item
        > quote text
        """
        let bodies = DocumentParser.parse(text, format: .markdown).filter(\.isTranslatable).map(\.body)
        #expect(bodies == ["Heading One", "Some prose here.", "Name", "Qty", "Apple", "list item", "quote text"])
    }

    @Test func markdownJoinsAWrappedParagraphIntoOneLine() {
        let segments = DocumentParser.parse("first part of\nthe sentence\n\nnext", format: .markdown)
        #expect(segments.filter(\.isTranslatable).map(\.body) == ["first part of the sentence", "next"])
    }

    @Test func headingKeepsItsMarkerAndClosingHashes() {
        let segments = DocumentParser.parse("## Title ##", format: .markdown)
        let out = DocumentAssembler.assemble(segments, translations: [0: "标题"])
        #expect(out == "## 标题 ##")
    }

    @Test func translationsReplaceOnlyTheTextAndKeepPrefixes() {
        let segments = DocumentParser.parse("- hello\n> world\n| aa | bb |\n| - | - |\n| cc | dd |", format: .markdown)
        var translations: [Int: String] = [:]
        for (i, s) in segments.enumerated() where s.isTranslatable { translations[i] = "T(\(s.body))" }
        let out = DocumentAssembler.assemble(segments, translations: translations)
        #expect(out == "- T(hello)\n> T(world)\n| T(aa) | T(bb) |\n| - | - |\n| T(cc) | T(dd) |")
    }

    @Test func bilingualRepeatsParagraphsButNotTableCells() {
        let segments = DocumentParser.parse("hello\n\n| aa | bb |\n| - | - |\n| cc | dd |", format: .markdown)
        var translations: [Int: String] = [:]
        for (i, s) in segments.enumerated() where s.isTranslatable { translations[i] = "T(\(s.body))" }
        let out = DocumentAssembler.assemble(segments, translations: translations, bilingual: true)
        #expect(out == "hello\n\nT(hello)\n\n| T(aa) | T(bb) |\n| - | - |\n| T(cc) | T(dd) |")
    }

    @Test func lineEndingsAreRestored() {
        let (text, crlf) = DocumentText.normalized("a\r\nb\r\n")
        #expect(text == "a\nb\n" && crlf)
        #expect(DocumentText.restoringLineEndings(text, crlf: crlf) == "a\r\nb\r\n")
    }

    @Test func protectedTextIsRecognisedAndChecked() {
        let source = "Run `swift build` and see https://example.com/docs."
        #expect(DocumentSegmentTranslator.preservesProtectedText(source: source, translation: "运行 `swift build`，见 https://example.com/docs。"))
        #expect(!DocumentSegmentTranslator.preservesProtectedText(source: source, translation: "运行 swift build，见 https://example.com/docs。"))
        #expect(!DocumentSegmentTranslator.preservesProtectedText(source: source, translation: "运行 `swift build`，见 example.com"))
    }

    @Test func splitsAParagraphAtLinkImageAndReferenceSyntax() {
        typealias P = InlineMarkdown.Part
        #expect(InlineMarkdown.split("See the [project page](https://example.com/docs) now.") == [
            P.text("See the "), .syntax("["), .text("project page"), .syntax("](https://example.com/docs)"), .text(" now.")])
        #expect(InlineMarkdown.split("![Architecture diagram](img/a(1).png \"Title\")") == [
            P.syntax("!["), .text("Architecture diagram"), .syntax("](img/a(1).png \"Title\")")])
        #expect(InlineMarkdown.split("Read [the guide][guide-1] and [other][] first[^2].") == [
            P.text("Read "), .syntax("["), .text("the guide"), .syntax("][guide-1]"), .text(" and "), .syntax("["), .text("other"),
            .syntax("][]"), .text(" first"), .syntax("[^2]"), .text(".")])
        #expect(InlineMarkdown.split("No links here, just `a [b] c`.") == [P.text("No links here, just `a [b] c`.")])
        // The pieces always add up to the original.
        let text = "A [link **bold**](u) and ![i](p) then [x][y] ![z][w] [^n] ] ["
        #expect(InlineMarkdown.split(text).map { part -> String in
            switch part { case .text(let t), .syntax(let t): return t }
        }.joined() == text)
    }

    @Test func looksRunawayCatchesShortAnswersAndAssistantTalk() {
        #expect(DocumentSegmentTranslator.looksRunaway(source: "Planned", translation: "Planned 本身已是英文，若需翻译成中文：计划的，已安排的意思。"))
        #expect(DocumentSegmentTranslator.looksRunaway(source: "notes", translation: "Hi! I'm Qwen, an AI assistant."))
        #expect(DocumentSegmentTranslator.looksRunaway(source: "Planned", translation: "计划中\n\n说明：这个词的意思是"))
        #expect(DocumentSegmentTranslator.looksRunaway(source: "Planned", translation: "**计划中**"))
        #expect(!DocumentSegmentTranslator.looksRunaway(source: "Planned", translation: "计划中"))
        #expect(!DocumentSegmentTranslator.looksRunaway(source: "基本支持", translation: "Basic support"))
        // A short word repeated beside its translation is wrong but harmless, never a rejection.
        #expect(!DocumentSegmentTranslator.looksRunaway(source: "No", translation: "No，不"))
        #expect(!DocumentSegmentTranslator.looksRunaway(source: "Done", translation: "Done 完成"))
        // The assistant talk is only suspect if it was not already in the text.
        #expect(!DocumentSegmentTranslator.looksRunaway(source: "What is a language model?", translation: "什么是语言模型 (language model)？"))
    }

    @Test func formatsAreChosenByExtension() {
        #expect(DocumentFormat(fileExtension: "MD") == .markdown)
        #expect(DocumentFormat(fileExtension: "txt") == .plainText)
        #expect(DocumentFormat(fileExtension: "DOCX") == .docx)
        #expect(DocumentFormat(fileExtension: "PDF") == .pdf)
        #expect(DocumentFormat(fileExtension: "rtf") == nil)
    }
}

@MainActor
@Suite struct DocumentRunnerTests {
    private func run(
        _ text: String, _ fake: FakeTranslator, store: DocumentJobStore? = nil, concurrency: Int = 1
    ) async throws -> (DocumentTranslationRunner.Outcome, [Int: String], [DocumentSegment]) {
        let segments = DocumentParser.parse(text, format: .markdown)
        var translations: [Int: String] = [:]
        let outcome = try await DocumentTranslationRunner.run(
            segments: segments, translator: fake, sourceCode: "en", targetCode: "zh-CN", backendIdentity: "test",
            store: store, maxConcurrency: concurrency, retryDelay: 0
        ) { update in
            if let text = update.translation { for i in update.indices { translations[i] = text } }
        }
        return (outcome, translations, segments)
    }

    @Test func translatesEverySegmentInItsOwnPlaceEvenWhenConcurrent() async throws {
        let text = (1...12).map { "Paragraph number \($0)." }.joined(separator: "\n\n")
        let fake = FakeTranslator()
        fake.transform = { "T(\($0))" }
        let (outcome, translations, segments) = try await run(text, fake, concurrency: 3)
        #expect(outcome.translated == 12 && outcome.failed == 0)
        let out = DocumentAssembler.assemble(segments, translations: translations)
        #expect(out == (1...12).map { "T(Paragraph number \($0).)" }.joined(separator: "\n\n"))
    }

    @Test func repeatedTextIsTranslatedOnce() async throws {
        let fake = FakeTranslator()
        let (outcome, translations, _) = try await run("Same.\n\nSame.\n\nOther.", fake)
        #expect(fake.calls.sorted() == ["Other.", "Same."])
        #expect(outcome.translated == 3 && translations.count == 3)
    }

    @Test func aFailedSegmentKeepsItsOriginalAndTheRestGoOn() async throws {
        let fake = FakeTranslator()
        fake.failing = ["bad one"]
        let (outcome, translations, segments) = try await run("good one\n\nbad one\n\nlast one", fake)
        #expect(outcome.failed == 1 && outcome.translated == 2 && outcome.firstFailure != nil)
        #expect(DocumentAssembler.assemble(segments, translations: translations) == "T(good one)\n\nbad one\n\nT(last one)")
    }

    @Test func stopsAfterThreeFailuresInARowAndKeepsWhatItHas() async throws {
        let fake = FakeTranslator()
        fake.failing = ["b", "c", "d"]
        let text = ["a", "b", "c", "d", "e", "f"].map { "word \($0)" }.joined(separator: "\n\n")
        fake.failing = Set(["b", "c", "d"].map { "word \($0)" })
        let (outcome, translations, _) = try await run(text, fake)
        #expect(outcome.stoppedEarly && outcome.skipped == 2 && outcome.failed == 3)
        #expect(translations.count == 1)
        #expect(fake.calls.count == 4)
    }

    @Test func aBusyServiceIsRetried() async throws {
        let fake = FakeTranslator()
        fake.failuresBeforeSuccess = 2
        let (outcome, translations, _) = try await run("hello there", fake)
        #expect(outcome.translated == 1 && outcome.failed == 0 && translations.count == 1)
        #expect(fake.calls.count == 3)
    }

    @Test func aBackendThatDropsAURLIsGivenTheTextWithTheURLCutOut() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0.contains("https://") ? "no link here" : "T(\($0))" }
        let (outcome, translations, segments) = try await run("See https://example.com/x for more.", fake)
        #expect(outcome.failed == 0)
        #expect(fake.calls.count == 3)
        #expect(DocumentAssembler.assemble(segments, translations: translations) == "T(See)https://example.com/xT(for more.)")
    }

    /// Mimics Apple Translation: any `(`, `!` or `[` it is given comes back full-width, and
    /// it would drop a reference label — so none of them may reach it.
    private func appleLike() -> FakeTranslator {
        let fake = FakeTranslator()
        fake.transform = { text in
            let mangled = text.replacingOccurrences(of: "(", with: "（").replacingOccurrences(of: ")", with: "）")
                .replacingOccurrences(of: "!", with: "！").replacingOccurrences(of: "[", with: "［").replacingOccurrences(of: "]", with: "］")
            return "译" + mangled
        }
        return fake
    }

    @Test func linkImageAndReferenceSyntaxNeverReachesTheBackend() async throws {
        let fake = appleLike()
        let text = "Open the [project page](https://example.com/docs) and ![Architecture diagram](img/a.png), then the [API reference][api-docs] page."
        let (outcome, translations, segments) = try await run(text, fake)
        #expect(outcome.failed == 0)
        // The paragraph goes whole first; the mangled answer is refused and the syntax is cut out.
        #expect(fake.calls.first?.contains("[project page](https://example.com/docs)") == true)
        let afterWhole = fake.calls.dropFirst()
        #expect(!afterWhole.isEmpty && afterWhole.allSatisfy { !$0.contains("[") && !$0.contains("]") && !$0.contains("(") && !$0.contains("https") && !$0.contains("api-docs") })
        #expect(DocumentAssembler.assemble(segments, translations: translations)
            == "译Open the[译project page](https://example.com/docs)译and![译Architecture diagram](img/a.png)译, then the[译API reference][api-docs]译page.")
    }

    @Test func aBackendThatKeepsMarkdownGetsTheWholeParagraphInOneRequest() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0.replacingOccurrences(of: "See the", with: "参见").replacingOccurrences(of: "for details.", with: "了解详情。") }
        let text = "See the [project page](https://example.com/docs) for details."
        let (outcome, translations, segments) = try await run(text, fake)
        #expect(outcome.failed == 0 && fake.calls == [text])
        #expect(DocumentAssembler.assemble(segments, translations: translations) == "参见 [project page](https://example.com/docs) 了解详情。")
    }

    @Test func aWordAddedToTheTranslationIsRejected() async throws {
        let fake = FakeTranslator()
        fake.transform = { _ in "Response基本支持" }
        let (outcome, translations, _) = try await run("| basic support |\n|---|\n| x |", fake)
        #expect(outcome.failed >= 1 && translations.values.allSatisfy { $0 != "Response基本支持" })
        #expect(DocumentSegmentTranslator.hasStrayLatin(source: "basic support", translation: "Response基本支持", targetCode: "zh-CN"))
        #expect(!DocumentSegmentTranslator.hasStrayLatin(source: "Use the API with Markdown", translation: "使用 API 和 Markdown", targetCode: "zh-CN"))
        #expect(!DocumentSegmentTranslator.hasStrayLatin(source: "basic support", translation: "support de base", targetCode: "fr-FR"))
    }

    @Test func aLowercaseWordGivenBackIsAskedAgainWithACapital() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0 == "done" ? "done" : "完成" }
        let (outcome, translations, _) = try await run("| done |\n|---|\n| x |", fake)
        #expect(fake.calls.filter { $0 == "done" || $0 == "Done" } == ["done", "Done"])
        #expect(outcome.failed == 0 && translations.values.contains("完成"))
    }

    @Test func aShortLabelIsAskedAsACellWhenOtherFormsAreRejected() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0.hasPrefix("|") ? "| 待定 |" : "The user sent a word that appears to be a status." }
        let text = try await DocumentSegmentTranslator.translate("pending", translator: fake, sourceCode: "en", targetCode: "zh-CN")
        #expect(text == "待定")
        #expect(fake.calls == ["pending", "Pending", "| Pending |"])
    }

    @Test func aShortLabelThatRunsOnIsAskedAgain() async throws {
        let fake = TruncatingOnce()
        let text = try await DocumentSegmentTranslator.translate("Done", translator: fake, sourceCode: "en", targetCode: "zh-CN")
        #expect(text == "完成")
    }

    @Test func aWordThatStaysUntranslatedCountsAsFailed() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0 }
        let (outcome, translations, _) = try await run("| done |\n|---|\n| x |", fake)
        #expect(outcome.failed >= 1 && translations.values.allSatisfy { $0 != "done" })
    }

    @Test func namesCodeAndAbbreviationsMayComeBackUnchanged() {
        for word in ["Markdown", "DOCX", "iPhone", "v2", "npm", "json", "a.b", "42"] {
            #expect(!DocumentSegmentTranslator.isUntranslatedEcho(source: word, translation: word, targetCode: "zh-CN"), "\(word)")
        }
        #expect(DocumentSegmentTranslator.isUntranslatedEcho(source: "done", translation: "Done.", targetCode: "zh-CN"))
        #expect(DocumentSegmentTranslator.isUntranslatedEcho(source: "planned", translation: "planned → 计划的", targetCode: "zh-CN"))
        #expect(!DocumentSegmentTranslator.isUntranslatedEcho(source: "planned", translation: "已计划", targetCode: "zh-CN"))
        #expect(!DocumentSegmentTranslator.isUntranslatedEcho(source: "hotel", translation: "hotel", targetCode: "fr-FR"))
    }

    @Test func aSingleLetterIsKeptAndNeverSentToTheBackend() async throws {
        let fake = FakeTranslator()
        let (outcome, translations, segments) = try await run("| A | B |\n|---|---|\n| x | Yes |", fake)
        #expect(!fake.calls.contains("A") && !fake.calls.contains("B") && !fake.calls.contains("x"))
        #expect(fake.calls.contains("Yes") && outcome.failed == 0)
        let out = DocumentAssembler.assemble(segments, translations: translations)
        #expect(out.contains("| A | B |") && out.contains("| x |"))
    }

    @Test func linksInTableCellsAndListsKeepTheirSyntax() async throws {
        let fake = appleLike()
        let text = "| Name | Link |\n| - | - |\n| Docs | [docs](https://example.com/d) |\n\n- see [guide][g]"
        let (outcome, translations, segments) = try await run(text, fake)
        #expect(outcome.failed == 0)
        let out = DocumentAssembler.assemble(segments, translations: translations)
        #expect(out.contains("| 译Docs | [译docs](https://example.com/d) |"))
        #expect(out.hasSuffix("- 译see[译guide][g]") || out.hasSuffix("- 译see [译guide][g]"))
    }

    @Test func spacesAroundALinkAreKeptForSpacedLanguagesAndDroppedForChinese() async throws {
        let fake = FakeTranslator()
        fake.transform = { "<译\($0)>" }
        let segments = DocumentParser.parse("go to [the docs](https://example.com/d) now", format: .markdown)
        func translate(_ target: String) async throws -> String {
            try await DocumentSegmentTranslator.translate("go to [the docs](https://example.com/d) now", translator: fake, sourceCode: "en", targetCode: target)
        }
        #expect(segments.count == 1)
        #expect(try await translate("fr-FR") == "<译go to> [<译the docs>](https://example.com/d) <译now>")
        #expect(try await translate("zh-CN") == "<译go to>[<译the docs>](https://example.com/d)<译now>")
    }

    @Test func aBackendThatChangesACodeSpanGetsTheSentenceAgainWithTheCodeCutOut() async throws {
        let fake = FakeTranslator()
        // Mangles backticks and URLs whenever it sees them.
        fake.transform = { text in
            (text.contains("`") || text.contains("https://")) ? "已改动" : "T(\(text))"
        }
        let (outcome, translations, segments) = try await run("- Use `swift build` and visit https://example.com/x today.", fake)
        #expect(outcome.failed == 0)
        // The target is Chinese: no spaces are kept around the cut-out pieces.
        #expect(DocumentAssembler.assemble(segments, translations: translations)
            == "- T(Use)`swift build`T(and visit)https://example.com/xT(today.)")
    }

    @Test func footnoteDefinitionsAreTranslatedButLinkDefinitionsAreNot() {
        let bodies = DocumentParser.parse("[^1]: The manual is long.\n[ref]: https://example.com/a", format: .markdown)
            .filter(\.isTranslatable).map(\.body)
        #expect(bodies == ["The manual is long."])
    }

    /// The cases the third test round found: honest answers a chat model gives for
    /// the yn.md and shortcells.md documents, repeating the English word beside it.
    @Test func honestShortAndRepeatedAnswersAreNeverRejected() async throws {
        let answers: [String: String] = [
            "Yes": "是的", "No": "不。", "Done": "Done 完成", "OK": "好的", "Pending": "待定", "Failed": "失败", "N/A": "不适用",
            "Answer": "回答", "Verdict": "裁定", "Note": "注意",
            "Some quick answers that must be translated, not explained.": "一些必须被翻译而不是被解释的快速回答。",
            "A paragraph with a single word answer inline: the result was Yes, confirmed.": "一段带有单个词回答的段落：结果是 Yes，已确认。",
            "Closing paragraph, plain text to translate.": "结尾段，待翻译的纯文本。",
        ]
        let fake = FakeTranslator()
        fake.transform = { answers[$0] ?? "未知" }
        let text = """
        # Short Cells

        Some quick answers that must be translated, not explained.

        | Answer | Verdict | Note |
        |--------|---------|--------|
        | Yes | Done | OK |
        | No | Pending | — |
        | 42 | Failed | N/A |

        A paragraph with a single word answer inline: the result was Yes, confirmed.

        Closing paragraph, plain text to translate.
        """
        let (outcome, translations, segments) = try await run(text, fake)
        #expect(outcome.failed == 0 && !outcome.stoppedEarly)
        let out = DocumentAssembler.assemble(segments, translations: translations)
        #expect(out.contains("| 是的 | Done 完成 | 好的 |") && out.contains("| 不。 | 待定 | — |"))
        // The same through a yes/no table of its own.
        let (yn, ynTranslations, ynSegments) = try await run("| Yes | No |\n|---|---|", fake)
        #expect(yn.failed == 0)
        #expect(DocumentAssembler.assemble(ynSegments, translations: ynTranslations) == "| 是的 | 不。 |\n|---|---|")
    }

    @Test func rejectedAnswersDoNotStopTheRunButABrokenBackendDoes() async throws {
        // Ten paragraphs the checks reject, then good ones: the run goes through all of them.
        let rejecting = FakeTranslator()
        rejecting.transform = { text in text.lowercased().contains("bad") ? "Hi! I'm Qwen, an AI assistant." : "T(\(text))" }
        let text = ((1...10).map { "bad \($0)" } + ["good one", "good two"]).joined(separator: "\n\n")
        let (outcome, translations, segments) = try await run(text, rejecting)
        #expect(outcome.failed == 10 && outcome.translated == 2 && !outcome.stoppedEarly)
        #expect(DocumentAssembler.assemble(segments, translations: translations).hasSuffix("T(good one)\n\nT(good two)"))
        // A backend that errors three times in a row still stops it.
        let broken = FakeTranslator()
        broken.failAll = true
        let (stopped, _, _) = try await run(text, broken)
        #expect(stopped.stoppedEarly)
    }

    /// What the real qwen endpoint answered for "No" (third test round): reasoning, a colon, a blank line, the translation.
    @Test func aThinkingModelsAnswerEndingInTheTranslationIsAccepted() async throws {
        let fake = FakeTranslator()
        fake.transform = { text in
            switch text {
            case "No": return "The user sent \"No\" — that's a single word, likely already in English. Translating to Simplified Chinese:\n\n不"
            case "Done": return "The user wants me to translate \"Done\". It means finished.\n\n**完成**\n\nIs there anything else I can help with?"
            default: return "T(\(text))"
            }
        }
        let (outcome, translations, segments) = try await run("| Verdict |\n|---|\n| No |\n| Done |", fake)
        #expect(DocumentAssembler.assemble(segments, translations: translations).contains("| 不 |"))
        // The second answer is not "preamble: translation": it is rejected, as before.
        #expect(outcome.failed == 1 && DocumentAssembler.assemble(segments, translations: translations).contains("| Done |"))
    }

    @Test func tailsAreOnlyTakenFromAColonIntroducedShortLine() {
        let extract = DocumentSegmentTranslator.translationAfterPreamble
        #expect(extract("No", "Translating to Simplified Chinese:\n\n不") == "不")
        #expect(extract("No", "分析一下这个词：\n\n“不”") == "不")
        // No colon before the blank line: could be an explanation after the translation.
        #expect(extract("No", "不\n\n(Note: \"No\" is a negative word.)") == nil)
        // A chatty or multi-line tail is not a translation.
        #expect(extract("Done", "Thinking about it:\n\n已完成！请问还有什么我可以帮助您的吗？") == nil)
        #expect(extract("Done", "Thinking about it:\n\n完成\n另外还有说明") == nil)
        #expect(extract("Done", "Here is the thing:\n\nHi! I'm Qwen, an AI assistant.") == nil)
        #expect(extract("No", "no blank line here: 不") == nil)
    }

    @Test func aShortLabelAnsweredWithAnExplanationIsRetriedThenKept() async throws {
        let fake = FakeTranslator()
        fake.transform = { $0 == "Planned" ? "Planned 本身已是英文，若需翻译成中文：计划的。" : "T(\($0))" }
        let (outcome, translations, segments) = try await run("| Status |\n| - |\n| Planned |", fake)
        #expect(outcome.failed == 1 && fake.calls.filter { $0 == "Planned" }.count == 2)
        #expect(DocumentAssembler.assemble(segments, translations: translations) == "| T(Status) |\n| - |\n| Planned |")
    }

    @Test func aShortLabelThatIsAnsweredWellTheSecondTimeIsAccepted() async throws {
        let fake = FakeTranslator()
        let attempts = NSLock()
        nonisolated(unsafe) var count = 0
        fake.transform = { _ in
            attempts.withLock { count += 1; return count == 1 ? "Hi! I'm Qwen, an AI assistant." : "计划中" }
        }
        let (outcome, translations, _) = try await run("Planned", fake)
        #expect(outcome.failed == 0 && translations.values.first == "计划中")
    }

    @Test func cancellingThrowsAndKeepsSavedSegments() async throws {
        let store = DocumentJobStore(root: tempDirectory(), identity: "cancel", sourceName: "x.md")
        final class Gate: @unchecked Sendable { var task: Task<Void, Never>? }
        let fake = FakeTranslator()
        let segments = DocumentParser.parse("one\n\ntwo\n\nthree", format: .markdown)
        let task = Task { @MainActor in
            try await DocumentTranslationRunner.run(
                segments: segments, translator: fake, sourceCode: "en", targetCode: "zh-CN", backendIdentity: "b", store: store
            ) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(store.count >= 1 && store.count < 3)
    }

    @Test func savedProgressIsNotTranslatedAgainAndABackendChangeIgnoresIt() async throws {
        let root = tempDirectory()
        let first = DocumentJobStore(root: root, identity: "doc", sourceName: "x.md")
        _ = try await run("alpha\n\nbeta", FakeTranslator(), store: first)
        #expect(first.count == 2)

        let resumed = DocumentJobStore(root: root, identity: "doc", sourceName: "x.md")
        #expect(resumed.count == 2)
        let fake = FakeTranslator()
        let (outcome, _, _) = try await run("alpha\n\nbeta", fake, store: resumed)
        #expect(fake.calls.isEmpty && outcome.fromCache == 2)

        // Another backend identity is another cache key.
        let segments = DocumentParser.parse("alpha", format: .markdown)
        let other = FakeTranslator()
        _ = try await DocumentTranslationRunner.run(
            segments: segments, translator: other, sourceCode: "en", targetCode: "zh-CN", backendIdentity: "another",
            store: resumed, retryDelay: 0) { _ in }
        #expect(other.calls == ["alpha"])
    }
}

@Suite struct DocumentStoreTests {
    @Test func deleteRemovesTheFolderAndPurgeRemovesOldOnes() throws {
        let root = tempDirectory()
        let old = DocumentJobStore(root: root, identity: "old", sourceName: "old.md")
        old.store(key: "k", translation: "v")
        let fresh = DocumentJobStore(root: root, identity: "fresh", sourceName: "fresh.md")
        fresh.store(key: "k", translation: "v")
        // Age the old folder past the retention.
        let past = Date().addingTimeInterval(-8 * 24 * 3600)
        for url in [old.directory] + (try FileManager.default.contentsOfDirectory(at: old.directory, includingPropertiesForKeys: nil)) {
            try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        }
        #expect(DocumentJobStore.purgeExpired(root: root) == 1)
        #expect(!FileManager.default.fileExists(atPath: old.directory.path))
        #expect(FileManager.default.fileExists(atPath: fresh.directory.path))
        fresh.delete()
        #expect(!FileManager.default.fileExists(atPath: fresh.directory.path))
    }

    @Test func folderAndFilesArePrivate() throws {
        let store = DocumentJobStore(root: tempDirectory(), identity: "perm", sourceName: "x.md")
        store.store(key: "k", translation: "v")
        let mode = { (url: URL) in (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0 }
        #expect(try mode(store.directory) == 0o700)
        #expect(try mode(store.directory.appendingPathComponent("translations.jsonl")) == 0o600)
    }

    @Test func aTruncatedLastLineIsIgnored() throws {
        let root = tempDirectory()
        let store = DocumentJobStore(root: root, identity: "cut", sourceName: "x.md")
        store.store(key: "a", translation: "1")
        let handle = try FileHandle(forWritingTo: store.directory.appendingPathComponent("translations.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"k\":\"b\",\"t\":\"hal".utf8))
        try handle.close()
        let reloaded = DocumentJobStore(root: root, identity: "cut", sourceName: "x.md")
        #expect(reloaded.lookup("a") == "1" && reloaded.lookup("b") == nil)
    }
}

@Suite struct DocumentUnsavedListTests {
    private func details(_ path: String) -> DocumentJobStore.Details {
        .init(sourcePath: path, sourceCode: "en", targetCode: "zh-Hans", backendIdentity: "b")
    }

    @Test func listsFoldersWithTranslationsNewestFirst() throws {
        let root = tempDirectory()
        let a = DocumentJobStore(root: root, identity: "a", sourceName: "a.md", details: details("/tmp/a.md"))
        a.store(key: "1", translation: "x")
        a.store(key: "2", translation: "y")
        let b = DocumentJobStore(root: root, identity: "b", sourceName: "b.md", details: details("/tmp/b.md"))
        b.store(key: "1", translation: "x")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: a.directory.appendingPathComponent("translations.jsonl").path)
        let list = DocumentJobStore.listSavedProgress(root: root)
        #expect(list.map(\.sourceName) == ["b.md", "a.md"])
        #expect(list.last?.translatedCount == 2)
        #expect(list.last?.targetCode == "zh-Hans" && list.last?.backendIdentity == "b")
    }

    @Test func folderWithoutTranslationsOrWithOldManifestIsHandled() throws {
        let root = tempDirectory()
        // An older manifest has no location: listed, but it cannot be recovered.
        let old = DocumentJobStore(root: root, identity: "old", sourceName: "old.md")
        old.store(key: "1", translation: "x")
        let item = try #require(DocumentJobStore.listSavedProgress(root: root).first)
        #expect(item.sourcePath == nil && !item.canRecover)
        // A folder that only has a manifest (nothing translated) is not listed.
        try FileManager.default.removeItem(at: old.directory.appendingPathComponent("translations.jsonl"))
        #expect(DocumentJobStore.listSavedProgress(root: root).isEmpty)
    }

    @Test func discardRemovesOnlyThatFolder() throws {
        let root = tempDirectory()
        let a = DocumentJobStore(root: root, identity: "a", sourceName: "a.md", details: details("/tmp/a.md"))
        a.store(key: "1", translation: "x")
        let b = DocumentJobStore(root: root, identity: "b", sourceName: "b.md", details: details("/tmp/b.md"))
        b.store(key: "1", translation: "x")
        let item = try #require(DocumentJobStore.listSavedProgress(root: root).first { $0.sourceName == "a.md" })
        DocumentJobStore.discard(item, root: root)
        #expect(DocumentJobStore.listSavedProgress(root: root).map(\.sourceName) == ["b.md"])
        // A folder outside the root is never touched.
        let outside = DocumentJobStore.SavedProgress(
            folder: tempDirectory(), sourceName: "z", sourcePath: nil, targetCode: nil, backendIdentity: nil, translatedCount: 1, modified: Date())
        DocumentJobStore.discard(outside, root: root)
        #expect(FileManager.default.fileExists(atPath: outside.folder.path))
    }

    @Test func aJobThatStoppedMidwayIsListedAndRecoverableFromItsOriginal() async throws {
        let root = tempDirectory()
        let source = tempDirectory().appendingPathComponent("doc.md")
        try Data("Hello world.\n\nSecond paragraph.".utf8).write(to: source)
        let store = DocumentJobStore(
            root: root, identity: "x", sourceName: "doc.md",
            details: .init(sourcePath: source.path, targetCode: "zh-Hans", backendIdentity: "b"))
        store.store(key: "k", translation: "你好")
        let item = try #require(DocumentJobStore.listSavedProgress(root: root).first)
        #expect(item.canRecover && item.sourceURL == URL(fileURLWithPath: source.path))
        try FileManager.default.removeItem(at: source)
        #expect(!item.canRecover)
    }
}

@Suite struct DocumentOutputTests {
    @Test func nameBesideTheSourceNeverOverwrites() throws {
        let dir = tempDirectory()
        let source = dir.appendingPathComponent("report.md")
        try Data("x".utf8).write(to: source)
        let first = try DocumentOutput.writeBeside(source, targetCode: "zh-CN", data: Data("one".utf8))
        let second = try DocumentOutput.writeBeside(source, targetCode: "zh-CN", data: Data("two".utf8))
        #expect(first.lastPathComponent == "report.zh-Hans.md")
        #expect(second.lastPathComponent == "report.zh-Hans 2.md")
        #expect(try String(contentsOf: first, encoding: .utf8) == "one")
    }

    @Test func anUnwritableFolderIsReported() throws {
        let dir = tempDirectory()
        let source = dir.appendingPathComponent("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(throws: DocumentError.self) { try DocumentOutput.writeBeside(source, targetCode: "zh-CN", data: Data()) }
    }
}

@MainActor
@Suite struct DocumentJobTests {
    private func languages() -> LanguagePreferences { LanguagePreferences(defaults: makeTestDefaults()) }

    private func makeJob(
        _ fake: FakeTranslator, text: String, name: String = "doc.md", root: URL? = nil, dir: URL? = nil,
        target: String? = nil, last: String? = nil
    ) throws -> (DocumentTranslationJob, URL) {
        let dir = dir ?? tempDirectory()
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        let job = try DocumentTranslationJob(
            sourceURL: url, provider: Provider(translator: fake), languages: languages(),
            targetOverrideCode: target, lastTargetCode: last,
            backendIdentity: "test", maxConcurrency: 1, storeRoot: root ?? tempDirectory(), retryDelay: 0)
        return (job, dir)
    }

    private func finish(_ job: DocumentTranslationJob) async {
        job.start()
        for _ in 0..<500 where job.isRunning { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private static let english = "# Hello world\n\nThis is a short paragraph about cats.\n"

    @Test func backgroundLoadMakesTheSameJob() async throws {
        let dir = tempDirectory()
        let url = dir.appendingPathComponent("doc.md")
        try Data(Self.english.utf8).write(to: url)
        let job = try await DocumentTranslationJob.load(
            sourceURL: url, provider: Provider(translator: FakeTranslator()), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: tempDirectory(), retryDelay: 0)
        #expect(job.phase == .idle)
        #expect(job.total == 2)
    }

    @Test func backgroundLoadReportsUnreadableFiles() async throws {
        let url = tempDirectory().appendingPathComponent("bad.pdf")
        try Data("not a pdf".utf8).write(to: url)
        await #expect(throws: DocumentError.self) {
            _ = try await DocumentTranslationJob.load(
                sourceURL: url, provider: Provider(translator: FakeTranslator()), languages: languages(),
                backendIdentity: "test", maxConcurrency: 1, storeRoot: tempDirectory())
        }
    }

    @Test func cancellingABackgroundLoadThrowsCancellationAndLeavesNoProgress() async throws {
        let dir = tempDirectory()
        let url = dir.appendingPathComponent("doc.md")
        try Data(Self.english.utf8).write(to: url)
        let root = tempDirectory()
        let provider = Provider(translator: FakeTranslator())
        let prefs = languages()
        let task = Task { @MainActor in
            try await DocumentTranslationJob.load(
                sourceURL: url, provider: provider, languages: prefs, backendIdentity: "test", maxConcurrency: 1, storeRoot: root)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path))?.isEmpty ?? true)
    }

    @Test func aCancelledTaskStopsReadingAPDF() async throws {
        let pdf = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PDF/quartz-report.pdf")
        let task = Task.detached { try PDFTextReader.read(pdf) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func loadingAFileTranslatesNothingAndWritesNothing() throws {
        let fake = FakeTranslator()
        let (job, dir) = try makeJob(fake, text: Self.english)
        #expect(job.phase == .idle)
        #expect(job.sourceCode == "en" && job.targetCode == "zh-CN")
        #expect(fake.calls.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["doc.md"])
        #expect(!job.canSave)
    }

    @Test func aFinishedTranslationWritesNothingUntilSavedAndBothKindsCanBeSaved() async throws {
        let fake = FakeTranslator()
        let (job, dir) = try makeJob(fake, text: Self.english)
        await finish(job)
        #expect(job.phase == .translated(failed: 0))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["doc.md"])
        #expect(job.hasUnsavedTranslation)
        let calls = fake.calls.count

        let plain = try job.save(.translation)
        #expect(plain.lastPathComponent == "doc.zh-Hans.md")
        #expect(try String(contentsOf: plain, encoding: .utf8) == "# T(Hello world)\n\nT(This is a short paragraph about cats.)\n")
        #expect(!job.hasUnsavedTranslation)
        // The other kind is still there to be saved, and nothing is translated again.
        let both = try job.save(.bilingual)
        #expect(both.lastPathComponent == "doc.zh-Hans.\(String(localized: "bilingual")).md")
        #expect(try String(contentsOf: both, encoding: .utf8) == "# Hello world\n\n# T(Hello world)\n\nThis is a short paragraph about cats.\n\nT(This is a short paragraph about cats.)\n")
        #expect(fake.calls.count == calls)
        // Neither overwrites the other or the original; saving again takes the next free name.
        let again = try job.save(.translation)
        #expect(again.lastPathComponent == "doc.zh-Hans 2.md")
        #expect(try String(contentsOf: plain, encoding: .utf8).hasPrefix("# T(Hello world)"))
        #expect(try String(contentsOf: dir.appendingPathComponent("doc.md"), encoding: .utf8).hasPrefix("# Hello world"))
    }

    @Test func outputNamesFollowTheTargetLanguage() throws {
        let source = URL(fileURLWithPath: "/tmp/说明.md")
        #expect(DocumentOutput.candidateURL(for: source, targetCode: "en-US", number: 1).lastPathComponent == "说明.en.md")
        #expect(DocumentOutput.candidateURL(for: source, targetCode: "en", number: 2, kind: .bilingual).lastPathComponent == "说明.en.\(String(localized: "bilingual")) 2.md")
        #expect(DocumentOutput.candidateURL(for: source, targetCode: "zh-TW", number: 1).lastPathComponent == "说明.zh-Hant.md")
        #expect(DocumentOutput.candidateURL(for: source, targetCode: "ja-JP", number: 1).lastPathComponent == "说明.ja.md")
    }

    @Test func aReadOnlyFolderIsReportedSoTheAppCanAskWhere() async throws {
        let fake = FakeTranslator()
        let (job, dir) = try makeJob(fake, text: Self.english)
        await finish(job)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
        #expect(throws: DocumentError.self) { try job.save(.translation) }
        #expect(job.hasUnsavedTranslation)
        let elsewhere = tempDirectory().appendingPathComponent("chosen.md")
        try job.export(.bilingual, to: elsewhere)
        #expect(job.saved[.bilingual] == elsewhere && !job.hasUnsavedTranslation)
    }

    @Test func theTargetDefaultsToMyLanguageForForeignTextAndToTheLastChoiceOtherwise() {
        #expect(DocumentLanguages.defaultTarget(detected: "en", my: "zh-CN", foreign: "en-US", lastTarget: nil) == "zh-CN")
        #expect(DocumentLanguages.defaultTarget(detected: "fr", my: "zh-CN", foreign: "en-US", lastTarget: "ja-JP") == "zh-CN")
        // My language: first time English, then the last one chosen.
        #expect(DocumentLanguages.defaultTarget(detected: "zh-Hans", my: "zh-CN", foreign: "fr-FR", lastTarget: nil) == "en-US")
        #expect(DocumentLanguages.defaultTarget(detected: "zh", my: "zh-CN", foreign: "en-US", lastTarget: "ja-JP") == "ja-JP")
        // A last choice that is my own language is no help.
        #expect(DocumentLanguages.defaultTarget(detected: "zh", my: "zh-CN", foreign: "en-US", lastTarget: "zh-TW") == "en-US")
        // My language is English: the second language.
        #expect(DocumentLanguages.defaultTarget(detected: "en", my: "en-US", foreign: "de-DE", lastTarget: nil) == "de-DE")
        #expect(DocumentLanguages.catalogCode(for: "en") == "en-US" && DocumentLanguages.catalogCode(for: "zh-Hant") == "zh-TW")
    }

    @Test func aDocumentInMyLanguageGoesToEnglishFirstAndThenToTheLastChoice() throws {
        let text = "这是一份用中文写成的文档，需要翻译成别的语言。"
        let (first, _) = try makeJob(FakeTranslator(), text: text)
        #expect(first.sourceCode?.hasPrefix("zh") == true && first.targetCode == "en-US" && first.directionError == nil)
        let (again, _) = try makeJob(FakeTranslator(), text: text, last: "ja-JP")
        #expect(again.targetCode == "ja-JP")
    }

    @Test func changingTheDirectionDoesNotReuseAnotherDirectionsTranslation() async throws {
        let root = tempDirectory()
        let fake = FakeTranslator()
        let (job, _) = try makeJob(fake, text: Self.english, root: root)
        await finish(job)
        #expect(job.phase == .translated(failed: 0))
        job.setTarget("ja-JP")
        #expect(job.phase == .idle && job.done == 0 && !job.canSave && job.resumedFromSavedProgress == 0)
        let before = fake.calls.count
        await finish(job)
        #expect(fake.calls.count > before)   // translated again, into Japanese
        // Back to the first direction: its saved progress is found, nothing to translate.
        let calls = fake.calls.count
        job.setTarget("zh-CN")
        #expect(job.phase == .translated(failed: 0) && job.canSave && fake.calls.count == calls)
    }

    @Test func theSourceCanBeChosenAndTheSameLanguageCannotBeStarted() async throws {
        let fake = FakeTranslator()
        let (job, _) = try makeJob(fake, text: Self.english)
        job.setSource("de-DE")
        #expect(job.sourceCode == "de-DE" && job.detectedSourceCode == "en")
        job.setTarget("de-DE")
        #expect(job.directionError == .sameLanguage)
        await finish(job)
        if case .failed = job.phase {} else { Issue.record("phase \(job.phase)") }
        #expect(fake.calls.isEmpty)
        job.setSource(nil)
        #expect(job.sourceCode == "en" && job.directionError == nil)
    }

    @Test func aStoppedRunLeavesProgressAndThePlacedFileIsReadyToSaveOnceComplete() async throws {
        let root = tempDirectory()
        let text = "First good paragraph here.\n\nSecond one fails always.\n\nThird one fails too.\n\nFourth one fails as well.\n\nFifth paragraph is fine."
        let fake = FakeTranslator()
        fake.failing = ["Second one fails always.", "Third one fails too.", "Fourth one fails as well."]
        let (job, dir) = try makeJob(fake, text: text, root: root)
        await finish(job)
        guard case .stopped = job.phase else { Issue.record("phase \(job.phase)"); return }
        #expect(job.hasSavedProgress && job.canSave)

        // Same file again with a healthy backend: the saved paragraph is not translated again.
        let healthy = FakeTranslator()
        let again = try DocumentTranslationJob(
            sourceURL: dir.appendingPathComponent("doc.md"), provider: Provider(translator: healthy), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: root, retryDelay: 0)
        #expect(again.hasSavedProgress && again.phase == .idle && again.resumedFromSavedProgress == 1)
        await finish(again)
        #expect(again.phase == .translated(failed: 0))
        #expect(!healthy.calls.contains("First good paragraph here."))
        #expect(again.resumedFromSavedProgress == 1)
    }

    @Test func aTranslationThatWasNotSavedIsReadyWhenTheSameFileIsPutInAgain() async throws {
        let root = tempDirectory()
        let fake = FakeTranslator()
        let (job, dir) = try makeJob(fake, text: Self.english, root: root)
        await finish(job)
        job.finish()                       // window closed without saving: progress stays
        #expect(job.hasSavedProgress)
        let healthy = FakeTranslator()
        let again = try DocumentTranslationJob(
            sourceURL: dir.appendingPathComponent("doc.md"), provider: Provider(translator: healthy), languages: languages(),
            backendIdentity: "test", maxConcurrency: 1, storeRoot: root, retryDelay: 0)
        #expect(again.phase == .translated(failed: 0) && again.canSave)
        let saved = try again.save(.translation)
        #expect(try String(contentsOf: saved, encoding: .utf8).contains("T(Hello world)"))
        #expect(healthy.calls.isEmpty)
    }

    @Test func progressIsDeletedWhenTheWindowIsDoneOnlyIfSomethingWasSavedAndNothingFailed() async throws {
        let root = tempDirectory()
        let (saved, _) = try makeJob(FakeTranslator(), text: Self.english, root: root)
        await finish(saved)
        try saved.save(.translation)
        #expect(saved.hasSavedProgress)     // the other kind can still be saved while the window is open
        saved.finish()
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path))?.isEmpty == true)

        let root2 = tempDirectory()
        let (unsaved, _) = try makeJob(FakeTranslator(), text: Self.english, root: root2)
        await finish(unsaved)
        unsaved.finish()
        #expect(unsaved.hasSavedProgress)

        let root3 = tempDirectory()
        let flaky = FakeTranslator()
        flaky.failing = ["Broken paragraph here."]
        let (partial, _) = try makeJob(flaky, text: "Good paragraph one.\n\nBroken paragraph here.\n\nGood paragraph two.", root: root3)
        await finish(partial)
        #expect(partial.phase == .translated(failed: 1))
        try partial.save(.translation)
        partial.finish()
        #expect(partial.hasSavedProgress)   // kept so the failed paragraph can be retried
    }

    @Test func unsupportedOrEmptyFilesAreRefused() throws {
        let dir = tempDirectory()
        let docx = dir.appendingPathComponent("a.rtf")
        try Data("x".utf8).write(to: docx)
        #expect(throws: DocumentError.unsupportedFormat("rtf")) {
            _ = try DocumentTranslationJob(sourceURL: docx, provider: Provider(translator: FakeTranslator()), languages: languages(), backendIdentity: "t", maxConcurrency: 1, storeRoot: dir)
        }
        let empty = dir.appendingPathComponent("e.md")
        try Data("  \n".utf8).write(to: empty)
        #expect(throws: DocumentError.empty) {
            _ = try DocumentTranslationJob(sourceURL: empty, provider: Provider(translator: FakeTranslator()), languages: languages(), backendIdentity: "t", maxConcurrency: 1, storeRoot: dir)
        }
        let numbers = dir.appendingPathComponent("n.txt")
        try Data("123\n456\n".utf8).write(to: numbers)
        #expect(throws: DocumentError.nothingToTranslate) {
            _ = try DocumentTranslationJob(sourceURL: numbers, provider: Provider(translator: FakeTranslator()), languages: languages(), backendIdentity: "t", maxConcurrency: 1, storeRoot: dir)
        }
    }

    @Test func crlfFilesComeBackWithCRLF() async throws {
        let fake = FakeTranslator()
        let (job, dir) = try makeJob(fake, text: "Hello there friend.\r\n\r\nSecond paragraph here.\r\n", name: "w.txt")
        await finish(job)
        try job.save(.translation)
        let output = try String(contentsOf: dir.appendingPathComponent("w.zh-Hans.txt"), encoding: .utf8)
        #expect(output == "T(Hello there friend.)\r\n\r\nT(Second paragraph here.)\r\n")
    }

    @Test func retryingFailedParagraphsFillsTheGapAndStaleSavesAreForgotten() async throws {
        let fake = FakeTranslator()
        fake.failing = ["Broken paragraph here."]
        let (job, _) = try makeJob(fake, text: "Good paragraph one.\n\nBroken paragraph here.\n\nGood paragraph two.")
        await finish(job)
        #expect(job.phase == .translated(failed: 1))
        let first = try job.save(.translation)
        #expect(try String(contentsOf: first, encoding: .utf8) == "T(Good paragraph one.)\n\nBroken paragraph here.\n\nT(Good paragraph two.)")
        fake.failing = []
        await finish(job)
        #expect(job.phase == .translated(failed: 0) && job.saved.isEmpty)
        let second = try job.save(.translation)
        #expect(second.lastPathComponent == "doc.zh-Hans 2.md")
        #expect(try String(contentsOf: second, encoding: .utf8).contains("T(Broken paragraph here.)"))
    }
}

@MainActor
@Suite struct DocumentPrivacyTests {
    private func configuration(_ configure: (TranslationBackendConfiguration) -> Void) -> TranslationBackendConfiguration {
        let defaults = makeTestDefaults()
        let config = TranslationBackendConfiguration(defaults: defaults)
        configure(config)
        return config
    }

    @Test func localAndAppleStayOnTheDevice() {
        let local = configuration { $0.kind = .localModel }
        #expect(local.documentDestination == .onDevice && local.documentMaxConcurrency == 1)
        let apple = configuration { $0.kind = .appleTranslation }
        #expect(apple.documentDestination == .onDevice)
    }

    @Test func customAPIIsCloudUnlessItIsOnAPrivateNetwork() {
        let cloud = configuration {
            $0.kind = .customAPI
            $0.customAPI.settings.baseURL = "https://api.openai.com/v1"
        }
        #expect(cloud.documentDestination == .cloud(host: "api.openai.com") && cloud.documentMaxConcurrency == 2)
        let local = configuration {
            $0.kind = .customAPI
            $0.customAPI.settings.baseURL = "http://127.0.0.1:11434/v1"
        }
        #expect(local.documentDestination == .privateNetwork(host: "127.0.0.1") && local.documentMaxConcurrency == 1)
    }

    @Test func backendIdentityChangesWithModelAndVariant() {
        let a = configuration { $0.kind = .customAPI; $0.customAPI.settings.model = "m1" }
        let b = configuration { $0.kind = .customAPI; $0.customAPI.settings.model = "m2" }
        #expect(a.documentBackendIdentity != b.documentBackendIdentity)
    }

    @Test func consentIsPerHostAndRemembered() {
        let consent = DocumentCloudConsent(defaults: makeTestDefaults())
        #expect(consent.needsConfirmation(host: "api.openai.com"))
        consent.stopAsking(host: "API.openai.com")
        #expect(!consent.needsConfirmation(host: "api.openai.com"))
        #expect(consent.needsConfirmation(host: "api.deepseek.com"))
    }
}

@MainActor
@Suite struct DocumentLabelsTests {
    @Test func oneIsSingular() {
        #expect(DocumentLabels.toTranslate(1) == "1 paragraph to translate")
        #expect(DocumentLabels.toTranslate(3) == "3 paragraphs to translate")
        #expect(DocumentLabels.failed(1) == "1 paragraph could not be translated and keeps its original text")
        #expect(DocumentLabels.failed(2) == "2 paragraphs could not be translated and keep their original text")
        #expect(DocumentLabels.progress(done: 0, total: 1) == "0 / 1 paragraph")
        #expect(DocumentLabels.progress(done: 2, total: 5) == "2 / 5 paragraphs")
        #expect(DocumentLabels.failedCells(1) == "1 cell could not be translated and keeps its original text")
        #expect(DocumentLabels.failedCells(4) == "4 cells could not be translated and keep their original text")
    }

    @Test func theHeadlineFollowsWhatWasSavedAndGoesBackAfterTranslatingAgain() async throws {
        #expect(DocumentLabels.translatedStatus(saved: []) == "Translated — not saved yet")
        #expect(DocumentLabels.translatedStatus(saved: [.translation]) == "Translated — translation saved")
        #expect(DocumentLabels.translatedStatus(saved: [.bilingual]) == "Translated — bilingual version saved")
        #expect(DocumentLabels.translatedStatus(saved: [.translation, .bilingual]) == "Translated — both versions saved")

        // With a job: saving changes the set, translating again empties it.
        let dir = tempDirectory()
        let url = dir.appendingPathComponent("one.md")
        try Data("Only one paragraph here.".utf8).write(to: url)
        let fake = FakeTranslator()
        let job = try DocumentTranslationJob(
            sourceURL: url, provider: Provider(translator: fake), languages: LanguagePreferences(defaults: makeTestDefaults()),
            backendIdentity: "t", maxConcurrency: 1, storeRoot: tempDirectory(), retryDelay: 0)
        #expect(job.total == 1)
        job.start()
        for _ in 0..<500 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(DocumentLabels.translatedStatus(saved: Set(job.saved.keys)) == "Translated — not saved yet")
        try job.save(.bilingual)
        #expect(DocumentLabels.translatedStatus(saved: Set(job.saved.keys)) == "Translated — bilingual version saved")
        try job.save(.translation)
        #expect(DocumentLabels.translatedStatus(saved: Set(job.saved.keys)) == "Translated — both versions saved")
        job.start()
        for _ in 0..<500 where job.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(DocumentLabels.translatedStatus(saved: Set(job.saved.keys)) == "Translated — not saved yet")
    }
}
