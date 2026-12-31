import AppKit
import PeekTranCore
import SwiftUI

/// A translated table in the panel: a grid with a column per source column,
/// filled in cell by cell as the translation proceeds. Cells that are not
/// translated yet show their original text dimmed; cells whose batch failed
/// are orange.
struct TableResultView: View {
    let table: TranslatedTable

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(table.cells.enumerated()), id: \.offset) { rowIndex, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell.text)
                                .font(.system(size: 13, weight: rowIndex == 0 ? .semibold : .regular))
                                .foregroundStyle(color(for: cell.state))
                                .textSelection(.enabled)
                                .frame(minWidth: 70, maxWidth: 260, alignment: .topLeading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .overlay(Rectangle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                        }
                    }
                }
            }
            .padding(6)
        }
    }

    private func color(for state: TableCellState) -> Color {
        switch state {
        case .pending: .secondary.opacity(0.6)
        case .translated, .kept: .primary
        case .failed: .orange
        }
    }
}

/// Puts a table on the pasteboard in the two forms spreadsheets paste as
/// cells: tab-separated text and an HTML table.
enum TablePasteboard {
    static func copy(_ rows: [[String]]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(TableExport.tsv(rows), forType: .string)
        item.setData(Data(TableExport.html(rows).utf8), forType: .html)
        pasteboard.writeObjects([item])
    }
}
