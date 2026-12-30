import CoreGraphics
import Foundation
import Testing
@testable import PeekTranCore

@Suite struct SelectionTextChunkerTests {
    @Test func keepsParagraphsAndBlankLinesAsVerbatimSeparators() {
        let pieces = SelectionTextChunker.pieces(of: "First line.\nSecond line.\n\n  Third paragraph.  ")
        #expect(pieces == [
            .text("First line."),
            .verbatim("\n"),
            .text("Second line."),
            .verbatim("\n\n"),
            .text("Third paragraph."),
        ])
    }

    @Test func keepsListMarkersOutOfTheTextSentForTranslation() {
        let pieces = SelectionTextChunker.pieces(of: "- item one\n2. item two\n3、第三项\n-5 degrees")
        #expect(pieces == [
            .verbatim("- "), .text("item one"),
            .verbatim("\n"),
            .verbatim("2. "), .text("item two"),
            .verbatim("\n"),
            .verbatim("3、"), .text("第三项"),
            .verbatim("\n"),
            .text("-5 degrees"),
        ])
    }

    @Test func rejoinsHardWrappedParagraphsAndListContinuations() {
        let text = """
        - **Selection translation**, modeled on Cida but fully on-device: select text
          in any app and press the shortcut, or frame part of the screen instead.
        - **Session history**: past recordings persisted locally, with
          a searchable history window.

        Short line.
        Another short line.
        """
        #expect(SelectionTextChunker.logicalLines(of: text) == [
            "- **Selection translation**, modeled on Cida but fully on-device: select text in any app and press the shortcut, or frame part of the screen instead.",
            "- **Session history**: past recordings persisted locally, with a searchable history window.",
            "",
            "Short line.",
            "Another short line.",
        ])
    }

    @Test func rejoinsWrappedChineseWithoutASpace() {
        let text = "这是一段很长的中文说明文字，它在固定宽度处被硬换行了，所以一句话被拆成了两行显示出来，\n需要重新拼接成一行再翻译。"
        #expect(SelectionTextChunker.logicalLines(of: text) == [
            "这是一段很长的中文说明文字，它在固定宽度处被硬换行了，所以一句话被拆成了两行显示出来，需要重新拼接成一行再翻译。",
        ])
    }

    @Test func codeCommentLineIsNotJoinedOntoTheLineAbove() {
        let code = [
            "let configuration = URLSessionConfiguration.default; let session = URLSession(configuration: configuration)",
            "// retry once when the connection was dropped by the server",
            "let request = URLRequest(url: URL(string: \"https://example.com/v1/chat/completions\")!, timeoutInterval: 30)",
        ].joined(separator: "\n")
        #expect(SelectionTextChunker.logicalLines(of: code).count == 3)
    }

    @Test func dropsLeadingAndTrailingBlankLines() {
        #expect(SelectionTextChunker.pieces(of: "\n\nHello\n\n") == [.text("Hello")])
        #expect(SelectionTextChunker.pieces(of: " \n ").isEmpty)
    }

    @Test func splitsOverLongParagraphAtSentenceBoundaries() {
        let sentence = "This sentence is exactly forty chars. "
        let paragraph = String(repeating: sentence, count: 5).trimmingCharacters(in: .whitespaces)
        let pieces = SelectionTextChunker.pieces(of: paragraph, maxCharacters: 100)

        let texts = pieces.compactMap { piece -> String? in
            if case .text(let text) = piece { return text }
            return nil
        }
        #expect(texts.count > 1)
        #expect(texts.allSatisfy { $0.count <= 100 })
        #expect(texts.allSatisfy { $0.hasSuffix(".") })
        #expect(pieces.contains(.softBreak))
        #expect(!pieces.contains { if case .verbatim = $0 { return true } else { return false } })
    }

    @Test func hardSplitsASingleSentenceLongerThanTheLimit() {
        let pieces = SelectionTextChunker.pieces(of: String(repeating: "字", count: 250), maxCharacters: 100)
        #expect(pieces == [
            .text(String(repeating: "字", count: 100)), .softBreak,
            .text(String(repeating: "字", count: 100)), .softBreak,
            .text(String(repeating: "字", count: 50)),
        ])
    }
}

@Suite struct SelectionLanguageDirectionTests {
    @Test func detectsCommonLanguages() {
        let english = SelectionLanguageDirection.detectLanguageCode(of: "The quick brown fox jumps over the lazy dog.")
        #expect(english == "en")
        let chinese = SelectionLanguageDirection.detectLanguageCode(of: "今天天气很好，我们去公园散步吧。")
        #expect(chinese.map { SelectionLanguageDirection.isSameLanguage($0, "zh-CN") } == true)
    }

