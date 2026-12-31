import Foundation
import Testing
@testable import PeekTranCore

private func cell(_ r: Int, _ c: Int, _ t: String) -> RecognizedTableCell { RecognizedTableCell(row: r, column: c, text: t) }

private func table(_ rows: [[String]], ruled: Bool = true) -> RecognizedTable {
    var cells: [RecognizedTableCell] = []
    for (r, row) in rows.enumerated() { for (c, t) in row.enumerated() { cells.append(cell(r, c, t)) } }
    return RecognizedTable(rowCount: rows.count, columnCount: rows.first?.count ?? 0, cells: cells, hasRuleLines: ruled)
}

@Suite struct TableReliabilityTests {
    @Test func acceptsAnOrdinaryTable() {
        let grid = TableReliability.grid(from: table([["Name", "Qty"], ["Apple", "3"], ["Banana", "12"]]))
        #expect(grid?.rows == [["Name", "Qty"], ["Apple", "3"], ["Banana", "12"]])
    }

    @Test func fewerThanTwoRowsOrColumnsFallsBack() {
        #expect(TableReliability.grid(from: table([["Name", "Qty", "Price"]])) == nil)
        #expect(TableReliability.grid(from: table([["Name"], ["Apple"], ["Banana"]])) == nil)
    }

    @Test func cellLineBreaksBecomeSpaces() {
        let grid = TableReliability.grid(from: table([["Item", "Description"], ["Router", "Wireless router\nwith  USB\tport"]]))
        #expect(grid?.rows[1][1] == "Wireless router with USB port")
    }

    @Test func mostlyEmptyFallsBack() {
        let sparse = table([["A", "", "", ""], ["", "", "", ""], ["", "", "", "B"], ["", "", "", ""]])
        #expect(TableReliability.grid(from: sparse) == nil)
    }

    @Test func emptyRowOrColumnFallsBack() {
        #expect(TableReliability.grid(from: table([["Name", "", "Qty"], ["Apple", "", "3"], ["Pear", "", "7"]])) == nil)
        #expect(TableReliability.grid(from: table([["Name", "Qty"], ["", ""], ["Apple", "3"], ["Pear", "7"]])) == nil)
    }

    @Test func emptyCellsKeepTheirPosition() {
        let grid = TableReliability.grid(from: table([["Name", "Qty", "Note"], ["Apple", "", "fresh"], ["", "12", ""], ["Cherry", "7", ""]]))
        #expect(grid?.rows[1] == ["Apple", "", "fresh"])
        #expect(grid?.rows[2] == ["", "12", ""])
    }

    @Test func cellsOutsideTheGridOrSharingASlotFallBack() {
        let outside = RecognizedTable(
            rowCount: 2, columnCount: 2,
            cells: [cell(0, 0, "a"), cell(0, 1, "b"), cell(1, 0, "c"), cell(2, 1, "d")], hasRuleLines: true)
        #expect(TableReliability.grid(from: outside) == nil)
        let doubled = RecognizedTable(
            rowCount: 2, columnCount: 2,
            cells: [cell(0, 0, "a"), cell(0, 0, "b"), cell(0, 1, "c"), cell(1, 0, "d"), cell(1, 1, "e")], hasRuleLines: true)
        #expect(TableReliability.grid(from: doubled) == nil)
    }

    @Test func tableOfOnlyNumbersFallsBack() {
        #expect(TableReliability.grid(from: table([["1", "2"], ["3.5", "¥4"]])) == nil)
    }

    @Test func aMergedCellIsKeptInItsFirstSlot() {
        // Spans are not even carried: the merged heading is one cell at (0,0).
        let merged = RecognizedTable(
            rowCount: 3, columnCount: 2,
            cells: [cell(0, 0, "Quarterly report"), cell(0, 1, ""), cell(1, 0, "East"), cell(1, 1, "up"), cell(2, 0, "West"), cell(2, 1, "down")],
            hasRuleLines: true)
        #expect(TableReliability.grid(from: merged)?.rows[0] == ["Quarterly report", ""])
    }
}

@Suite struct TableVerifierTests {
    private let cells = ["Name", "Qty", "Apple", "3", "Banana", "12", "Wireless router with dual band support"]

    @Test func agreesWhenTheSecondPassReadTheSameWords() {
        let lines = ["Name", "Qty", "Apple", "3", "Banana", "12", "Wireless router with", "dual band support"]
        #expect(TableVerifier.agrees(cells: cells, recheckLines: lines))
    }

    @Test func toleratesPunctuationAndCase() {
        #expect(TableVerifier.agrees(cells: ["Total:", "Net"], recheckLines: ["total", "NET"]))
    }

