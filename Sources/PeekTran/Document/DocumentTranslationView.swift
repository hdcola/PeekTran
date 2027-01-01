import PeekTranCore
import SwiftUI
import UniformTypeIdentifiers

/// The document translation window: drop a file or choose one; shows
/// progress, what failed, and where the result went.
struct DocumentTranslationView: View {
    @ObservedObject var controller: DocumentTranslationController
    @AppStorage(DocumentTranslationController.bilingualKey) private var bilingual = false
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let job = controller.job {
                JobView(job: job, controller: controller)
                if job.supportsBilingual {
                    Toggle("Bilingual: original paragraph, then its translation", isOn: $bilingual)
                        .toggleStyle(.checkbox)
                        .onChange(of: bilingual) { _, value in job.bilingual = value }
                } else {
                    Text("Word files are translated in place; there is no bilingual layout for them yet.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                DropPrompt(controller: controller, isTargeted: isTargeted)
            }
            if let message = controller.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in controller.begin(url) }
            }
            return true
        }
    }
}

private struct DropPrompt: View {
    let controller: DocumentTranslationController
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Drop a .txt, .md or .docx file here").font(.headline)
            Text("The translation is saved next to the original, for example report.zh-Hans.docx. The original is never changed.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose File…") { controller.chooseDocument() }
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).strokeBorder(
            isTargeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
    }
}

private struct JobView: View {
    @ObservedObject var job: DocumentTranslationJob
    let controller: DocumentTranslationController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: job.format == .docx ? "doc.richtext" : "doc.text")
                Text(job.sourceURL.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
            }
            Text(directionText).font(.callout).foregroundStyle(.secondary)
            Text(controller.backendName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Label(destinationText, systemImage: destinationIcon).font(.caption).foregroundStyle(.secondary)

            // Progress only; no time estimate until the local model's speed has been measured.
            ProgressView(value: Double(job.done + job.failed), total: Double(max(job.total, 1)))
            HStack {
                Text("\(job.done + job.failed) / \(job.total) paragraphs").monospacedDigit()
                if job.resumedFromSavedProgress > 0 {
                    Text("· \(job.resumedFromSavedProgress) from saved progress").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout)
            if job.failed > 0 {
                Label("\(job.failed) paragraphs could not be translated and keep their original text", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            phaseView
        }
    }

    private var directionText: String {
        let source = job.sourceCode.map { LanguageCatalog.localizedName(for: $0) } ?? String(localized: "Unknown language")
        return "\(source) → \(LanguageCatalog.localizedName(for: job.targetCode))"
    }

    private var destinationText: String {
        switch controller.destination {
        case .onDevice: return String(localized: "The text stays on this Mac")
        case .privateNetwork(let host): return String(localized: "The text goes to \(host), on this Mac or your network")
        case .cloud(let host): return String(localized: "The text is sent to \(host)")
        }
    }

    private var destinationIcon: String { controller.destination.leavesPrivateNetwork ? "icloud" : "lock" }

    @ViewBuilder private var phaseView: some View {
        switch job.phase {
        case .idle:
            EmptyView()
        case .translating:
            HStack {
                Button("Stop") { controller.stop() }
                Button("Discard Progress and Stop") { controller.discardProgress() }
            }
        case .completed(let output):
            Label("Done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            outputButtons(output)
        case .completedWithFailures(let output, _):
            outputButtons(output)
            Button("Retry Failed Paragraphs") { controller.retryOrContinue() }
        case .stopped(let reason):
            if let reason {
                Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Stopped. What was translated is saved; choosing the same file later continues from here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Continue") { controller.retryOrContinue() }
                Button("Save What Is Translated") { controller.savePartial() }
                Button("Discard Progress") { controller.discardProgress() }
            }
            if let partial = job.partialOutput { outputButtons(partial) }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { controller.retryOrContinue() }
        case .needsSaveLocation(let folder):
            Label("Cannot save the translation in \(folder). Choose another place.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button("Save As…") { controller.saveAs() }
        }
    }

    private func outputButtons(_ output: URL) -> some View {
        HStack {
            Text(output.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Open") { controller.open(output) }
            Button("Show in Finder") { controller.reveal(output) }
        }
    }
}
