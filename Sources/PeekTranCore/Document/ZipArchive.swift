import Foundation

/// Reads and updates a ZIP file with the tools macOS ships (`unzip`, `zip`) and a
/// small reader of the central directory: no package is added. The archive is untrusted input, so nothing is ever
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

    enum Problem: Error, Equatable {
        /// Not a ZIP file at all (or cut off).
        case notZip
        /// The central directory is inconsistent, or reading a part failed.
        case unreadable
        /// Password-protected entries.
        case encrypted
        case unsafe
    }

    let url: URL
    let entries: [Entry]

    /// Reads the central directory of the archive itself rather than the text `unzip -Z`
    /// prints: that layout differs with the tool that made the file (Info-ZIP, Word,
    /// python-docx and textutil write different "made by" systems and attribute fields).
    /// Every entry is checked; one that cannot be understood is refused, never skipped.
    /// `unsafe` for path traversal, absolute or odd names, duplicate names, links, ZIP64
    /// and archives that declare too many or too large entries.
    init(url: URL) throws {
        self.url = url
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw Problem.unreadable }
        func u16(_ at: Int) -> Int { Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

        // End of central directory record: the last "PK\5\6" (a comment may follow it).
        guard data.count >= 22 else { throw Problem.notZip }
        var eocd: Int?
        var position = data.count - 22
        let lowest = max(0, data.count - 22 - 65535)
        while position >= lowest {
            if u32(position) == 0x0605_4b50 { eocd = position; break }
            position -= 1
        }
        guard let end = eocd else { throw Problem.notZip }
        let count = u16(end + 10), directorySize = u32(end + 12), directoryOffset = u32(end + 16)
        // ZIP64 (a marker value in a field) is not something a Word file needs.
        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF { throw Problem.unsafe }
        if count > Self.maximumEntries { throw Problem.unsafe }
        guard directoryOffset + directorySize <= end else { throw Problem.unreadable }

        var found: [Entry] = []
        var names = Set<String>()
        var declared = 0
        var at = directoryOffset
        for _ in 0..<count {
            guard at + 46 <= data.count, u32(at) == 0x0201_4b50 else { throw Problem.unreadable }
            let flags = u16(at + 8), size = u32(at + 24)
            let nameLength = u16(at + 28), extraLength = u16(at + 30), commentLength = u16(at + 32)
            let madeBy = u16(at + 4) >> 8, attributes = u32(at + 38)
            guard at + 46 + nameLength + extraLength + commentLength <= data.count else { throw Problem.unreadable }
            if flags & 1 != 0 { throw Problem.encrypted }
            if size == 0xFFFF_FFFF || u32(at + 20) == 0xFFFF_FFFF || u32(at + 42) == 0xFFFF_FFFF { throw Problem.unsafe }
            let rawName = data.subdata(in: (data.startIndex + at + 46)..<(data.startIndex + at + 46 + nameLength))
            guard let name = String(data: rawName, encoding: .utf8) ?? String(data: rawName, encoding: .isoLatin1) else { throw Problem.unsafe }
            // A link: Unix "made by" and S_IFLNK in the mode kept in the high bits of the attributes.
            if madeBy == 3, (attributes >> 16) & 0xF000 == 0xA000 { throw Problem.unsafe }
            guard Self.isSafe(name), names.insert(name).inserted else { throw Problem.unsafe }
            declared += size
            if declared > Self.maximumDeclaredBytes { throw Problem.unsafe }
            found.append(Entry(name: name, size: size, isDirectory: name.hasSuffix("/")))
            at += 46 + nameLength + extraLength + commentLength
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
