import CoreGraphics
import Foundation
import OSLog
import PeekTranCore
import Vision

/// What a screenshot held.
enum ScreenRecognition {
    case text(String)
    /// A table that passed every check in `TableReliability`/`TableVerifier`.
    case table(TableGrid)
}

extension ScreenTextRecognizer {
    private static let tableLog = Logger(subsystem: "org.hdcola.peektran", category: "ocr")

    /// A table when the screenshot is a table we can trust, otherwise the
    /// ordinary recognized text. Any trouble on the table path (the request
    /// failing, an untrustworthy result) falls back to the text path, so a
    /// screenshot is never worse off for having been tried as a table.
    static func recognizeContent(in image: CGImage, languageCodes: [String]) async throws -> ScreenRecognition? {
        await warmUpTask?.value
        if let grid = await recognizeTable(in: image, languageCodes: languageCodes) {
            return .table(grid)
        }
        return try await recognizeText(in: image, languageCodes: languageCodes).map(ScreenRecognition.text)
    }

    /// `RecognizeDocumentsRequest` (macOS 26) finds the table; its rows and
    /// columns are used, its merged-cell spans are not (see `TableReliability`).
    /// A table without ruling lines must also be confirmed by a second text
    /// recognition of the same image.
    static func recognizeTable(in image: CGImage, languageCodes: [String]) async -> TableGrid? {
        let normalizedImage = normalized(image)
        var request = RecognizeDocumentsRequest()
        let supported = RecognizeTextRequest().supportedRecognitionLanguages
        request.textRecognitionOptions.recognitionLanguages = recognitionLanguages(for: languageCodes, supported: supported)
        let observations: [DocumentObservation]
        do {
            observations = try await request.perform(on: normalizedImage)
        } catch {
            tableLog.info("table: request failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        let tables = observations.flatMap { $0.document.tables }
        // Several tables are not one grid, and words around the table would
        // be lost by showing only the table: both go the text way.
        guard tables.count == 1, let found = tables.first else { return nil }
        var cells: [RecognizedTableCell] = []
        for row in found.rows {
            for cell in row {
                cells.append(RecognizedTableCell(
                    row: cell.rowRange.lowerBound, column: cell.columnRange.lowerBound,
                    text: cell.content.text.transcript))
            }
        }
        let documentText = observations.map { $0.document.text.transcript }.joined(separator: "\n")
        guard TableVerifier.coversAllText(cells: cells.map(\.text), documentText: documentText) else {
            tableLog.info("table: the image holds more text than the table")
            return nil
        }
        let rules = ruleLines(in: normalizedImage)
        let table = RecognizedTable(
            rowCount: found.rows.count, columnCount: found.columns.count, cells: cells, hasRuleLines: rules.hasRuleLines)
        guard let grid = TableReliability.grid(from: table) else {
            tableLog.info("table: \(table.rowCount)x\(table.columnCount) not reliable")
            return nil
        }
        if !table.hasRuleLines {
            // Words that merely line up: ask a differently configured text
            // recognition (language correction off) and only believe the
            // table if it agrees.
            guard let lines = try? await recognizeLines(
                in: normalizedImage, languageCodes: languageCodes, detectLanguage: true, languageCorrection: false),
                TableVerifier.agrees(cells: grid.rows.flatMap { $0 }, recheckLines: lines.map(\.text))
            else {
                tableLog.info("table: no ruling lines and the recheck disagrees; using text")
                return nil
            }
        }
        tableLog.info("table: \(grid.rowCount)x\(grid.columnCount) ruled=\(table.hasRuleLines, privacy: .public)")
        return grid
    }

    private static func ruleLines(in image: CGImage) -> RuleLineDetector.Result {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return RuleLineDetector.Result(horizontal: 0, vertical: 0) }
        return RuleLineDetector.detect(luminance: pixels, width: width, height: height)
    }
}
