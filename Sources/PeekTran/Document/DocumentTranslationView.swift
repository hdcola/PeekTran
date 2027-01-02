import PeekTranCore
import SwiftUI
import UniformTypeIdentifiers

/// The document translation window: drop a file or choose one; it shows the
/// direction and waits for "Start Translation"; then progress, what failed, and
/// the two save buttons.
struct DocumentTranslationView: View {
    @ObservedObject var controller: DocumentTranslationController
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let name = controller.loadingName {
                LoadingView(name: name, controller: controller)
            } else if let job = controller.job {
                JobView(job: job, controller: controller)
            } else {
                DropPrompt(controller: controller, isTargeted: isTargeted)
                Button("Compare Two PDFs…") { controller.onCompareFiles?() }
                if !controller.unsaved.isEmpty { UnsavedList(controller: controller) }
            }
            if let message = controller.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { controller.refreshUnsaved() }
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

private struct LoadingView: View {
    let name: String
    let controller: DocumentTranslationController

    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large)
            Text("Reading “\(name)”…").font(.headline).lineLimit(1).truncationMode(.middle)
            Text("A long document can take a moment. You can cancel, or choose another file.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Cancel") { controller.cancelLoading() }
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .padding(12)
    }
}

/// Translations kept on disk that were never fully saved: recover one to save it without translating again.
private struct UnsavedList: View {
    @ObservedObject var controller: DocumentTranslationController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Unsaved Translations").font(.headline)
            Text("Translated but never saved. Kept on this Mac for 7 days.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(controller.unsaved) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.sourceName).lineLimit(1).truncationMode(.middle)
                    Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                    if !item.canRecover {
                        Text("The original file is no longer there.").font(.caption).foregroundStyle(.orange)
                    } else if !controller.canRecover(item) {
                        Text("Made with another translation backend. Switch back to it in Settings to recover this.")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Recover") { controller.recover(item) }.disabled(!controller.canRecover(item))
                        Button("Discard") { controller.discardUnsaved(item) }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
        }
    }

