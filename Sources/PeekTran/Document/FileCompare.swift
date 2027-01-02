import AppKit
import PeekTranCore
import SwiftUI
import UniformTypeIdentifiers

/// "Compare Two PDFs": the original and an exported translation, chosen from disk and shown in the side-by-side window.
/// Everything happens on this Mac: no model is asked and nothing is sent or written.
@MainActor
final class FileCompareController: ObservableObject {
    @Published private(set) var original: URL?
    @Published private(set) var translation: URL?
    @Published private(set) var errorMessage: String?
    /// The error already asks whether the files are the wrong way round: the separate hint would say it twice.
    @Published private(set) var errorSuggestsSwap = false
    /// The pages are being matched.
    @Published private(set) var isOpening = false

    var onShow: ((CompareModel) -> Void)?
    private var task: Task<Void, Never>?

    var looksSwapped: Bool {
        guard let original, let translation else { return false }
        return PDFFilePair.looksSwapped(original: original, translation: translation)
    }

    func setOriginal(_ url: URL) { cancel(); original = url }
    func setTranslation(_ url: URL) { cancel(); translation = url }

    func swap() {
        cancel()
        (original, translation) = (translation, original)
    }

    func choose(original isOriginal: Bool) {
        let panel = NSOpenPanel()
        panel.message = isOriginal ? String(localized: "Choose the original PDF") : String(localized: "Choose the translated PDF")
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // An exported translation is usually beside its original.
        panel.directoryURL = (isOriginal ? translation : original)?.deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if isOriginal { setOriginal(url) } else { setTranslation(url) }
    }

    func compare() {
        guard let original, let translation, !isOpening else { return }
        errorMessage = nil
        errorSuggestsSwap = false
        isOpening = true
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> (PDFFilePair, PDFFilePair.Match) in
                let pair = try PDFFilePair.open(original: original, translation: translation)
                return (pair, try pair.matchPages())
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled else { return }
            self.isOpening = false
            switch result {
            case .success(let (pair, match)):
                if let model = CompareModel(pair: pair, match: match) {
                    self.onShow?(model)
                } else {
                    self.errorMessage = String(localized: "These files could not be shown side by side. The original may not allow its pages to be rearranged.")
                }
            case .failure(let error):
                self.errorMessage = error.localizedDescription
                if case .translationLonger? = error as? PDFPairError { self.errorSuggestsSwap = true }
            }
        }
    }

    /// The window closed, or another file was chosen.
    func cancel() {
        task?.cancel()
        task = nil
        isOpening = false
        errorMessage = nil
        errorSuggestsSwap = false
    }
}

struct FileCompareView: View {
    @ObservedObject var controller: FileCompareController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a PDF and its translation to read them side by side. Nothing is sent anywhere and no model is used.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            row("Original", url: controller.original, isOriginal: true, set: controller.setOriginal)
            row("Translation", url: controller.translation, isOriginal: false, set: controller.setTranslation)
            if controller.looksSwapped, !controller.errorSuggestsSwap {
                Label("These look like they are the wrong way round.", systemImage: "arrow.up.arrow.down")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let message = controller.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Swap") { controller.swap() }.disabled(controller.original == nil && controller.translation == nil)
                Spacer()
                if controller.isOpening {
                    ProgressView().controlSize(.small)
                    Text("Matching pages…").font(.caption).foregroundStyle(.secondary)
                }
                Button("Compare Side by Side") { controller.compare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.original == nil || controller.translation == nil || controller.isOpening)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func row(_ title: LocalizedStringKey, url: URL?, isOriginal: Bool, set: @escaping (URL) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            HStack {
                Group {
                    if let url { Text(verbatim: url.lastPathComponent) } else { Text("No file chosen").foregroundStyle(.secondary) }
                }
                .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Choose File…") { controller.choose(original: isOriginal) }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in set(url) }
            }
            return true
        }
    }
}
