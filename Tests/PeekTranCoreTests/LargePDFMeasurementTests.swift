import Darwin
import Foundation
import PDFKit
import Testing
@testable import PeekTranCore

/// Memory and time on a large PDF, one step per process so the peak belongs to that step. Off unless asked for:
/// `PEEKTRAN_LARGE_PDF=/path/big.pdf PEEKTRAN_LARGE_PDF_STEP=open swift test -c release -Xswiftc -enable-testing --filter LargePDF`
/// Steps: `idle`, `open`, `read`, `hash`, `translate` (3 pages, fake services, save), `all` (3 pages, other pages kept, save).
struct LargePDFMeasurementTests {
    static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["PEEKTRAN_LARGE_PDF"] != nil))
    func measure() async throws {
        let source = URL(fileURLWithPath: Self.environment["PEEKTRAN_LARGE_PDF"]!)
        let step = Self.environment["PEEKTRAN_LARGE_PDF_STEP"] ?? "open"
        let folder = LayoutFixtures.tempURL("large").deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date()
        var note = ""
        switch step {
        case "idle": break
        case "open": note = "pages=\(PDFDocument(url: source)?.pageCount ?? 0)"
        case "read": note = "segments=\(try PDFTextReader.read(source).segments.count)"
        case "hash": note = String(PDFLayoutSession.documentHash(of: source).prefix(8))
        default:
            let count = PDFDocument(url: source)?.pageCount ?? 0
            var c = JobFixture.config(source, pages: count > 30 ? [20, 21, 22] : [1, 2, 3])
            c.keepOtherPages = step == "all"
            c.renderOptions.rasterize = true
            let job = PDFLayoutTranslationJob(configuration: c, analyzer: LineAnalyzer(), translator: FakePageTranslator(),
                                              store: JobFixture.store(folder, c))
            let outcome = try await job.run()
            let ran = Date().timeIntervalSince(start)
            let saved = folder.appendingPathComponent("saved.pdf")
            try Self.save(outcome.output!, to: saved)
            let bytes = try saved.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            note = String(format: "translated=%d run=%.2fs save=%.2fs outputMB=%.0f", outcome.translatedPages, ran,
                          Date().timeIntervalSince(start) - ran, Double(bytes) / 1e6)
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "MEASURE %@ %@ time=%.2fs peakFootprintMB=%.0f maxRSSMB=%.0f %@", source.lastPathComponent, step,
                     Date().timeIntervalSince(start), Double(info.ledger_phys_footprint_peak) / 1048576, Double(usage.ru_maxrss) / 1048576, note))
    }

    static func save(_ output: LayoutRenderResult, to url: URL) throws {
        try output.data.write(to: url, options: [.atomic])
    }
}

/// One block per line, so any PDF's pages can go through the job.
private struct LineAnalyzer: PageLayoutAnalyzer {
    func analyze(lines: [LayoutLine], image: PageImage) async throws -> LayoutAnalysis {
        LayoutAnalysis(blocks: lines.enumerated().map { LayoutBlock(id: "b\($0.offset)", role: .body, lineIDs: [$0.element.id]) }, usage: nil)
    }
}