    private func detail(_ item: DocumentJobStore.SavedProgress) -> String {
        var parts = item.isLayout
            ? [String(localized: "Keep layout") + (item.pages.map { " · " + String(localized: "pages \($0)") } ?? "")]
            : [DocumentLabels.savedParagraphs(item.translatedCount)]
        if let code = item.targetCode { parts.append("→ " + LanguageCatalog.localizedName(for: code)) }
        parts.append(item.modified.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }
}

private struct DropPrompt: View {
    let controller: DocumentTranslationController
    let isTargeted: Bool

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Drop a .txt, .md, .docx, .pdf or .epub file here").font(.headline)
            Text("You choose the languages, then start. The translation is saved next to the original, for example report.en.docx. The original is never changed.")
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
    @ObservedObject var controller: DocumentTranslationController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "doc.text")
                Text(job.sourceURL.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
            }
            directionPickers
            Text(controller.backendName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Label(destinationText, systemImage: destinationIcon).font(.caption).foregroundStyle(.secondary)
            if job.format == .pdf { OutputModePicker(controller: controller) }

            if job.format == .pdf, controller.effectiveOutputMode == .layout, let session = controller.layoutSession {
                LayoutPanel(session: session, controller: controller)
            } else {
                readingBody
            }
        }
        .onChange(of: job.targetCode) { controller.layoutDirectionChanged() }
        .onChange(of: job.sourceCode) { controller.layoutDirectionChanged() }
    }

    @ViewBuilder private var readingBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsProgress {
                // Progress only; no time estimate until the local model's speed has been measured.
                ProgressView(value: Double(job.done + job.failed), total: Double(max(job.total, 1)))
                HStack {
                    Text(DocumentLabels.progress(done: job.done + job.failed, total: job.total)).monospacedDigit()
                    if job.resumedFromSavedProgress > 0 {
                        Text("· \(job.resumedFromSavedProgress) from saved progress").foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .font(.callout)
            }
            if job.failed > 0 {
                Label(DocumentLabels.failed(job.failed), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            phaseView
        }
    }

    private var showsProgress: Bool {
        if case .idle = job.phase { return job.resumedFromSavedProgress > 0 }
        return true
    }

    // MARK: Direction

    private var directionPickers: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("From", selection: sourceBinding) {
                    Text(automaticTitle).tag(String?.none)
                    ForEach(options(including: job.chosenSourceCode), id: \.code) { Text($0.displayName).tag(String?.some($0.code)) }
                }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("To", selection: targetBinding) {
                    ForEach(options(including: targetSelection), id: \.code) { Text($0.displayName).tag($0.code) }
                }
            }
            .disabled(job.isRunning)
            .labelsHidden()
            if let problem = job.directionError {
                Label(problem.errorDescription ?? "", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var automaticTitle: String {
        guard let detected = job.detectedSourceCode else { return String(localized: "Detect automatically") }
        return String(localized: "Detect automatically (\(LanguageCatalog.localizedName(for: detected)))")
    }

    private var targetSelection: String { DocumentLanguages.catalogCode(for: job.targetCode) }

    private func options(including code: String?) -> [LanguageOption] {
        var list = LanguageCatalog.common
        if let code, !list.contains(where: { $0.code == code }) {
            list.append(LanguageOption(code: code, displayName: LanguageCatalog.localizedName(for: code)))
        }
        return list
    }

    private var sourceBinding: Binding<String?> {
        Binding(get: { job.chosenSourceCode }, set: { job.setSource($0) })
    }

    private var targetBinding: Binding<String> {
        Binding(get: { targetSelection }, set: { job.setTarget($0) })
    }

    private var destinationText: String {
        switch controller.destination {
        case .onDevice: return String(localized: "The text stays on this Mac")
        case .privateNetwork(let host): return String(localized: "The text goes to \(host), on this Mac or your network")
        case .cloud(let host): return String(localized: "The text is sent to \(host)")
        }
    }

    private var destinationIcon: String { controller.destination.leavesPrivateNetwork ? "icloud" : "lock" }

    // MARK: Phases

    @ViewBuilder private var phaseView: some View {
        switch job.phase {
        case .idle:
            Text(DocumentLabels.toTranslate(job.total)).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Start Translation") { controller.startTranslation() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(job.directionError != nil)
                Button("Choose Another File…") { controller.chooseAnother() }
            }
        case .translating:
            HStack {
                Button("Stop") { controller.stop() }
                Button("Discard Progress and Stop") { controller.discardProgress() }
            }
        case .translated(let failed):
            Label(DocumentLabels.translatedStatus(saved: Set(job.saved.keys)), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            saveButtons
            HStack {
                if failed > 0 { Button("Retry Failed Paragraphs") { controller.retryOrContinue() } }
                Button("Choose Another File…") { controller.chooseAnother() }
            }
        case .stopped(let reason):
            if let reason {
                Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Stopped. What was translated is kept for 7 days; putting the same file in again continues from here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let reason, TranslationError.isLanguagePackMissingMessage(reason) { languagePackButton }
            HStack {
                Button("Continue") { controller.retryOrContinue() }
                Button("Discard Progress") { controller.discardProgress() }
            }
            if job.canSave { saveButtons }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            if TranslationError.isLanguagePackMissingMessage(message) { languagePackButton }
            HStack {
                Button("Try Again") { controller.retryOrContinue() }
                Button("Choose Another File…") { controller.chooseAnother() }
            }
        }
    }

    /// On its own row so the label is never cut off in the narrow window.
    private var languagePackButton: some View {
        Button("Download Language Packs…") { controller.downloadLanguagePack(source: job.sourceCode, target: job.targetCode) }
    }

    /// Both are always available; saving one does not close the other.
    @ViewBuilder private var saveButtons: some View {
        VStack(alignment: .leading, spacing: 6) {
            saveRow(.translation, title: String(localized: "Save Translation"))
            saveRow(.bilingual, title: String(localized: "Save Bilingual Version"))
        }
    }

    private func saveRow(_ kind: DocumentOutput.Kind, title: String) -> some View {
        // The button, then below it the saved file's name (wrapping) and its buttons, so nothing is cut
        // off in the narrow window.
        VStack(alignment: .leading, spacing: 4) {
            Button(title) { controller.save(kind) }
                .disabled(!job.canSave)
            if let url = job.saved[kind] {
                Text(url.lastPathComponent).font(.callout).lineLimit(3).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack {
                    Button("Open") { controller.open(url) }
                    Button("Show in Finder") { controller.reveal(url) }
                }
            }
        }
    }
}