    @Test func thirdLanguageIsNotPulledIntoAHintedLanguage() {
        func detect(_ text: String) -> String? {
            SelectionLanguageDirection.detectLanguageCode(of: text, myLanguageCode: "en-US", foreignLanguageCode: "zh-CN")
        }
        for (text, code) in [
            ("Bonjour, comment allez-vous aujourd'hui ?", "fr"), ("Je voudrais réserver une table pour deux personnes.", "fr"),
            ("Ça va bien", "fr"), ("Das ist ein Test", "de"), ("Hola, ¿cómo estás?", "es"),
        ] {
            #expect(detect(text) == code)
            // ...and so it goes into my language (English), not the foreign one.
            #expect(SelectionLanguageDirection.targetCode(
                forDetected: detect(text), myLanguageCode: "en-US", foreignLanguageCode: "zh-CN") == "en-US")
        }
    }

    @Test func shortEnglishAndChineseStillUseHints() {
        func detect(_ text: String) -> String? {
            SelectionLanguageDirection.detectLanguageCode(of: text, myLanguageCode: "en-US", foreignLanguageCode: "zh-CN")
        }
        #expect(detect("Hello world") == "en")
        #expect(detect("ok") == "en")
        #expect(detect("OK, 好") == "en" || detect("OK, 好").map { SelectionLanguageDirection.isSameLanguage($0, "zh-CN") } == true)
        #expect(detect("好的").map { SelectionLanguageDirection.isSameLanguage($0, "zh-CN") } == true)
        #expect(detect("今天天气很好").map { SelectionLanguageDirection.isSameLanguage($0, "zh-CN") } == true)
    }

    @Test func kanaAndHangulOutweighAChineseHint() {
        let japanese = SelectionLanguageDirection.detectLanguageCode(
            of: "日本語のテキストも中国語に翻訳できますか？", myLanguageCode: "zh-CN", foreignLanguageCode: "en-US"
        )
        #expect(japanese == "ja")
        let korean = SelectionLanguageDirection.detectLanguageCode(
            of: "韓國語 텍스트도 번역됩니다", myLanguageCode: "zh-CN", foreignLanguageCode: "en-US"
        )
        #expect(korean == "ko")
    }

    @Test func myLanguageGoesToForeignAndEverythingElseComesHome() {
        func target(_ detected: String?) -> String {
            SelectionLanguageDirection.targetCode(forDetected: detected, myLanguageCode: "zh-CN", foreignLanguageCode: "en-US")
        }
        #expect(target("zh-Hans") == "en-US")
        #expect(target("zh-Hant") == "en-US")
        #expect(target("en") == "zh-CN")
        #expect(target("ja") == "zh-CN")
        #expect(target(nil) == "zh-CN")
    }

    @Test func treatsChineseVariantsAsOneLanguage() {
        #expect(SelectionLanguageDirection.isSameLanguage("zh-CN", "zh-TW"))
        #expect(SelectionLanguageDirection.isSameLanguage("yue-CN", "zh-Hans"))
        #expect(SelectionLanguageDirection.isSameLanguage("en-US", "en"))
        #expect(!SelectionLanguageDirection.isSameLanguage("ja-JP", "zh-CN"))
    }

    @Test func joinsWithoutSpacesOnlyForChineseAndJapanese() {
        #expect(SelectionLanguageDirection.joinsWithoutSpaces("zh-CN"))
        #expect(SelectionLanguageDirection.joinsWithoutSpaces("ja-JP"))
        #expect(SelectionLanguageDirection.joinsWithoutSpaces("yue-CN"))
        #expect(!SelectionLanguageDirection.joinsWithoutSpaces("en-US"))
        #expect(!SelectionLanguageDirection.joinsWithoutSpaces("ko-KR"))
    }
}


@Suite struct RecognizedTextLayoutTests {
    private func line(_ text: String, x: CGFloat = 0.05, y: CGFloat, width: CGFloat = 0.9) -> RecognizedLine {
        RecognizedLine(text: text, frame: CGRect(x: x, y: y, width: width, height: 0.04))
    }

    @Test func joinsWrappedLatinRowsWithASpace() {
        let text = RecognizedTextLayout.text(from: [
            line("The quick brown fox jumps over the", y: 0.10),
            line("lazy dog.", y: 0.15, width: 0.25),
        ])
        #expect(text == "The quick brown fox jumps over the lazy dog.")
    }

    @Test func joinsWrappedChineseRowsWithoutASpace() {
        let text = RecognizedTextLayout.text(from: [
            line("今天天气很好，我们去公园", y: 0.10),
            line("散步吧。", y: 0.15, width: 0.3),
        ])
        #expect(text == "今天天气很好，我们去公园散步吧。")
    }

