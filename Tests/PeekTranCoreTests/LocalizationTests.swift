import Foundation
import Testing
@testable import PeekTranCore

/// Reads the app's `.lproj` files from the source tree. English source strings are
/// the keys, so `en` has no table of its own.
enum LocalizationFiles {
    static let translated = ["zh-Hans", "fr"]

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// `"key" = "value";` pairs in file order, duplicates included.
    static func pairs(_ language: String, file: String = "Localizable") throws -> [(String, String)] {
        let url = root.appendingPathComponent("Resources/\(language).lproj/\(file).strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            (String(text[Range($0.range(at: 1), in: text)!]), String(text[Range($0.range(at: 2), in: text)!]))
        }
    }

    static func table(_ language: String, file: String = "Localizable") throws -> [String: String] {
        Dictionary(try pairs(language, file: file), uniquingKeysWith: { _, last in last })
    }

    /// The format arguments of `string` as "position:type", so `%2$@` may reorder them.
    static func placeholders(_ string: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"%(?:(\d+)\$)?(?:\.\d+)?(lld|llu|ld|d|f|s|@|%)"#)
        var next = 0
        return regex.matches(in: string, range: NSRange(string.startIndex..., in: string)).compactMap { match in
            let type = String(string[Range(match.range(at: 2), in: string)!])
            if type == "%" { return nil }
            next += 1
            let position = Range(match.range(at: 1), in: string).flatMap { Int(string[$0]) } ?? next
            return "\(position):\(type)"
        }.sorted()
    }
}

@Suite("Localization files")
struct LocalizationTests {
    @Test("every translation has the same keys, once each", arguments: ["Localizable", "InfoPlist"])
    func sameKeys(file: String) throws {
        let reference = Set(try LocalizationFiles.pairs("zh-Hans", file: file).map(\.0))
        #expect(!reference.isEmpty)
        for language in LocalizationFiles.translated {
            let keys = try LocalizationFiles.pairs(language, file: file).map(\.0)
            #expect(keys.count == Set(keys).count, "\(language) has duplicate keys")
            #expect(reference.subtracting(keys).isEmpty, "\(language) is missing \(reference.subtracting(keys))")
            #expect(Set(keys).subtracting(reference).isEmpty, "\(language) has extra \(Set(keys).subtracting(reference))")
        }
    }

    @Test("translations take the same format arguments as the English key", arguments: LocalizationFiles.translated)
    func samePlaceholders(language: String) throws {
        for (key, value) in try LocalizationFiles.pairs(language) {
            #expect(!value.isEmpty, "empty \(language): \(key)")
            let expected = try LocalizationFiles.placeholders(key)
            let actual = try LocalizationFiles.placeholders(value)
            #expect(actual == expected, "\(language): \(key) -> \(value)")
        }
    }

    @Test("the shipped languages agree: lproj folders, Info.plist and the language setting")
    func shippedLanguages() throws {
        let folders = try FileManager.default
            .contentsOfDirectory(atPath: LocalizationFiles.root.appendingPathComponent("Resources").path)
            .filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
        let plist = try #require(NSDictionary(
            contentsOf: LocalizationFiles.root.appendingPathComponent("Scripts/Info.plist")))
        let declared = try #require(plist["CFBundleLocalizations"] as? [String])
        #expect(Set(folders) == Set(AppLanguage.supportedCodes))
        #expect(Set(declared) == Set(AppLanguage.supportedCodes))
        #expect(Set(AppLanguage.allCases.map(\.rawValue)) == Set(AppLanguage.supportedCodes + ["system"]))
    }

    @Test("a French UI writes decimals with a comma whatever the system region")
    func frenchDecimals() {
        let french = AppLanguage.formattingLocale(ui: "fr", region: Locale(identifier: "en_US"))
        #expect(String(localized: "\(1.5, specifier: "%.2f") GB", locale: french).hasPrefix("1,50"))
        #expect(String(format: "%.1f", locale: french, 1.0) == "1,0")
        let swiss = Locale(identifier: "fr_CH")
        #expect(AppLanguage.formattingLocale(ui: "fr", region: swiss) == swiss)
        let american = Locale(identifier: "en_US")
        #expect(AppLanguage.formattingLocale(ui: "en", region: american) == american)
    }
}
