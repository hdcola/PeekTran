import Foundation
import Testing
@testable import PeekTranCore

private let folder = URL(fileURLWithPath: "/tmp/pairs", isDirectory: true)
private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

private func finder(_ names: [String], last: String? = nil, mine: String = "zh-CN") -> PDFPairFinder {
    let present = Set(names.map { file($0).path })
    return PDFPairFinder(lastTag: last, myLanguageCode: mine) { present.contains($0.path) }
}

struct PDFPairFinderTests {
    @Test func findsTranslationsByTheExportName() {
        let find = finder(["a.pdf", "a.zh-Hans.pdf", "a.fr.pdf", "a.v2.pdf", "a.old.pdf", "ab.en.pdf"])
        #expect(find.translations(of: file("a.pdf")).map(\.tag) == ["zh-Hans", "fr"])
    }

    @Test func theNameExportsAreWrittenUnderIsRecognised() {
        for option in LanguageCatalog.common {
            let export = DocumentOutput.candidateURL(for: file("a.pdf"), targetCode: option.code, number: 2)
            let find = finder(["a.pdf", export.lastPathComponent])
            #expect(find.translations(of: file("a.pdf")).map(\.url) == [export], "\(option.code)")
            #expect(find.original(of: export) == file("a.pdf"), "\(option.code)")
        }
    }

    @Test func onlyRealLanguageCodesAreSuffixes() {
        let find = finder(["report.pdf"])
        #expect(find.original(of: file("report.en.pdf")) == file("report.pdf"))
        #expect(find.original(of: file("report.v2.pdf")) == nil)
        #expect(find.original(of: file("report.final 2.pdf")) == nil)
        #expect(find.original(of: file("report.pdf")) == nil)
    }

    @Test func theHighestNumberOfALanguageIsTaken() {
        let find = finder(["a.en.pdf", "a.en 2.pdf", "a.en 3.pdf", "a.ja 2.pdf"])
        #expect(find.translations(of: file("a.pdf")).map(\.url) == [file("a.en 3.pdf"), file("a.ja 2.pdf")])
    }

    @Test func severalLanguagesDefaultToTheLastComparedThenMine() {
        let names = ["a.en.pdf", "a.fr.pdf", "a.zh-Hans.pdf"]
        func best(_ find: PDFPairFinder) -> String? { find.preferredTranslation(in: find.translations(of: file("a.pdf")))?.tag }
        #expect(best(finder(names, last: "fr")) == "fr")
        #expect(best(finder(names)) == "zh-Hans")
        #expect(best(finder(names, last: "de", mine: "fr-FR")) == "fr")
        #expect(best(finder(names, mine: "de-DE")) == "zh-Hans")
    }

    @Test func choosingEitherFileFillsInTheOther() {
        let find = finder(["a.pdf", "a.en.pdf"])
        var pair = PDFPairSelection()
        pair.choose(file("a.pdf"), for: .original, finder: find)
        #expect(pair.translation == .init(url: file("a.en.pdf"), isAutomatic: true))

        pair = PDFPairSelection()
        pair.choose(file("a.en.pdf"), for: .translation, finder: find)
        #expect(pair.original == .init(url: file("a.pdf"), isAutomatic: true))
    }

    @Test func aTranslationChosenAsTheOriginalGoesToItsSide() {
        var pair = PDFPairSelection()
        pair.choose(file("a.en.pdf"), for: .original, finder: finder(["a.pdf", "a.en.pdf"]))
        #expect(pair.original == .init(url: file("a.pdf"), isAutomatic: true))
        #expect(pair.translation == .init(url: file("a.en.pdf"), isAutomatic: false))
    }

    @Test func aFileTheUserChoseIsNotReplaced() {
        let find = finder(["a.pdf", "a.en.pdf", "b.pdf", "b.en.pdf"])
        var pair = PDFPairSelection()
        pair.choose(file("a.pdf"), for: .original, finder: find)
        pair.choose(file("b.en.pdf"), for: .translation, finder: find)
        #expect(pair.original?.url == file("a.pdf") && pair.translation?.url == file("b.en.pdf"))
        pair.choose(file("b.pdf"), for: .original, finder: find)
        #expect(pair.translation == .init(url: file("b.en.pdf"), isAutomatic: false))
    }

    @Test func anAutomaticFileFollowsTheChosenOne() {
        let find = finder(["a.pdf", "a.en.pdf"])
        var pair = PDFPairSelection()
        pair.choose(file("a.pdf"), for: .original, finder: find)
        pair.choose(file("c.pdf"), for: .original, finder: find)
        #expect(pair.translation == nil && pair.notFound == .translation && pair.translations.isEmpty)
    }

    @Test func pickingALanguageKeepsItAutomatic() {
        var pair = PDFPairSelection()
        pair.choose(file("a.pdf"), for: .original, finder: finder(["a.en.pdf", "a.fr.pdf"]))
        pair.chooseTranslation(file("a.fr.pdf"))
        #expect(pair.translation == .init(url: file("a.fr.pdf"), isAutomatic: true))
        #expect(pair.translations.count == 2)
    }

    @Test func aRealFolderIsAskedByName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("a.fr.pdf"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appendingPathComponent("a.en.pdf"))
        let find = PDFPairFinder(lastTag: nil, myLanguageCode: "zh-CN")
        // A folder named like a translation is not one.
        #expect(find.translations(of: directory.appendingPathComponent("a.pdf")).map(\.tag) == ["en"])
    }
}
