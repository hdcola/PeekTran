import AppKit
import PeekTranCore
import SwiftUI
import UniformTypeIdentifiers

/// "Compare Two PDFs": the original and an exported translation, chosen from disk and shown in the side-by-side window.
/// Everything happens on this Mac: no model is asked and nothing is sent or written.
@MainActor
final class FileCompareController: ObservableObject {
    static let lastLanguageKey = "org.hdcola.peektran.lastComparedLanguage"

    @Published private(set) var selection = PDFPairSelection()
    @Published private(set) var errorMessage: String?
    /// The error already asks whether the files are the wrong way round: the separate hint would say it twice.
    @Published private(set) var errorSuggestsSwap = false
    /// The pages are being matched.
    @Published private(set) var isOpening = false

    var onShow: ((CompareModel) -> Void)?
    private var task: Task<Void, Never>?
    private let languages: LanguagePreferences
    private let defaults: UserDefaults

    init(languages: LanguagePreferences, defaults: UserDefaults = .standard) {
        self.languages = languages
        self.defaults = defaults
    }

    var original: URL? { selection.original?.url }
    var translation: URL? { selection.translation?.url }

    /// Only for two files the user chose: the check reads the files, and reading one PeekTran found itself would make
    /// macOS ask for the folder before the user asked for anything.
    var looksSwapped: Bool {
        guard let original = selection.original, !original.isAutomatic,
              let translation = selection.translation, !translation.isAutomatic else { return false }
        return PDFFilePair.looksSwapped(original: original.url, translation: translation.url)
    }

    private var finder: PDFPairFinder {
        PDFPairFinder(lastTag: defaults.string(forKey: Self.lastLanguageKey), myLanguageCode: languages.myLanguageCode,
                      otherCodes: [languages.foreignLanguageCode])
    }

    func set(_ url: URL, for side: PDFPairSelection.Side) {
        cancel()
        selection.choose(url, for: side, finder: finder)
    }

    func chooseTranslation(_ url: URL) {
        cancel()
        selection.chooseTranslation(url)
    }

    func swap() {
        cancel()
        selection.swap()
    }

    func choose(_ side: PDFPairSelection.Side) {
        let isOriginal = side == .original
        let panel = NSOpenPanel()
        panel.message = isOriginal ? String(localized: "Choose the original PDF") : String(localized: "Choose the translated PDF")
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // An exported translation is usually beside its original.
        panel.directoryURL = (isOriginal ? translation : original)?.deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set(url, for: side)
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
                    if let tag = self.finder.languageTag(of: pair.translation) { self.defaults.set(tag, forKey: Self.lastLanguageKey) }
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
            row("Original", side: .original)
            row("Translation", side: .translation)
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

    private func row(_ title: LocalizedStringKey, side: PDFPairSelection.Side) -> some View {
        let pick = controller.selection[side]
        let notFound = controller.selection.notFound == side && pick == nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                if pick?.isAutomatic == true {
                    Label("Matched automatically", systemImage: "wand.and.stars").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Group {
                    if let pick {
                        Text(verbatim: pick.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    } else if notFound {
                        Text("No matching file found beside it").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("No file chosen").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(pick?.isAutomatic == true || notFound ? "Choose Other File…" : "Choose File…") { controller.choose(side) }
            }
            if side == .translation, let pick, pick.isAutomatic, controller.selection.translations.count > 1 {
                Picker("Language", selection: Binding(get: { pick.url }, set: { controller.chooseTranslation($0) })) {
                    ForEach(controller.selection.translations, id: \.url) { found in
                        Text(verbatim: LanguageCatalog.localizedName(for: found.tag)).tag(found.url)
                    }
                }
                .fixedSize()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in controller.set(url, for: side) }
            }
            return true
        }
    }
}
