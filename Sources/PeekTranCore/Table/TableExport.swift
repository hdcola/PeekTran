import Foundation

/// A table as the clipboard formats spreadsheets read: tab-separated text and
/// an HTML `<table>`.
public enum TableExport {
    /// Rows joined by newlines, cells by tabs. A cell holding a tab, a line
    /// break or a double quote is quoted (`"` doubled) the way Excel and
    /// Numbers write and read it.
    public static func tsv(_ rows: [[String]]) -> String {
        rows.map { row in row.map(tsvField).joined(separator: "\t") }.joined(separator: "\n")
    }

    private static func tsvField(_ text: String) -> String {
        guard text.contains(where: { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\"" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// A complete HTML document with one `<table>`; the charset is declared
    /// because the pasteboard carries it as UTF-8 bytes.
    public static func html(_ rows: [[String]]) -> String {
        let body = rows.map { row in
            "<tr>" + row.map { "<td>\(escape($0))</td>" }.joined() + "</tr>"
        }.joined(separator: "\n")
        return "<html><head><meta charset=\"utf-8\"></head><body><table border=\"1\">\n\(body)\n</table></body></html>"
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