    @Test func disagreesWhenALineSpansTwoCells() {
        // The second pass saw "Apple 3" as one line: the columns are in doubt.
        let lines = ["Name Qty", "Apple 3", "Banana 12", "Wireless router with dual band support"]
        #expect(!TableVerifier.agrees(cells: cells, recheckLines: lines))
    }

    @Test func disagreesWhenTheWordsDiffer() {
        #expect(!TableVerifier.agrees(cells: cells, recheckLines: ["Completely", "different", "words", "here"]))
    }

    @Test func nothingToCompareIsNotAgreement() {
        #expect(!TableVerifier.agrees(cells: cells, recheckLines: []))
        #expect(!TableVerifier.agrees(cells: [], recheckLines: ["a"]))
    }
}

@Suite struct TableCoverageTests {
    private let cells = ["Name", "Qty", "Apple", "Banana", "12"]

    @Test func aTableAloneIsCovered() {
        #expect(TableVerifier.coversAllText(cells: cells, documentText: "Name\nQty\nApple\n\nBanana\n12"))
    }

    @Test func aMissedCharacterOrTwoIsNoise() {
        #expect(TableVerifier.coversAllText(cells: cells + ["Cherry"], documentText: "Name Qty Apple Banana 12 Cherr y"))
    }

    @Test func aParagraphOutsideTheTableIsNotCovered() {
        let text = "This paragraph explains the table below it in some detail.\nName\nQty\nApple\nBanana\n12"
        #expect(!TableVerifier.coversAllText(cells: cells, documentText: text))
    }
}

@Suite struct TableCellPolicyTests {
    @Test func numbersSymbolsAndEmptyAreKept() {
        for text in ["", "3", "1.20", "¥9.99", "80%", "—", "2026-12-30", "#"] {
            #expect(!TableCell.isTranslatable(text), "\(text)")
        }
    }

    @Test func wordsAndSingleLettersAreTranslated() {
        for text in ["Apple", "苹果", "是", "A", "3 个", "v2"] {
            #expect(TableCell.isTranslatable(text), "\(text)")
        }
    }
}

@Suite struct TableExportTests {
    @Test func tsvSeparatesCellsAndRows() {
        #expect(TableExport.tsv([["a", "b"], ["c", ""]]) == "a\tb\nc\t")
    }

    @Test func tsvQuotesCellsExcelWouldMisread() {
        #expect(TableExport.tsv([["say \"hi\"", "x\ty"], ["l1\nl2", "ok"]]) == "\"say \"\"hi\"\"\"\t\"x\ty\"\n\"l1\nl2\"\tok")
    }

    @Test func htmlIsATableWithEscapedCells() {
        let html = TableExport.html([["A & B", "<b>"], ["\"q\"", "ok"]])
        #expect(html.contains("<meta charset=\"utf-8\">"))
        #expect(html.contains("<tr><td>A &amp; B</td><td>&lt;b&gt;</td></tr>"))
        #expect(html.contains("<tr><td>&quot;q&quot;</td><td>ok</td></tr>"))
        #expect(html.components(separatedBy: "<tr>").count == 3)
    }
}

@Suite struct RuleLineDetectorTests {
    private func picture(width: Int, height: Int, ink: (Int, Int) -> Bool) -> [UInt8] {
        (0..<height).flatMap { y in (0..<width).map { x in ink(x, y) ? UInt8(0) : UInt8(255) } }
    }

    @Test func aRuledGridHasRuleLines() {
        let luma = picture(width: 200, height: 120) { x, y in y % 40 == 0 || x % 100 == 0 }
        let result = RuleLineDetector.detect(luminance: luma, width: 200, height: 120)
        #expect(result.horizontal == 3 && result.vertical == 2)
        #expect(result.hasRuleLines)
    }

    @Test func wordsAloneHaveNone() {
        // Short dashes standing in for text lines never run across the picture.
        let luma = picture(width: 200, height: 120) { x, y in y % 20 == 5 && x % 30 < 12 }
        #expect(!RuleLineDetector.detect(luminance: luma, width: 200, height: 120).hasRuleLines)
    }

    @Test func rowLinesOnlyAreNotEnough() {
        let luma = picture(width: 200, height: 120) { _, y in y % 40 == 0 }
        let result = RuleLineDetector.detect(luminance: luma, width: 200, height: 120)
        #expect(result.horizontal == 3 && result.vertical == 0 && !result.hasRuleLines)
    }

    @Test func aLightLineOnADarkBackgroundCounts() {
        let luma = (0..<(200 * 120)).map { i -> UInt8 in (i / 200) % 40 == 0 || (i % 200) % 100 == 0 ? 230 : 20 }
        #expect(RuleLineDetector.detect(luminance: luma, width: 200, height: 120).hasRuleLines)
    }
}
