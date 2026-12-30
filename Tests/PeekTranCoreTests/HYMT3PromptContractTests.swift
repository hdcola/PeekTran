import Testing
@testable import PeekTranCore

@Suite struct HYMT3PromptContractTests {
    @Test func textUserTurnUsesModelCardPrompts() {
        let zh = HYMT3Language.from(code: "zh-CN")
        let en = HYMT3Language.from(code: "en-US")
        let ja = HYMT3Language.from(code: "ja-JP")

        let intoChinese = HYMT3Translator.textUserTurn(source: "Hello", target: zh, sourceIsChinese: false)
        #expect(intoChinese == "将以下文本翻译为中文，注意只需要输出翻译后的结果，不要额外解释：\n\nHello")

        let fromChinese = HYMT3Translator.textUserTurn(source: "你好", target: en, sourceIsChinese: true)
        #expect(fromChinese == "将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n你好")

        let noChinese = HYMT3Translator.textUserTurn(source: "Hello", target: ja, sourceIsChinese: false)
        #expect(noChinese == "Translate the following text into Japanese. Note that you should only output the translated result without any additional explanation:\n\nHello")
    }

    @Test func textUserTurnNamesTraditionalChineseAndCantonese() {
        let zhTW = HYMT3Language.from(code: "zh-TW")
        let yue = HYMT3Language.from(code: "yue-CN")
        #expect(HYMT3Translator.textUserTurn(source: "Hi", target: zhTW, sourceIsChinese: false).hasPrefix("将以下文本翻译为繁体中文"))
        #expect(HYMT3Translator.textUserTurn(source: "Hi", target: yue, sourceIsChinese: false).hasPrefix("将以下文本翻译为粤语"))
    }

    @Test func cleanOutputStripsEchoedTranslationLabelEvenWithoutContext() {
        #expect(HYMT3Translator.cleanOutput("Translation: 你好，世界") == "你好，世界")
        #expect(HYMT3Translator.cleanOutput("翻译：你好，世界") == "你好，世界")
        #expect(HYMT3Translator.cleanOutput("번역：안녕하세요") == "안녕하세요")
    }

    @Test func cleanOutputRemovesMarkdownFencesAndQuotes() {
        let fenced = "```\n你好，世界！\n```"
        #expect(HYMT3Translator.cleanOutput(fenced) == "你好，世界！")

        let fencedWithLang = "```zh\n你好，世界！\n```"
        #expect(HYMT3Translator.cleanOutput(fencedWithLang) == "你好，世界！")

        let quoted = "\"This is a quote.\""
        #expect(HYMT3Translator.cleanOutput(quoted) == "This is a quote.")

        let smartQuoted = "“这是中文引号”"
        #expect(HYMT3Translator.cleanOutput(smartQuoted) == "这是中文引号")

        let regular = "  普通干净文本  \n"
        #expect(HYMT3Translator.cleanOutput(regular) == "普通干净文本")
    }

    @Test func cleanOutputKeepsInnerQuotes() {
        let text = "\"Yes\" he said \"no\""
        #expect(HYMT3Translator.cleanOutput(text) == text)
        #expect(HYMT3Translator.cleanOutput("“是”他说“不”") == "“是”他说“不”")
    }

    @Test func cleanOutputHandlesSingleLineFence() {
        #expect(HYMT3Translator.cleanOutput("```你好```") == "你好")
        #expect(HYMT3Translator.cleanOutput("```你好\n世界```") == "你好\n世界")
    }

    @Test func cleanOutputStripsFenceAfterALeadingLabel() {
        let labelledFence = "Translation: ```zh\n你好，世界！\n```"
        #expect(HYMT3Translator.cleanOutput(labelledFence) == "你好，世界！")
    }

    @Test func cleanOutputStripsCJKCornerBrackets() {
        #expect(HYMT3Translator.cleanOutput("「你好，世界」") == "你好，世界")
        #expect(HYMT3Translator.cleanOutput("『你好，世界』") == "你好，世界")
        // Only unwraps when the outer pair is the only pair.
        let notWrapped = "「你好」他说「再见」"
        #expect(HYMT3Translator.cleanOutput(notWrapped) == notWrapped)
    }

    @Test func cleanOutputStripsLabelHiddenInsideWrappingQuotes() {
        #expect(HYMT3Translator.cleanOutput("\"Translation: Hello world\"") == "Hello world")
        #expect(HYMT3Translator.cleanOutput("“翻译：你好”") == "你好")
    }

}
