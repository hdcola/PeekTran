import CoreText
import Foundation

/// Whether a font's own licence flag lets a PDF carry it. The Chinese faces are system fonts
/// (PingFang SC, Songti SC); a PDF written with Core Graphics embeds a subset of each face it draws with,
/// so the `fsType` field of the font's OS/2 table (OpenType spec, "embedding licensing rights") is checked first.
///
/// This reads the font's technical flag. It is not a reading of Apple's font licence text.
public enum FontEmbeddingPolicy {
    public enum Permission: String, Sendable, Equatable {
        /// fsType 0: installable embedding.
        case installable
        /// Bit 3 (0x0008): may be embedded and the document edited.
        case editable
        /// Bit 2 (0x0004): may be embedded for viewing and printing only.
        case previewAndPrint
        /// Bit 1 (0x0002): no embedding.
        case restricted
        /// fsType allows embedding only as bitmaps (0x0200); a PDF needs the outlines.
        case bitmapsOnly
        /// The font says it may not be subset (0x0100); Core Graphics always subsets.
        case noSubsetting
        /// The table could not be read.
        case unknown

        /// A PDF that only shows and prints (ours: a translated copy to read) may carry the font.
        public var allowsEmbeddingForReading: Bool {
            switch self {
            case .installable, .editable, .previewAndPrint: return true
            case .restricted, .bitmapsOnly, .noSubsetting, .unknown: return false
            }
        }
    }

    public static func permission(forFontNamed name: String) -> Permission {
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        // 'OS/2'
        guard let table = CTFontCopyTable(font, CTFontTableTag(0x4F53_2F32), []) as Data?, table.count >= 10 else { return .unknown }
        let fsType = (UInt16(table[8]) << 8) | UInt16(table[9])
        return permission(fsType: fsType)
    }

    /// The decision on a raw `fsType` (split out so it can be tested without a font).
    public static func permission(fsType: UInt16) -> Permission {
        if fsType & 0x0002 != 0 { return .restricted }
        if fsType & 0x0200 != 0 { return .bitmapsOnly }
        if fsType & 0x0100 != 0 { return .noSubsetting }
        if fsType & 0x0008 != 0 { return .editable }
        if fsType & 0x0004 != 0 { return .previewAndPrint }
        return .installable
    }
}
