import PDFKit
import PeekTranCore
import SwiftUI

/// "Keep layout" for a PDF: the output choice, the page box, the estimate, the notice about page pictures, the page grid while it
/// runs, and afterwards the save, preview and retry buttons.
struct OutputModePicker: View {
    @ObservedObject var controller: DocumentTranslationController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Two buttons rather than a segmented Picker: a segmented control on macOS ignores a disabled segment.
            // The label sits above the buttons: beside them the English window truncated it to "Out…".
            Text("Output").fixedSize()
            HStack(spacing: 8) {
                modeButton(.reading, title: String(localized: "Reading version (Markdown)"))
                modeButton(.layout, title: String(localized: "Keep layout (PDF) · Beta"))
            }
            if let why = Self.reason(controller.layoutAvailability) {
                Label(why, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if controller.layoutAvailability != .available {
                    Button("Open Settings…") { controller.onOpenSettings?() }.controlSize(.small)
                }
            } else if controller.effectiveOutputMode == .layout {
                Text("Beta: works only with a custom API whose model reads images; notes on rotated pages are not kept; a few chart labels may stay in English; the first Test vision can wrongly report a failure, so press it again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if controller.effectiveOutputMode == .reading {
                Text("You get a reading version (Markdown, with page numbers). The page layout is not kept.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func modeButton(_ mode: PDFOutputMode, title: String) -> some View {
        let selected = controller.effectiveOutputMode == mode
        let usable = mode == .reading || controller.layoutAvailability.isAvailable
        Button(title) { controller.setOutputMode(mode) }
            .buttonStyle(.bordered)
            .tint(selected ? .accentColor : nil)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.18) : .clear))
            .disabled(!usable || controller.isBusy)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .fixedSize()
    }

    static func reason(_ availability: LayoutAvailability) -> String? {
        switch availability {
        case .available: return nil
        case .backendCannotReadImages:
            return String(localized: "Keep layout needs a model that reads images. The current translation backend cannot. Choose a custom API with an image-reading model in Settings → Translation Backend, or use the reading version.")
        case .apiNotConfigured:
            return String(localized: "Keep layout needs a custom API. Finish setting it up in Settings → Translation Backend.")
        case .visionTurnedOff:
            return String(localized: "“Model reads images” is set to No in Settings → Translation Backend.")
        case .visionNotTested:
            return String(localized: "Test image reading first: Settings → Translation Backend → Test vision.")
        case .visionTestFailed:
            return String(localized: "The last image test failed for this model. Choose a model that reads images, or set “Model reads images” to Yes if you know it does.")
        }
    }
}

