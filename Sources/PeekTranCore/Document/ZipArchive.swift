import Foundation

/// Reads and updates a ZIP file with the tools macOS ships (`unzip`, `zip`): no
/// package is added. The archive is untrusted input, so nothing is ever
/// extracted wholesale: the entry list is checked first (names that could
/// leave a folder, links, too many or too large entries are refused), and
/// single entries are read with a size cap. Writing puts changed entries into a
/// copy of the archive; everything else stays byte for byte as it was.
struct ZipArchive {
    struct Entry: Equatable {
        let name: String
        let size: Int
        let isDirectory: Bool
    }

    static let maximumEntries = 10_000
    static let maximumDeclaredBytes = 512 * 1024 * 1024
    static let maximumPartBytes = 32 * 1024 * 1024

    enum Problem: Error, Equatable { case unreadable, unsafe }

    let url: URL
    let entries: [Entry]

    /// Lists and vets the archive. `unsafe` for path traversal, absolute or odd names, links,
    /// and archives that declare too many or too large entries.
    init(url: URL) throws {
        self.url = url
        let listing: Data
        do {
            listing = try SystemProcess.run("/usr/bin/unzip", ["-Z", "--", url.path], outputLimit: 8 * 1024 * 1024)
        } catch { throw Problem.unreadable }
        var found: [Entry] = []
        var declared = 0
        for line in String(decoding: listing, as: UTF8.self).split(separator: "\n") {
            // "-rw-r--r--  3.0 unx   5 t- stor 26-Dec-31 15:58 name with spaces"
            let fields = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard fields.count == 9, fields[0].count == 10, "-dl".contains(fields[0].first!), let size = Int(fields[3]) else { continue }
            let name = String(fields[8])
            if fields[0].first == "l" { throw Problem.unsafe }
            guard Self.isSafe(name) else { throw Problem.unsafe }
            declared += size
            found.append(Entry(name: name, size: size, isDirectory: name.hasSuffix("/")))
            if found.count > Self.maximumEntries || declared > Self.maximumDeclaredBytes { throw Problem.unsafe }
        }
        entries = found
    }

    /// A name that stays inside the folder it is unpacked to: relative, no `..`, no
    /// backslash, no control characters.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count < 1024, !name.hasPrefix("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: false).dropLast(name.hasSuffix("/") ? 1 : 0)
            .contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    /// `unzip` reads entry names as patterns.
    static func escapedPattern(_ name: String) -> String {
        var out = ""
        for character in name {
            if "[]*?\\".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }

    func contains(_ name: String) -> Bool { entries.contains { $0.name == name } }

    /// One entry's bytes; never more than `maximumPartBytes`.
    func read(_ name: String) throws -> Data {
        guard let entry = entries.first(where: { $0.name == name }), !entry.isDirectory, entry.size <= Self.maximumPartBytes else {
            throw Problem.unreadable
        }
        do {
            return try SystemProcess.run("/usr/bin/unzip", ["-p", "--", url.path, Self.escapedPattern(name)], outputLimit: Self.maximumPartBytes)
        } catch { throw Problem.unreadable }
    }

    /// A copy of the archive with `parts` (entry name → new bytes) put in place of the
    /// entries of the same name. `parts` names must already be entries of the archive.
    func replacing(_ parts: [String: Data]) throws -> Data {
        let original = try Data(contentsOf: url)
        guard !parts.isEmpty else { return original }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("peektran-zip-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let copy = work.appendingPathComponent("out.zip")
        try original.write(to: copy)
        let content = work.appendingPathComponent("content", isDirectory: true)
        for (name, data) in parts {
            guard contains(name), Self.isSafe(name) else { throw Problem.unsafe }
            let file = content.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        // zip stores what is under the current directory; the archive is given by its full path.
        do {
            _ = try SystemProcess.run(
                "/usr/bin/zip", ["-X", "-q", copy.path] + parts.keys.sorted(), currentDirectory: content,
                outputLimit: 1024 * 1024, timeout: 120)
        } catch { throw Problem.unreadable }
        return try Data(contentsOf: copy)
    }
}
