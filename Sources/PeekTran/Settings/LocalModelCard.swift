import PeekTranCore
import SwiftUI

/// One downloadable local model: name, summary, size/memory, and the
/// download / progress / delete controls. Shared by the Model Library page and
/// the onboarding backend step.
struct LocalModelCard: View {
    @ObservedObject var backend: TranslationBackendConfiguration
    let variant: ModelVariant
    /// Show the "Use this model" control (Model Library), not just download.
    var showsSelection = true

    @State private var errorMessage: String?
    @State private var confirmingDelete = false

    private var downloads: ModelDownloadManager { backend.downloads }
    private var isDownloaded: Bool { downloads.isDownloaded(variant) }
    private var isDownloading: Bool { downloads.isDownloading(variant) }
    private var isSelected: Bool { backend.localVariant.id == variant.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(variant.displayName).font(.system(size: 13, weight: .semibold))
                if isSelected && showsSelection { StatusPill(text: "In use", tone: .good) }
                Spacer()
                statusControls
            }
            Text(variant.summary).font(.caption).foregroundStyle(.secondary)
            Text("Download \(sizeText) · about \(memoryText) of memory when loaded")
                .font(.caption)
                .foregroundStyle(.tertiary)
            if isDownloading { progressView }
            if let warning = diskWarning {
                Text(warning).font(.caption).foregroundStyle(.orange)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .confirmationDialog("Delete \(variant.displayName)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                try? downloads.deleteCachedModel(for: variant)
                backend.objectWillChange.send()
            }
        } message: {
            Text("The file is removed from this Mac. You can download it again later.")
        }
    }

    @ViewBuilder private var statusControls: some View {
        if isDownloading {
            Button("Cancel") { downloads.cancelDownload(for: variant) }
        } else if isDownloaded {
            HStack(spacing: 8) {
                StatusPill(text: "Downloaded", tone: .good)
                if showsSelection && !isSelected {
                    Button("Use") { backend.selectLocalVariant(variant) }
                }
                Button("Delete…") { confirmingDelete = true }
            }
        } else {
            HStack(spacing: 8) {
                StatusPill(text: "Not downloaded", tone: .neutral)
                Button("Download", action: startDownload)
                    .disabled(diskWarning != nil)
            }
        }
    }

    private var progressView: some View {
        VStack(alignment: .leading, spacing: 3) {
            ProgressView(value: downloads.downloadProgress[variant.id] ?? 0)
            if let stats = downloads.downloadStats[variant.id] {
                Text(stats.summaryLine).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Preparing download…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var diskWarning: String? {
        guard !isDownloaded, !isDownloading else { return nil }
        return downloads.insufficientDiskSpaceWarning(for: variant)?.errorDescription
    }

    private var sizeText: String {
        let mb = Double(variant.approximateSizeMB)
        return mb >= 1024
            ? String(localized: "\(mb / 1024, specifier: "%.2f") GB", locale: AppLanguage.formattingLocale)
            : String(localized: "\(mb, specifier: "%.0f") MB", locale: AppLanguage.formattingLocale)
    }

    private var memoryText: String {
        let mb = Double(variant.memoryMB ?? variant.approximateSizeMB)
        return String(localized: "\(mb / 1024, specifier: "%.1f") GB", locale: AppLanguage.formattingLocale)
    }

    private func startDownload() {
        errorMessage = nil
        // Choosing to download a model means the user wants this one.
        if showsSelection { backend.selectLocalVariant(variant) }
        Task {
            do {
                _ = try await downloads.ensureDownloaded(variant)
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
            backend.objectWillChange.send()
        }
    }
}