struct LayoutPanel: View {
    @ObservedObject var session: PDFLayoutSession
    let controller: DocumentTranslationController
    @State private var previewing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(imageNotice, systemImage: controller.destination.leavesPrivateNetwork ? "photo.badge.arrow.down" : "lock")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            switch session.phase {
            case .idle: setup
            case .running: running
            case .finished: finished
            case .stopped(let reason): stopped(reason)
            case .failed(let message):
                Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                buttons(retry: true)
            }
        }
        .sheet(isPresented: $previewing) { PreviewSheet(data: session.output) }
    }

    private var imageNotice: String {
        switch controller.destination {
        case .cloud(let host): return String(localized: "Pictures of the chosen pages and their text are sent to \(host)")
        case .privateNetwork(let host): return String(localized: "Page pictures go to \(host), on this Mac or your network")
        case .onDevice: return String(localized: "Page pictures stay on this Mac")
        }
    }

    // MARK: Setup

    @ViewBuilder private var setup: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Pages")
                TextField("5,6,19-28", text: $session.rangeText).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                Text("of \(session.pageCount)").foregroundStyle(.secondary)
            }
            if let error = session.rangeError {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("File page numbers, not the numbers printed on the pages. Use commas and ranges: 5,6,19-28.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Keep the other pages as they are", isOn: $session.keepOtherPages).font(.callout)
        }
        if let selection = session.selection { estimateView(selection) }
        HStack {
            Button("Start Translation") { controller.startLayout() }
                .keyboardShortcut(.defaultAction).disabled(!session.canStart)
            Button("Choose Another File…") { controller.chooseAnother() }
        }
    }

    @ViewBuilder private func estimateView(_ selection: PageSelection) -> some View {
        if let estimate = session.estimate {
            Text("\(PageWords.pages(selection.count)) · about \(PageWords.requests(estimate.calls)) · input about \(LayoutTimeEstimate.tokenText(estimate.inputTokens)), output about \(LayoutTimeEstimate.tokenText(estimate.outputTokens)) tokens · \(LayoutTimeEstimate.rangeText(seconds: session.secondsRemaining() ?? 0)). An estimate only.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("\(PageWords.pages(selection.count)) · working out the estimate…").font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Running

    @ViewBuilder private var running: some View {
        let total = session.selection?.count ?? 0
        ProgressView(value: Double(min(session.completedInRun, total)), total: Double(max(total, 1)))
        HStack {
            Text("\(min(session.completedInRun, total)) of \(PageWords.pages(total))").monospacedDigit()
            Spacer()
            TimelineView(.periodic(from: .now, by: 5)) { context in
                if let seconds = session.secondsRemaining(now: context.date) { Text("\(LayoutTimeEstimate.rangeText(seconds: seconds)) left").foregroundStyle(.secondary) }
            }
        }
        .font(.callout)
        usageLine
        PageGrid(session: session, open: { controller.openCompare(page: $0) })
        HStack {
            Button("Stop") { controller.stopLayout() }
            compareButton
        }
    }

    private var usageLine: some View {
        Text(usageText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }

    private var usageText: String {
        let u = session.usage
        var text = String(localized: "\(PageWords.requests(u.calls)) · \(LayoutTimeEstimate.tokenText(u.promptTokens)) in, \(LayoutTimeEstimate.tokenText(u.completionTokens)) out")
        if u.callsWithoutUsage > 0 { text += " " + String(localized: "(at least: the service did not report some requests)") }
        return text
    }

    // MARK: Done

    @ViewBuilder private var finished: some View {
        let kept = session.reports.values.filter { if case .keptOriginal = $0.status { return true } else { return false } }.count
        Label(String(localized: "\(PageWords.pages(session.pageStates.values.filter { $0 == .translated }.count)) translated"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        if kept > 0 {
            Text("\(PageWords.pages(kept)) left as they were; point at a page number below for the reason.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        let partial = session.pageStates.filter { if case .partial = $0.value { return true } else { return false } }.keys.sorted()
        if !partial.isEmpty {
            Label(String(localized: "Partly translated: \(partial.map(String.init).joined(separator: ", ")). Part of these pages is still in the original language; point at a page number below for the reason."),
                  systemImage: "circle.lefthalf.filled")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        summary
        PageGrid(session: session, open: { controller.openCompare(page: $0) })
        if session.output != nil {
            HStack {
                Button("Save PDF") { controller.saveLayout() }.disabled(session.output == nil)
                Button("Preview") { previewing = true }
            }
            if let url = session.savedURL {
                Text(url.lastPathComponent).font(.callout).lineLimit(3).truncationMode(.middle).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack {
                    Button("Open") { controller.open(url) }
                    Button("Show in Finder") { controller.reveal(url) }
                }
            }
        }
        buttons(retry: !session.failedPages.isEmpty)
    }

    /// Blocks translated and kept in English, by reason, for the pages done.
    @ViewBuilder private var summary: some View {
        let reports = session.reports.values
        let translated = reports.reduce(0) { $0 + $1.translatedBlocks }
        let kept = reports.reduce(0) { $0 + $1.keptBlocks }
        let seconds = (session.finishedAt ?? Date()).timeIntervalSince(session.startedAt ?? Date())
        VStack(alignment: .leading, spacing: 2) {
            Text("\(translated) text blocks translated, \(kept) kept in English").font(.caption)
            usageLine
            Text("Time: \(Duration.seconds(Int(seconds)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func stopped(_ reason: String?) -> some View {
        if let reason {
            Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Stopped. The pages done are kept for 7 days; starting again only does the rest.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        PageGrid(session: session, open: { controller.openCompare(page: $0) })
        buttons(retry: true)
    }

    private var compareButton: some View {
        Button("Compare Side by Side") { controller.openCompare() }
    }

    @ViewBuilder private func buttons(retry: Bool) -> some View {
        HStack {
            if !session.pageStates.isEmpty { compareButton }
            if retry { Button(session.phase == .finished ? String(localized: "Retry Failed Pages") : String(localized: "Continue")) { controller.retryLayout() } }
            Button("Choose Another File…") { controller.chooseAnother() }
        }
    }
}

/// One cell per chosen page: waiting, working, done, left as it was, failed.
private struct PageGrid: View {
    @ObservedObject var session: PDFLayoutSession
    let open: (Int) -> Void

    var body: some View {
        let pages = session.selection?.pages ?? []
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 4)], spacing: 4) {
                ForEach(pages, id: \.self) { page in
                    let state = session.pageStates[page] ?? .waiting
                    Text("\(page)").font(.caption2).monospacedDigit()
                        .frame(width: 36, height: 22)
                        .background(RoundedRectangle(cornerRadius: 4).fill(color(state).opacity(0.25)))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color(state).opacity(0.7)))
                        .help(help(state, page: page) + " · " + String(localized: "Click to compare with the original"))
                        .onTapGesture { open(page) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(Text("Page \(page): \(help(state, page: page))"))
                }
            }
        }
        .frame(height: min(110, max(28, CGFloat((pages.count + 9) / 10) * 26)))
    }

    private func color(_ state: PDFLayoutSession.PageState) -> Color {
        switch state {
        case .keptOriginal("notSet"): return .orange
        case .waiting: return .gray
        case .working: return .blue
        case .ready, .translated: return .green
        case .partial: return .orange
        case .keptOriginal: return .yellow
        case .failed: return .red
        }
    }

    private func help(_ state: PDFLayoutSession.PageState, page: Int) -> String {
        switch state {
        case .waiting: return String(localized: "Waiting")
        case .working: return String(localized: "Working")
        case .ready: return String(localized: "Translated, waiting to be written")
        case .translated: return String(localized: "Translated")
        case .partial(let why): return String(localized: "Partly translated: \(partialReason(why))")
        case .keptOriginal(let why):
            switch why {
            case "notSet": return String(localized: "Left as it was, not translated: \(partialReason(session.reports[page]?.partialReason ?? ""))")
            case "nothingToTranslate": return String(localized: "Left as it was: nothing to translate")
            case "qualityCheckFailed": return String(localized: "Left as it was: the translation did not pass the page check")
            case "rotatedPage": return String(localized: "Left as it was: rotated pages are not supported")
            default: return String(localized: "Left as it was")
            }
        case .failed(let message):
            switch message {
            case "analysisUnusable": return String(localized: "Failed: the model’s page analysis could not be read")
            case "translationUnusable": return String(localized: "Failed: the model’s translation could not be read")
            default: return String(localized: "Failed: \(message)")
            }
        }
    }

    private func partialReason(_ why: String) -> String {
        switch why {
        case "missingTranslation": return String(localized: "some text got no translation")
        case "busyBackground": return String(localized: "some text is on a picture or a patterned background")
        case "belowMinimumSize": return String(localized: "some translations do not fit at a readable size")
        case "failedSelfCheck": return String(localized: "some translations would have overlapped other text")
        case "unassigned": return String(localized: "the page analysis left some lines out")
        default: return String(localized: "some text could not be set")
        }
    }
}

private struct PreviewSheet: View {
    let data: Data?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 8) {
            PDFPreview(data: data).frame(width: 560, height: 640)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(12)
    }
}

private struct PDFPreview: NSViewRepresentable {
    let data: Data?
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = data.flatMap { PDFDocument(data: $0) }
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {}
}
