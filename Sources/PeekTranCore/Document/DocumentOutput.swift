import Foundation

/// Where a translated document is written, and the write itself.
public enum DocumentOutput {
    /// `report.md` → `report.zh-Hans.md`; if that exists, `report.zh-Hans 2.md`,
    /// `report.zh-Hans 3.md`, … Nothing is ever overwritten.
    public static func candidateURL(for source: URL, targetCode: String, number: Int) -> URL {
        let tag = AppleLanguageMapping.identifier(forCode: targetCode)
        let ext = source.pathExtension
        var name = source.deletingPathExtension().lastPathComponent + "." + tag
        if number > 1 { name += " \(number)" }
        let file = ext.isEmpty ? name : name + "." + ext
        return source.deletingLastPathComponent().appendingPathComponent(file)
    }

    /// Writes next to `source` under the first free name and returns it.
    /// Throws `DocumentError.cannotWrite` when the folder does not take the file.
    public static func writeBeside(_ source: URL, targetCode: String, data: Data) throws -> URL {
        for number in 1...1000 {
            let url = candidateURL(for: source, targetCode: targetCode, number: number)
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
