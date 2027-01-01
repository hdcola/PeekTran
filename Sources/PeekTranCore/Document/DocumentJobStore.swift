import CryptoKit
import Foundation

/// Where a document translation keeps its progress, so a stopped or crashed
/// one can go on: one folder per document and direction under Application
/// Support, holding a `manifest.json` and a `translations.jsonl` (one finished
/// segment per line, appended as it is done).
///
/// The folder holds the document's text, so: it is private to the user
/// (0700/0600), it is deleted when the translation has been exported, and a
/// leftover one is deleted after seven days (`purgeExpired`).
public final class DocumentJobStore: @unchecked Sendable {
    public static let retention: TimeInterval = 7 * 24 * 3600

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("org.hdcola.peektran/DocumentJobs", isDirectory: true)
    }

    public let directory: URL
    private let translationsURL: URL
    private let lock = NSLock()
    private var entries: [String: String] = [:]
    private let sourceName: String
    private let details: Details

    /// What the manifest records besides the name, so an unsaved translation can be listed and
    /// picked up again later (the original's location, its direction and the backend it used).
    public struct Details: Sendable, Equatable {
        public var sourcePath: String?
        public var sourceCode: String?
        public var targetCode: String?
        public var backendIdentity: String?
        /// `"layout"` for a layout-preserving PDF job; nil for the reading version.
        public var mode: String?
        /// The page box's text of a layout job ("5,6,19-28").
        public var pages: String?
        public init(sourcePath: String? = nil, sourceCode: String? = nil, targetCode: String? = nil, backendIdentity: String? = nil,
                    mode: String? = nil, pages: String? = nil) {
            self.mode = mode
            self.pages = pages
            self.sourcePath = sourcePath
            self.sourceCode = sourceCode
            self.targetCode = targetCode
            self.backendIdentity = backendIdentity
        }
    }

    /// `identity` decides which folder: the same document text, languages and
    /// backend always find the same one.
    public init(root: URL = defaultRoot, identity: String, sourceName: String, details: Details = Details()) {
        directory = root.appendingPathComponent(Self.hash(identity), isDirectory: true)
        translationsURL = directory.appendingPathComponent("translations.jsonl")
        self.sourceName = sourceName
        self.details = details
        load()
    }

    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var count: Int { lock.withLock { entries.count } }

    /// What a segment's translation is stored under: the same text translated
    /// by another backend, model or into another language is another entry.
    public static func key(body: String, sourceCode: String?, targetCode: String, backend: String) -> String {
        hash([backend, sourceCode ?? "", targetCode, body].joined(separator: "\u{1}"))
    }

    public func lookup(_ key: String) -> String? { lock.withLock { entries[key] } }

    public func store(key: String, translation: String) {
        lock.withLock {
            guard entries[key] == nil else { return }
            entries[key] = translation
            do {
                try prepareDirectory()
                let line = try JSONEncoder().encode(Entry(k: key, t: translation)) + Data("\n".utf8)
                if let handle = try? FileHandle(forWritingTo: translationsURL) {
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                } else {
                    try line.write(to: translationsURL)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: translationsURL.path)
                }
            } catch {
                // Progress that cannot be saved only costs the resume; the translation goes on.
            }
        }
    }

    /// Removes the folder (after a successful export, or when the user discards the progress).
    public func delete() {
        lock.withLock {
            entries.removeAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Removes the folders that were not touched for `retention` seconds.
    @discardableResult
    public static func purgeExpired(root: URL = defaultRoot, now: Date = Date(), retention: TimeInterval = retention) -> Int {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return 0 }
        var removed = 0
        for folder in folders {
            let files = (try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let dates = ([folder] + files).compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
            guard let newest = dates.max(), now.timeIntervalSince(newest) > retention else { continue }
            if (try? manager.removeItem(at: folder)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: - Unsaved translations

    /// A translation kept on disk that was never fully saved: what the recovery list shows.
    public struct SavedProgress: Identifiable, Equatable, Sendable {
        public var id: String { folder.lastPathComponent }
        public let folder: URL
        public let sourceName: String
        /// Where the original was; `nil` for a folder made by an older version (it cannot be recovered).
        public let sourcePath: String?
        public let targetCode: String?
        public let backendIdentity: String?
        public let translatedCount: Int
        public let modified: Date
        /// `"layout"` for a layout-preserving PDF job.
        public var mode: String? = nil
        public var pages: String? = nil
        public var isLayout: Bool { mode == "layout" }

        public var sourceURL: URL? { sourcePath.map { URL(fileURLWithPath: $0) } }
        public var canRecover: Bool {
            guard let sourceURL else { return false }
            return FileManager.default.fileExists(atPath: sourceURL.path)
        }
    }

    /// The folders that hold translated paragraphs, newest first. Empty folders are not listed.
    public static func listSavedProgress(root: URL = defaultRoot) -> [SavedProgress] {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let decoder = JSONDecoder()
        var result: [SavedProgress] = []
        for folder in folders {
            let translations = folder.appendingPathComponent("translations.jsonl")
            guard let data = try? Data(contentsOf: translations),
                  let manifestData = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                  let manifest = try? decoder.decode(Manifest.self, from: manifestData) else { continue }
            let count = data.split(separator: UInt8(ascii: "\n")).filter { (try? decoder.decode(Entry.self, from: Data($0))) != nil }.count
            guard count > 0 else { continue }
            let modified = (try? translations.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? manifest.created
            result.append(SavedProgress(
                folder: folder, sourceName: manifest.sourceName, sourcePath: manifest.sourcePath,
                targetCode: manifest.targetCode, backendIdentity: manifest.backendIdentity,
                translatedCount: count, modified: modified, mode: manifest.mode, pages: manifest.pages))
        }
        return result.sorted { $0.modified > $1.modified }
    }

    /// Removes one listed folder (the user discards it). Only folders directly under `root` are touched.
    public static func discard(_ progress: SavedProgress, root: URL = defaultRoot) {
        guard progress.folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: progress.folder)
    }

    // MARK: -

    private struct Entry: Codable { let k: String; let t: String }
    private struct Manifest: Codable {
        let sourceName: String
        let created: Date
        // Added later: a folder made by an older version lacks them and cannot be recovered from the list.
        var sourcePath: String?
        var sourceCode: String?
        var targetCode: String?
        var backendIdentity: String?
        var mode: String?
        var pages: String?
    }

    private func prepareDirectory() throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: directory.path) else { return }
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let manifest = try JSONEncoder().encode(Manifest(
            sourceName: sourceName, created: Date(), sourcePath: details.sourcePath, sourceCode: details.sourceCode,
            targetCode: details.targetCode, backendIdentity: details.backendIdentity,
            mode: details.mode, pages: details.pages))
        let url = directory.appendingPathComponent("manifest.json")
        try manifest.write(to: url)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func load() {
        guard let data = try? Data(contentsOf: translationsURL) else { return }
        let decoder = JSONDecoder()
        for line in data.split(separator: UInt8(ascii: "\n")) {
            // A line cut off by a crash is skipped.
            if let entry = try? decoder.decode(Entry.self, from: Data(line)) { entries[entry.k] = entry.t }
        }
    }
}
