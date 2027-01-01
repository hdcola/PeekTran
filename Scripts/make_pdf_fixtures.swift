// Makes the Quartz-made PDFs in Tests/PeekTranCoreTests/Fixtures/PDF with macOS's own PDF engine
// (Core Graphics / Core Text), and the locked and copy-restricted variants of another PDF:
//   swift Scripts/make_pdf_fixtures.swift <output folder>
// The other fixtures come from Google Chrome and CUPS; see Scripts/make_pdf_fixtures.sh.
import CoreGraphics
import CoreText
import Foundation
import PDFKit

let outputFolder = URL(fileURLWithPath: CommandLine.arguments[1])

/// A four-page report set in a single column with running header, page number, bullets and hyphenated line ends.
func makeReport() {
    let url = outputFolder.appendingPathComponent("quartz-report.pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let info: [CFString: Any] = [kCGPDFContextTitle: "Quarterly report", kCGPDFContextCreator: "make_pdf_fixtures.swift"]
    guard let context = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary) else { fatalError("no pdf context") }
    let body = CTFontCreateWithName("Times New Roman" as CFString, 11, nil)
    let heading = CTFontCreateWithName("Helvetica-Bold" as CFString, 18, nil)
    let small = CTFontCreateWithName("Helvetica" as CFString, 8, nil)
    let paragraphs = [
        "The supplier shall deliver the goods within thirty days of the order. Delivery is considered complete when the buyer has signed for the consignment at the agreed address. Any damage must be reported in writing within five working days.",
        "Payments are due thirty days after the invoice date. Late payments carry interest at the rate stated in the appendix, and the supplier may suspend deliveries until every overdue amount has been settled in full by the buyer.",
        "The parties agree that neither of them will disclose the terms of this agreement to a third party without the written consent of the other, except where a court or a regulator requires it.",
    ]
    let bullets = ["Inspect the consignment on arrival.", "Report damage within five working days.", "Keep the delivery note for your records."]

    func draw(_ text: String, font: CTFont, in rect: CGRect) {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed), CFRange(), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, context)
    }
    for page in 1...4 {
        context.beginPDFPage(nil)
        draw("Acme Supply Agreement — confidential", font: small, in: CGRect(x: 72, y: 745, width: 468, height: 20))
        draw("\(page)", font: small, in: CGRect(x: 300, y: 28, width: 40, height: 14))
        draw(page == 1 ? "Delivery and payment" : "Terms, part \(page)", font: heading, in: CGRect(x: 72, y: 690, width: 468, height: 30))
        var top: CGFloat = 670
        for paragraph in paragraphs {
            draw(paragraph, font: body, in: CGRect(x: 72, y: top - 100, width: 468, height: 100))
            top -= 110
        }
        for bullet in bullets {
            draw("•  " + bullet, font: body, in: CGRect(x: 90, y: top - 16, width: 450, height: 16))
            top -= 18
        }
        context.endPDFPage()
    }
    context.closePDF()
}

/// A page with the text hyphenated at line ends by hand, in two columns.
func makeColumns() {
    let url = outputFolder.appendingPathComponent("quartz-columns.pdf")
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { fatalError("no pdf context") }
    let body = CTFontCreateWithName("Times New Roman" as CFString, 10, nil)
    func draw(_ text: String, in rect: CGRect) {
        let attributed = NSAttributedString(string: text, attributes: [.font: body])
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(attributed), CFRange(), CGPath(rect: rect, transform: nil), nil)
        CTFrameDraw(frame, context)
    }
    context.beginPDFPage(nil)
    let left = "Machine translation has become part of everyday work. A translation sys-\ntem reads a sentence, predicts the words of the other language and gives the\nresult back to the reader.\nMost mistakes are found in proper names and in very long sentences."
    let right = "In the second column the text goes on with another paragraph. It is shorter\nthan the first one.\nThe last paragraph of the page ends here."
    draw(left, in: CGRect(x: 60, y: 560, width: 220, height: 160))
    draw(right, in: CGRect(x: 330, y: 560, width: 220, height: 160))
    context.endPDFPage()
    context.closePDF()
}

/// The report, locked with a password, and with copying forbidden.
func protect(_ source: URL) {
    guard let document = PDFDocument(url: source) else { fatalError("cannot open \(source.path)") }
    let locked = outputFolder.appendingPathComponent("quartz-locked.pdf")
    document.write(to: locked, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "owner"])
    let restricted = outputFolder.appendingPathComponent("quartz-no-copying.pdf")
    document.write(to: restricted, withOptions: [
        .ownerPasswordOption: "owner",
        .accessPermissionsOption: NSNumber(value: PDFAccessPermissions.allowsHighQualityPrinting.rawValue),
    ])
}

makeReport()
makeColumns()
protect(outputFolder.appendingPathComponent("quartz-report.pdf"))
