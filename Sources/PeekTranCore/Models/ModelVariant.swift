import Foundation

/// One file of a multi-file model package, downloaded and verified
/// individually. (Hy-MT3 is a single GGUF; the manager keeps the multi-file
/// path from OmniVoice, which has its own tests.)
public struct ModelFile: Hashable, Codable, Sendable {
    public let name: String
    public let url: URL
    public let sizeBytes: Int64
    public let sha256: String

    public init(name: String, url: URL, sizeBytes: Int64, sha256: String) {
        self.name = name
        self.url = url
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

/// One downloadable weights file of a local translation model — a specific
/// quantization. Deliberately data, not an enum case per model: supporting a
/// new variant means adding an entry to `LocalModelCatalog`.
public struct ModelVariant: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let displayName: String
    public let quantization: String
    /// On-disk download size, in MiB.
    public let approximateSizeMB: Int
    /// Hosted on Hugging Face (`resolve/main/...`). Nil means no known source.
    public let downloadURL: URL?
    /// SHA-256 of the weights, taken from Hugging Face's LFS metadata
    /// (`GET /api/models/<repo>?blobs=true`) — never derived by hashing our own
    /// download, which would only check the download against itself.
    /// `ModelDownloadManager` refuses to cache a file that does not match.
    public let sha256: String?
    /// One-line description for the model card.
    public let summary: String
    /// Approximate unified memory once loaded, in MB.
    public let memoryMB: Int?
    /// Non-empty for a multi-file package: the variant is then a directory
    /// holding exactly these files, and `downloadURL`/`sha256` stay nil.
    public let files: [ModelFile]

    public init(
        id: String, displayName: String, quantization: String, approximateSizeMB: Int,
        downloadURL: URL? = nil, sha256: String? = nil, summary: String = "",
        memoryMB: Int? = nil, files: [ModelFile] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.quantization = quantization
        self.approximateSizeMB = approximateSizeMB
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.summary = summary
        self.memoryMB = memoryMB
        self.files = files
    }
}

/// The built-in list of local translation models: Tencent's Hy-MT3 1.8B in
/// two quantizations. Sizes and hashes were checked against the Hugging Face
/// LFS metadata of `tencent/Hy-MT3-1.8B-GGUF` (Apache-2.0, no additional
/// restrictions, per the repository's `LICENSE.txt`).
public enum LocalModelCatalog {
    public static let variants: [ModelVariant] = [
        ModelVariant(
            id: "hymt3-1.8b-q4_k_m", displayName: "HY-MT3 1.8B (Q4_K_M)",
            quantization: "Q4_K_M", approximateSizeMB: 1286,
            downloadURL: URL(string: "https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/resolve/main/Hy-MT3-1.8B-Q4_K_M.gguf")!,
            sha256: "bae6e591103654ff43ef0de7d1492f6e6df1f955505f6bb2cc52e86fc399a942",
            summary: String(localized: "Smaller and faster, with minimal memory use; suited to 8 GB Macs."),
            memoryMB: 1700
        ),
        ModelVariant(
            id: "hymt3-1.8b-q8_0", displayName: "HY-MT3 1.8B (Q8_0)",
            quantization: "Q8_0", approximateSizeMB: 1820,
            downloadURL: URL(string: "https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/resolve/main/Hy-MT3-1.8B-Q8_0.gguf")!,
            sha256: "03e246991a57d31fe01ac203331e032eabd327ffd0098e570411b811f6119af8",
            summary: String(localized: "Slightly more accurate than Q4_K_M, at a larger download and more memory."),
            memoryMB: 2300
        ),
    ]

    /// HY-MT1.5 1.8B, the model earlier versions shipped with. Not offered for
    /// download and never selected; kept so a copy already on disk is listed in
    /// the Model Library (where it can be deleted) and is never removed
    /// silently. File names are unchanged, so existing downloads are found.
    public static let legacyVariants: [ModelVariant] = [
        ModelVariant(
            id: "hymt15-1.8b-q4_k_m", displayName: "HY-MT1.5 1.8B (Q4_K_M)",
            quantization: "Q4_K_M", approximateSizeMB: 1081, summary: "", memoryMB: 1500
        ),
        ModelVariant(
            id: "hymt15-1.8b-q8_0", displayName: "HY-MT1.5 1.8B (Q8_0)",
            quantization: "Q8_0", approximateSizeMB: 1821, summary: "", memoryMB: 2500
        ),
    ]

    public static let defaultVariant = variants[0]

    public static func variant(id: String?) -> ModelVariant? {
        variants.first { $0.id == id }
    }

    /// The current variant that replaces a legacy HY-MT1.5 one with the same
    /// quantization (a persisted `hymt15-…` choice carries over to `hymt3-…`).
    public static func replacement(forLegacyID id: String?) -> ModelVariant? {
        guard let legacy = legacyVariants.first(where: { $0.id == id }) else { return nil }
        return variants.first { $0.quantization == legacy.quantization }
    }
}
