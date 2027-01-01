import AppKit
import PeekTranCore
import SwiftUI

/// Content of `SelectionTranslationPanel`: a language-direction header, the
/// editable source pane, the result pane, and a footer with status and
/// actions.
///
/// The panel (and so this view) is created once by
/// `SelectionTranslationController` and only ever hidden/shown.
struct SelectionTranslationView: View {
    @ObservedObject var controller: SelectionTranslationController
    @ObservedObject var translator: SelectionTranslator
    @ObservedObject var speaker: SelectionSpeaker
    @State private var copyConfirmation: CopyConfirmation?

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(spacing: 8) {
                // Capped at roughly five lines: the source is context, the
                // translation is what's being read, so a long selection
                // scrolls inside its own card instead of crowding out the
                // result.
                HStack(alignment: .top, spacing: 0) {
                    PanelTextView(
                        text: $translator.sourceText,
                        isEditable: true,
                        placeholder: String(localized: "Type or paste text to translate, then press ⏎"),
                        fontSize: 13,
                        textColor: .secondaryLabelColor,
                        lineSpacing: 2,
                        focusRequest: controller.sourceFocusRequest,
                        fitsContentHeight: true,
                        onSubmit: { translator.translate() },
                        onCancel: { controller.hidePanel() }
                    )
                    .frame(minHeight: 44, maxHeight: 110)
                    speakButton(.source, text: translator.sourceText)
                }
                .clipped()
                .background(paneBackground)
                if let notice = controller.notice {
                    noticeBanner(notice)
                }
                HStack(alignment: .top, spacing: 0) {
                    resultPane
                    speakButton(.result, text: translator.resultText, disabled: translator.isBusy)
                }
                .clipped()
                .background(paneBackground)
                // Over the bottom of the translation it refers to, clear of
                // the footer's buttons.
                .copyConfirmation($copyConfirmation)
            }
            .padding(.horizontal, 12)
            footer
        }
        .frame(minWidth: 420, maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(.regularMaterial)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        // The panel's (hidden) title bar would otherwise push everything
        // down, leaving an empty band above the header.
        .ignoresSafeArea()
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "character.book.closed")
                .foregroundStyle(.secondary)
            Text(sourceLanguageLabel)
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            targetMenu
            Spacer()
            backendLabel
            Button {
                controller.hidePanel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    /// Picks a target for this selection only — `SelectionTranslator.load(_:)`
    /// goes back to the automatic direction for the next one.
    private var targetMenu: some View {
        Menu {
            Button("Automatic (\(LanguageCatalog.localizedName(for: automaticTargetCode)))") {
                translator.targetOverrideCode = nil
                translator.translate()
            }
            Divider()
            ForEach(LanguageCatalog.common) { option in
                Button(option.displayName) {
                    translator.targetOverrideCode = option.code
                    translator.translate()
                }
            }
        } label: {
            Text(LanguageCatalog.localizedName(for: translator.targetCode))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Language to translate into. Default: My language is translated into the foreign language, any other language into My language.")
    }

    private var sourceLanguageLabel: String {
        guard translator.translatedSourceText != nil else { return String(localized: "Auto-detect") }
        guard let code = translator.detectedSourceCode else { return String(localized: "Not recognized") }
        return LanguageCatalog.localizedName(for: code)
    }

    /// What the automatic direction would pick for the current source text.
    private var automaticTargetCode: String {
        SelectionLanguageDirection.targetCode(
            forDetected: translator.detectedSourceCode,
            myLanguageCode: translator.myLanguageCode,
            foreignLanguageCode: translator.foreignLanguageCode
        )
    }

    /// The backend in use; clicking it opens Settings to change it.
    private var backendLabel: some View {
        Button {
            controller.openSettings()
        } label: {
            Text(controller.currentBackendName)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .buttonStyle(.plain)
        .layoutPriority(-1)
        .foregroundStyle(.secondary)
        .help(Text("Translation backend — click to open Settings"))
    }

    // MARK: - Notice

    @ViewBuilder
    private func noticeBanner(_ notice: SelectionTranslationController.Notice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            switch notice {
            case .accessibilityNeeded:
                Text("Accessibility permission is not granted, so selected text cannot be read automatically. Copy it with ⌘C first, then paste it above with ⌘V.")
                Spacer(minLength: 4)
                Button("Grant Access") { controller.openAccessibilitySettings() }
            case .screenRecordingNeeded:
                Text("Translate screenshot needs Screen Recording permission. After granting it, press the shortcut again.")
                Spacer(minLength: 4)
                Button("Grant Access") { controller.openScreenRecordingSettings() }
            case .recognizing:
                ProgressView().controlSize(.small)
                Text("Recognizing text… the first time can take up to a minute.")
                Spacer(minLength: 4)
            case .recognitionFailed:
                Text("Text recognition failed. Please try again; if it keeps failing, restart PeekTran.")
                Spacer(minLength: 4)
            case .nothingRecognized:
                Text("No text was recognized in the selected area.")
                Spacer(minLength: 4)
            case .captureFailed:
                Text("Capturing the screen failed. Please try again.")
                Spacer(minLength: 4)
            case .speechLanguageUnknown:
                Text("The language of this text could not be determined, so a voice for reading it aloud cannot be chosen.")
                Spacer(minLength: 4)
            case .voiceUnavailable(let language):
                Text("No reading voice is available for “\(language)”. Click “Get Language Pack” to open System Settings and download one from the menu next to “System Voice”.")
                Spacer(minLength: 4)
                Button("Get Language Pack") { controller.openSpokenContentSettings() }
            }
            Button {
                controller.dismissNotice()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Speech

    private func speakButton(_ target: SelectionSpeaker.Target, text: String, disabled: Bool = false) -> some View {
        let isSpeaking = speaker.speaking == target
        let name = target == .source ? String(localized: "Source text") : String(localized: "Translation")
        return Button {
            controller.speak(target)
        } label: {
            Image(systemName: isSpeaking ? "stop.circle" : "play.circle")
                .foregroundStyle(.secondary)
                .padding(6)
        }
        .buttonStyle(.plain)
        // Stopping stays possible even if the source was emptied mid-reading.
        .disabled(!isSpeaking && (disabled || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        .help(isSpeaking ? String(localized: "Stop reading aloud") : String(localized: "Read \(name) aloud"))
        .accessibilityLabel(isSpeaking ? String(localized: "Stop reading aloud") : String(localized: "Read \(name) aloud"))
    }

    // MARK: - Result

    /// Only the failure message has buttons; the other placeholders must not swallow clicks.
    private var isFailed: Bool {
        if case .failed = translator.phase { return true }
        return false
    }

    @ViewBuilder
    private var resultPane: some View {
        ZStack(alignment: .topLeading) {
            if let table = translator.translatedTable {
                TableResultView(table: table)
                    .opacity(translator.isResultStale ? 0.55 : 1)
            } else {
                PanelTextView(
                    text: .constant(translator.resultText),
                    isEditable: false,
                    fontSize: 15,
                    lineSpacing: 4,
                    paragraphSpacing: 6,
                    onCancel: { controller.hidePanel() }
                )
                .opacity(translator.isResultStale ? 0.55 : 1)
            }
            if translator.resultText.isEmpty {
                resultPlaceholder
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .allowsHitTesting(isFailed)
            }
        }
        .frame(minHeight: 90, maxHeight: .infinity)
    }

    private var paneBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.primary.opacity(0.05))
    }

    @ViewBuilder
    private var resultPlaceholder: some View {
        switch translator.phase {
        case .translating:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Translating…")
            }
            .foregroundStyle(.secondary)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message).foregroundStyle(.red)
                if TranslationError.isLanguagePackMissingMessage(message) {
                    Button("Download Language Packs…") {
                        controller.downloadLanguagePack(source: translator.detectedSourceCode, target: translator.targetCode)
                    }
                        .controlSize(.small)
                } else {
                    Button("Open Settings…") { controller.openSettings() }
                        .controlSize(.small)
                }
            }
        case .idle, .completed:
            Group {
                if translator.wasStopped {
                    Text("Stopped before any text arrived")
                } else {
                    Text("The translation will appear here")
                }
            }
            .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            footerStatus
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                // Take the width before the spacer does, so the key hints stay on one line.
                .layoutPriority(1)
            Spacer(minLength: 0)
            if translator.isBusy {
                Button("Stop") { translator.stop() }
                    .fixedSize()
            }
            Button("Copy Translation") { copyResult() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help(Text(verbatim: String(localized: "Copy Translation") + " (⇧⌘C)"))
                .disabled(translator.resultText.isEmpty)
                .fixedSize()
            Button("Translate") { translator.translate() }
                .disabled(translator.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .fixedSize()
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var footerStatus: some View {
        if translator.isResultStale {
            Text("Source text changed · ⏎ to translate again")
        } else if translator.wasStopped {
            Text("Stopped · the translation is incomplete · ⏎ to translate again")
        } else if case .failed(let message) = translator.phase, !translator.resultText.isEmpty {
            Text(message).foregroundStyle(.red)
        } else if let failed = translator.translatedTable?.failedCount, failed > 0, !translator.isBusy {
            Text(DocumentLabels.failedCells(failed))
                .foregroundStyle(.orange)
        } else if translator.isBusy, !translator.resultText.isEmpty {
            Text("Translating…")
        } else {
            KeyHintRow(hints: [
                KeyHint(key: "⏎", action: String(localized: "Translate")),
                KeyHint(key: "⇧⏎", action: String(localized: "New line")),
                KeyHint(key: String(localized: "esc"), action: String(localized: "Close")),
            ])
        }
    }

    private func copyResult() {
        if let table = translator.translatedTable {
            TablePasteboard.copy(table.rows)
            copyConfirmation = CopyConfirmation(message: String(localized: "Table copied — paste it into Excel or Numbers"))
        } else {
            Clipboard.copy(translator.resultText)
            copyConfirmation = CopyConfirmation(message: String(localized: "Translation copied"))
        }
    }
}
