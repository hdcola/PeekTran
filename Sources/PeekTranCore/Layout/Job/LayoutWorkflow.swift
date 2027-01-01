import Foundation

/// What a PDF is translated into: the reading version (Markdown) or a PDF that keeps the page layout.
public enum PDFOutputMode: String, CaseIterable, Identifiable, Sendable {
    case reading, layout
    public var id: String { rawValue }
    public static let key = "org.hdcola.peektran.document.pdfOutputMode"

    public static func load(from defaults: UserDefaults = .standard) -> PDFOutputMode {
        defaults.string(forKey: key).flatMap(PDFOutputMode.init) ?? .reading
    }
    public func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.key) }
}

/// Whether "Keep layout" can be chosen with the backend as it is set up, and if not, why (shown under the control).
public enum LayoutAvailability: Equatable, Sendable {
    case available
    /// The local model, Apple Translation or a shared node: text only.
    case backendCannotReadImages
    /// The custom API is not filled in yet.
    case apiNotConfigured
    /// The setting "model reads pictures" is No.
    case visionTurnedOff
    /// Auto, and "Test vision" has not been run for this Base URL and model.
    case visionNotTested
    /// Auto, and the last "Test vision" failed.
    case visionTestFailed

    public var isAvailable: Bool { self == .available }

    public static func evaluate(kind: TranslationBackendKind, settings: CustomAPISettings, isConfigured: Bool,
                                memory: VisionTestMemory = VisionTestMemory()) -> LayoutAvailability {
        guard kind == .customAPI else { return .backendCannotReadImages }
        // A shared node is an OpenAI-compatible endpoint that answers with the local model: text only.
        if settings.preset == .peekTranNode { return .backendCannotReadImages }
        guard isConfigured else { return .apiNotConfigured }
        switch settings.vision {
        case .yes: return .available
        case .no: return .visionTurnedOff
        case .auto:
            switch memory.result(baseURL: settings.baseURL, model: settings.model) {
            case true?: return .available
            case false?: return .visionTestFailed
            case nil: return .visionNotTested
            }
        }
    }
}

extension TranslationBackendConfiguration {
    public func layoutAvailability(memory: VisionTestMemory = VisionTestMemory()) -> LayoutAvailability {
        LayoutAvailability.evaluate(kind: kind, settings: customAPI.settings, isConfigured: customAPI.isConfigured, memory: memory)
    }
}

/// The services the user said "don't ask again" for before whole-page pictures are sent. Separate from the consent
/// for text (`DocumentCloudConsent`): agreeing to send text does not agree to send pictures.
public struct LayoutImageConsent {
    public static let key = "org.hdcola.peektran.document.imageConsentHosts"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func needsConfirmation(host: String) -> Bool {
        !(defaults.stringArray(forKey: Self.key) ?? []).contains(host.lowercased())
    }

    public func stopAsking(host: String) {
        var hosts = defaults.stringArray(forKey: Self.key) ?? []
        if !hosts.contains(host.lowercased()) { hosts.append(host.lowercased()) }
        defaults.set(hosts, forKey: Self.key)
    }
}

/// Counts with their noun ("1 page", "3 pages"), numbers without a thousands separator (they are page numbers).
public enum PageWords {
    public static func pages(_ n: Int) -> String {
        n == 1 ? String(localized: "1 page") : String(localized: "\(String(n)) pages")
    }
    public static func requests(_ n: Int) -> String {
        n == 1 ? String(localized: "1 request") : String(localized: "\(String(n)) requests")
    }
}

/// The page box's error, in words for the window.
public enum PageRangeMessage {
    public static func text(for error: PageRangeError) -> String {
        switch error {
        case .empty: return String(localized: "Enter the pages to translate, for example 5,6,19-28.")
        case .invalid(let piece): return String(localized: "“\(piece)” is not a page or a range. Use numbers like 5,6,19-28.")
        case .zeroOrNegative(let piece): return String(localized: "“\(piece)” is not a page: pages start at 1.")
        case .reversed(let from, let to): return String(localized: "The range \(String(from))-\(String(to)) runs backwards. Write it as \(String(to))-\(String(from)).")
        case .outOfRange(let page, let count): return String(localized: "Page \(String(page)) does not exist: the file has \(PageWords.pages(count)).")
        case .tooMany(let count, let limit): return String(localized: "\(PageWords.pages(count)) is more than one job takes (\(String(limit))). Split it into several ranges.")
        }
    }
}

/// How long the chosen pages will take, before and while they are translated.
public enum LayoutTimeEstimate {
    /// Seconds per page until two pages have been measured.
    public static let assumedSecondsPerPage: Double = 35

    /// Seconds for `pages` at `concurrency`; a page measured `measured` seconds (average) replaces the assumption.
    public static func seconds(pages: Int, concurrency: Int, measuredSecondsPerPage measured: Double? = nil) -> Double {
        Double(pages) * (measured ?? assumedSecondsPerPage) / Double(max(1, concurrency))
    }

    /// "about 3–5 minutes": a range of 0.7x–1.4x, rounded to whole minutes (seconds below a minute).
    public static func rangeText(seconds: Double) -> String {
        let low = seconds * 0.7, high = seconds * 1.4
        if high < 60 { return String(localized: "less than a minute") }
        let a = max(1, Int((low / 60).rounded())), b = max(a, Int((high / 60).rounded()))
        return a == b ? String(localized: "about \(a) min") : String(localized: "about \(a)–\(b) min")
    }

    /// "12 200" → "1.2万"-like short counts are avoided: "about 52k".
    public static func tokenText(_ tokens: Int) -> String {
        tokens >= 1000 ? String(localized: "\((tokens + 500) / 1000)k") : "\(tokens)"
    }
}
