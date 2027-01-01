import CryptoKit
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// A PDF has no size limit: what reads or hashes it must not depend on the file being small.
struct LargePDFTests {
    /// A one-page PDF with a line of text and an unused stream of `padding` zero bytes, left as a hole in the file.
    private static func paddedPDF(padding: Int) throws -> URL {
        let url = LayoutFixtures.tempURL("padded.pdf")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var offsets: [Int] = []
        var position = 0
        func write(_ text: String) throws {
            let data = Data(text.utf8)
            try handle.write(contentsOf: data)
            position += data.count
        }
        func object(_ body: String) throws {
            offsets.append(position)
            try write("\(offsets.count) 0 obj\n\(body)\nendobj\n")
        }
        let content = "BT /F1 14 Tf 60 700 Td (A large file still has a text layer to translate.) Tj ET"
        try write("%PDF-1.4\n")
        try object("<< /Type /Catalog /Pages 2 0 R >>")
        try object("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        try object("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>")
        try object("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        try object("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        offsets.append(position)
        try write("6 0 obj\n<< /Length \(padding) >>\nstream\n")
        position += padding
        try handle.seek(toOffset: UInt64(position))
        try write("\nendstream\nendobj\n")
        let table = position
        try write("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n")
        for offset in offsets { try write(String(format: "%010d 00000 n \n", offset)) }
        try write("trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n")
        return url
    }

    @Test func aFileOverTheOldLimitOfOneHundredMegabytesIsRead() throws {
        let url = try Self.paddedPDF(padding: 101 * 1024 * 1024)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize! > 100 * 1024 * 1024)
        let result = try PDFTextReader.read(url)
        #expect(result.pageCount == 1)
        #expect(result.segments.contains { $0.body.contains("A large file") })
        #expect(try DocumentTranslationJob.readSource(url).segments.count == result.segments.count)
    }

    @Test func theHashReadInPiecesIsTheHashOfTheWholeFile() throws {
        let url = LayoutFixtures.tempURL("hash.bin")
        defer { try? FileManager.default.removeItem(at: url) }
        for count in [0, 1, PDFLayoutSession.hashChunkBytes, PDFLayoutSession.hashChunkBytes * 2 + 17] {
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            try data.write(to: url)
            #expect(PDFLayoutSession.documentHash(of: url) == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), "\(count) bytes")
        }
    }
}
