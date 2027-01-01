import Foundation

/// Where a translated document is written, and the write itself.
public enum DocumentOutput {
    /// Which file of a translation is meant: the translation alone, or each paragraph followed by its translation.
    public enum Kind: Sendable, Hashable { case translation, bilingual }

    /// The language part of an output name: `zh-Hans` / `zh-Hant` for Chinese, otherwise the
    /// language alone (`en-US` → `en`, `pt-PT` → `pt`).
    public static func fileTag(forCode code: String) -> String {
        let identifier = AppleLanguageMapping.identifier(forCode: code)
        if identifier.hasPrefix("zh-") { return identifier }
        return String(identifier.split(separator: "-").first ?? Substring(identifier))
    }

    /// `report.md` → `report.en.md` (translation) or `report.en.bilingual.md` (both texts); if that exists,
    /// `report.en 2.md`, `report.en 3.md`, … Nothing is ever overwritten.
    public static func candidateURL(for source: URL, targetCode: String, number: Int, kind: Kind = .translation, fileExtension: String? = nil) -> URL {
        let ext = fileExtension ?? source.pathExtension
        var name = source.deletingPathExtension().lastPathComponent + "." + fileTag(forCode: targetCode)
        if kind == .bilingual { name += "." + String(localized: "bilingual") }
        if number > 1 { name += " \(number)" }
        let file = ext.isEmpty ? name : name + "." + ext
        return source.deletingLastPathComponent().appendingPathComponent(file)
    }

    /// Writes next to `source` under the first free name and returns it.
    /// Throws `DocumentError.cannotWrite` when the folder does not take the file.
    public static func writeBeside(_ source: URL, targetCode: String, kind: Kind = .translation, fileExtension: String? = nil, data: Data) throws -> URL {
        for number in 1...1000 {
            let url = candidateURL(for: source, targetCode: targetCode, number: number, kind: kind, fileExtension: fileExtension)
            do {
                try data.write(to: url, options: [.withoutOverwriting])
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch {
                throw DocumentError.cannotWrite(source.deletingLastPathComponent().lastPathComponent)
            }
        }
        throw DocumentError.cannotWrite(source.deletingLastPathComponent().lastPathComponent)
    }
}