    @Test func breaksAtAParagraphGapAndListItems() {
        let text = RecognizedTextLayout.text(from: [
            line("First paragraph ends here", y: 0.10),
            line("Second paragraph starts after a gap", y: 0.25),
            line("- a list item", y: 0.30),
        ])
        #expect(text == "First paragraph ends here\nSecond paragraph starts after a gap\n- a list item")
    }

    @Test func readsSideBySideLinesLeftToRight() {
        let text = RecognizedTextLayout.text(from: [
            line("right", x: 0.6, y: 0.10, width: 0.3),
            line("left", x: 0.05, y: 0.10, width: 0.3),
        ])
        #expect(text == "left right")
    }

    @Test func returnsNilForNoText() {
        #expect(RecognizedTextLayout.text(from: []) == nil)
        #expect(RecognizedTextLayout.text(from: [line("  ", y: 0.1)]) == nil)
    }
}


@Suite struct SpeechVoiceResolverTests {
    private func voice(_ id: String, _ language: String, _ quality: Int = 1) -> SpeechVoiceCandidate {
        SpeechVoiceCandidate(identifier: id, language: language, quality: quality)
    }

    @Test func mapsRecognizerAndCatalogCodesToSpeechTags() {
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "zh-Hans") == "zh-CN")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "zh-Hant") == "zh-TW")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "zh-TW") == "zh-TW")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "yue-CN") == "yue-HK")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "zh-HK") == "yue-HK")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "zh") == "zh-CN")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "en") == "en-US")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "ja") == "ja-JP")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "en_gb") == "en-GB")
        #expect(SpeechVoiceResolver.speechLanguageCode(for: "nl") == "nl")
    }

    @Test func prefersExactLanguageThenHigherQuality() {
        let voices = [voice("a", "en-GB", 3), voice("b", "en-US", 1), voice("c", "en-US", 2)]
        #expect(SpeechVoiceResolver.bestVoice(for: "en-US", among: voices)?.identifier == "c")
        #expect(SpeechVoiceResolver.bestVoice(for: "en", among: voices)?.identifier == "c")
    }

    @Test func fallsBackToSameLanguageOtherRegion() {
        let voices = [voice("a", "zh-CN"), voice("b", "en-US")]
        #expect(SpeechVoiceResolver.bestVoice(for: "zh-Hant", among: voices)?.identifier == "a")
    }

    @Test func cantoneseMatchesItsOwnVoiceNeverMandarin() {
        let voices = [voice("m", "zh-CN", 2), voice("c", "yue-HK")]
        #expect(SpeechVoiceResolver.bestVoice(for: "yue-CN", among: voices)?.identifier == "c")
        #expect(SpeechVoiceResolver.bestVoice(for: "yue-CN", among: [voice("m", "zh-CN")]) == nil)
        // A voice still reported as `zh-HK` is Cantonese too.
        #expect(SpeechVoiceResolver.bestVoice(for: "yue", among: [voice("old", "zh-HK")])?.identifier == "old")
        #expect(SpeechVoiceResolver.bestVoice(for: "zh-CN", among: [voice("c", "yue-HK")]) == nil)
    }

    @Test func returnsNilWhenNoVoiceSpeaksTheLanguage() {
        #expect(SpeechVoiceResolver.bestVoice(for: "th-TH", among: [voice("a", "en-US")]) == nil)
        #expect(SpeechVoiceResolver.bestVoice(for: "en", among: []) == nil)
    }

    @Test func localizedNameResolvesCatalogAndRecognizerCodes() {
        #expect(LanguageCatalog.localizedName(for: "zh-CN") == "Simplified Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-Hans") == "Simplified Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-TW") == "Traditional Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-Hant") == "Traditional Chinese")
        #expect(LanguageCatalog.localizedName(for: "yue-CN") == "Cantonese")
        #expect(LanguageCatalog.localizedName(for: "yue") == "Cantonese")
        #expect(LanguageCatalog.localizedName(for: "en-US") == "English")
        #expect(LanguageCatalog.localizedName(for: "en") == "English")
        #expect(LanguageCatalog.localizedName(for: "ja") == "Japanese")
    }
}

@Suite struct LanguageCatalogLocalizedNameTests {
    @Test func namesTagsOutsideTheCatalogExactly() {
        #expect(LanguageCatalog.localizedName(for: "en-US") == "English")
        #expect(LanguageCatalog.localizedName(for: "en") == "English")
        #expect(LanguageCatalog.localizedName(for: "zh-Hans") == "Simplified Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-Hant") == "Traditional Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-Hant-TW") == "Traditional Chinese")
        #expect(LanguageCatalog.localizedName(for: "zh-HK") == "Cantonese")
        #expect(LanguageCatalog.localizedName(for: "yue") == "Cantonese")
    }
}
