import Foundation

/// One highlight worth telling existing users about after an update.
/// Plain fixes and tweaks don't belong here (they go in `CHANGELOG.md` only).
/// Pattern ported from OmniVoice's `WhatsNewCatalog`.
public struct WhatsNewEntry: Equatable, Sendable, Identifiable {
    /// The `WhatsNewCatalog.latestRevision` value that first included this
    /// entry. A user who has seen revision N is shown entries above N.
    public let revision: Int
    /// SF Symbol shown next to the title.
    public let icon: String
    public let title: String
    public let bullets: [String]

    public var id: String { title }

    public init(revision: Int, icon: String = "sparkles", title: String, bullets: [String]) {
        self.revision = revision
        self.icon = icon
        self.title = title
        self.bullets = bullets
    }
}

/// The "What's New" notes. To announce something in a release, add an entry
/// whose `revision` is one above `latestRevision` (several entries may share a
/// revision); a release without a new entry shows nothing. Titles and bullets
/// are English source text — add the zh-Hans and fr translations to
/// `Resources/{zh-Hans,fr}.lproj/Localizable.strings`.
public enum WhatsNewCatalog {
    public static let entries: [WhatsNewEntry] = [
        WhatsNewEntry(
            revision: 1,
            icon: "text.cursor",
            title: String(localized: "Translate selection and screenshot"),
            bullets: [
                String(localized: "Select text in any app and press ⌥A to translate it; press ⌥S to drag a box over anything on screen and translate the text in it."),
                String(localized: "You can change both shortcuts in “Settings › General”."),
            ]
        ),
        WhatsNewEntry(
            revision: 1,
            icon: "doc.on.doc",
            title: String(localized: "Translate on double ⌘C"),
            bullets: [
                String(localized: "After selecting text, press ⌘C twice quickly to translate what you just copied; it also works where selected text can't be read directly, such as web pages."),
                String(localized: "Requires the “Input Monitoring” permission; it only detects this combination and doesn't record other keys."),
            ]
        ),
        WhatsNewEntry(
            revision: 1,
            icon: "cpu",
            title: String(localized: "Local model or Custom API"),
            bullets: [
                String(localized: "Translate on this Mac with the HY-MT3 Local model (download it in the Model Library), or use your own OpenAI-compatible service as a Custom API."),
                String(localized: "Choose in “Settings › Translation Backend”. API Keys are stored in the Keychain."),
            ]
        ),
        WhatsNewEntry(
            revision: 1,
            icon: "wifi",
            title: String(localized: "Model Sharing"),
            bullets: [
                String(localized: "Share this Mac's Local model with your other devices: other Macs find it under “Nearby shared nodes” and Pair with a 6-digit pairing code you Approve."),
                String(localized: "Off by default; each client gets its own revocable token."),
            ]
        ),
        WhatsNewEntry(
            revision: 1,
            icon: "rectangle.and.hand.point.up.left",
            title: String(localized: "The Translation panel remembers its position"),
            bullets: [
                String(localized: "Move the Translation panel where you like and it opens there next time."),
            ]
        ),
        WhatsNewEntry(
            revision: 1,
            icon: "text.append",
            title: String(localized: "Translations appear as they are produced"),
            bullets: [
                String(localized: "The translation now streams into the Translation panel word by word instead of appearing all at once, so long text starts to read sooner."),
            ]
        ),
        WhatsNewEntry(
            revision: 2,
            icon: "apple.logo",
            title: String(localized: "Apple Translation"),
            bullets: [
                String(localized: "A third translation backend: the translation built into macOS, which runs on this Mac so your text never leaves it."),
                String(localized: "Choose it in “Settings › Translation Backend”; Settings shows whether the language packs for your two languages are installed and can download them."),
            ]
        ),
        WhatsNewEntry(
            revision: 3,
            icon: "keyboard",
            title: String(localized: "New default shortcuts: ⌥A and ⌥S"),
            bullets: [
                String(localized: "Translate selection is now ⌥A and Translate screenshot is ⌥S, one modifier instead of two. Shortcuts you set yourself are kept, and any shortcut still on the old default follows the new one, including ⌃⌥A and ⌃⌥S if you picked them on purpose."),
                String(localized: "If another app already uses ⌥A or ⌥S, the shortcut shows as unset; pick another in “Settings › General”."),
            ]
        ),
        WhatsNewEntry(
            revision: 3,
            icon: "tablecells",
            title: String(localized: "Table translation"),
            bullets: [
                String(localized: "Translate screenshot recognizes a table in the selected area and translates it cell by cell, keeping the rows and columns."),
                String(localized: "Copy Translation puts it on the clipboard so it pastes into Excel or Numbers as cells."),
            ]
        ),
        WhatsNewEntry(
            revision: 3,
            icon: "bolt",
            title: String(localized: "Faster first translation"),
            bullets: [
                String(localized: "The Local model is now loaded in the background shortly after PeekTran starts, so the first translation is no longer slow. It keeps about 2–3 GB of memory in use; “Settings › Model Library” can turn this off."),
            ]
        ),
        WhatsNewEntry(
            revision: 4,
            icon: "doc.text",
            title: String(localized: "Document translation"),
            bullets: [
                String(localized: "Translate a .txt or Markdown file: choose “Translate Document…” in the menu bar, drop the file on the document window, or use Finder’s “Open With › PeekTran”."),
                String(localized: "The translation is saved next to the original as a new file; the original is never changed. Markdown links, code and tables are kept, and a stopped translation continues where it left off."),
            ]
        ),
        WhatsNewEntry(
            revision: 5,
            icon: "doc.richtext",
            title: String(localized: "Word documents and a better document window"),
            bullets: [
                String(localized: "Document translation now also takes Word (.docx) files. Styles, tables, pictures, links, headers and footnotes are kept; the translation is saved next to the original."),
                String(localized: "The document window opens first: choose the source and target language for this document, press Start Translation, then save the translation or a bilingual version."),
            ]
        ),
        WhatsNewEntry(
            revision: 6,
            icon: "doc.text.magnifyingglass",
            title: String(localized: "PDF files and bilingual Word documents"),
            bullets: [
                String(localized: "Document translation now also takes PDF files. You get a reading version saved as a Markdown file next to the original; the page layout is not kept."),
                String(localized: "Word (.docx) files can now be saved as a bilingual version, with each translated paragraph followed by its translation."),
            ]
        ),
        WhatsNewEntry(
            revision: 7,
            icon: "books.vertical",
            title: String(localized: "EPUB books and safer translations"),
            bullets: [
                String(localized: "Document translation now also takes EPUB books. The translation is saved next to the original as an EPUB, with chapters, cover, pictures and styles kept; books with DRM are refused."),
                String(localized: "Translations you never saved can be found again under Unsaved Translations in the document window, and quitting warns you about them."),
                String(localized: "When a language pack is not downloaded, Apple Translation's message now has a Download Language Packs button."),
            ]
        ),
        WhatsNewEntry(
            revision: 8,
            icon: "doc.richtext",
            title: String(localized: "PDF translation that keeps the layout (Beta)"),
            bullets: [
                String(localized: "With a custom API whose model reads images, a PDF can now be translated in place: the text is replaced page by page and pictures, charts and columns stay where they were. Choose Keep layout (PDF) in the document window."),
                String(localized: "Pictures of the chosen pages are sent to your service, so PeekTran asks first and shows how many requests it will make. You can pick the pages, stop at any time, and retry pages that failed."),
                String(localized: "Keep layout is a Beta: it needs a custom API whose model reads images, notes on rotated pages are not kept, a few chart labels may stay in English, and the first Test vision can wrongly report a failure (press it again)."),
            ]
        ),
        WhatsNewEntry(
            revision: 9,
            icon: "rectangle.split.2x1",
            title: String(localized: "Side-by-side view and fixes for Keep layout (Beta)"),
            bullets: [
                String(localized: "Compare Side by Side shows the original and the translation next to each other, page by page as they finish. Clicking a page in the page grid opens it too."),
                String(localized: "PDFs no longer have a file size limit; the page limits are unchanged."),
                String(localized: "In 0.8.0, with “keep the other pages”, the text of those pages could be impossible to search or copy, and bookmarks were lost. Both are fixed: make the PDF again."),
            ]
        ),
        WhatsNewEntry(
            revision: 10,
            icon: "globe",
            title: String(localized: "French interface (Français)"),
            bullets: [
                String(localized: "PeekTran's menus, windows, Settings and messages are now available in French. It follows the system language, or choose Français under Interface language in “Settings › General”."),
                String(localized: "Only the interface changes: your translation languages and the translation direction stay as they are."),
            ]
        ),
        WhatsNewEntry(
            revision: 11,
            icon: "square.split.2x1",
            title: String(localized: "Compare Two PDFs"),
            bullets: [
                String(localized: "Choose Compare Two PDFs… in the menu bar to open an original PDF and its exported translation side by side, even after a restart. No model is used, nothing is sent, and neither file is changed."),
                String(localized: "When only some pages were exported, PeekTran puts the matching original pages on the left. If one is wrong, change the numbers under Original pages and press Apply."),
            ]
        ),
        WhatsNewEntry(
            revision: 12,
            icon: "character.bubble",
            title: String(localized: "Custom API: translations instead of answers"),
            bullets: [
                String(localized: "With some models, a short text such as a dated entry, a question or an instruction got an explanation or a reply. PeekTran now asks for a translation in the same message as the text."),
                String(localized: "Your Extra instructions now go with the text too, so such models are less likely to skip them. HY-MT / Hunyuan-MT models are asked in their own format, which does not take them."),
            ]
        ),
        WhatsNewEntry(
            revision: 13,
            icon: "key",
            title: String(localized: "One password question after an update"),
            bullets: [
                String(localized: "PeekTran no longer asks for your login password at launch. It reads your saved API Key (or a shared node's token) only when it is about to send a request."),
                String(localized: "After this update, the first use of your Custom API can ask for your login password once. PeekTran says so first; in the macOS dialog, click “Always Allow”."),
            ]
        ),
        WhatsNewEntry(
            revision: 13,
            icon: "doc.badge.plus",
            title: String(localized: "Compare Two PDFs finds the other file"),
            bullets: [
                String(localized: "Choose the original or its translation, and PeekTran fills in the other one from the same folder, going by the export names. The comparison opens only when you press Compare Side by Side."),
            ]
        ),
    ]

    public static var latestRevision: Int {
        entries.map(\.revision).max() ?? 0
    }

    /// Every entry, newest first — what Settings' "See What's New" shows.
    public static var allEntriesNewestFirst: [WhatsNewEntry] {
        entriesToShow(hasCompletedOnboarding: true, lastSeenRevision: 0)
    }

    /// Entries to show at launch, newest first (stable within a revision).
    ///
    /// - Parameters:
    ///   - hasCompletedOnboarding: false on a first install, where onboarding
    ///     already introduces everything.
    ///   - lastSeenRevision: nil for a user who updated from a version that
    ///     predates this screen — they have seen none of it.
    public static func entriesToShow(
        hasCompletedOnboarding: Bool, lastSeenRevision: Int?,
        in entries: [WhatsNewEntry] = WhatsNewCatalog.entries
    ) -> [WhatsNewEntry] {
        guard hasCompletedOnboarding else { return [] }
        let seen = lastSeenRevision ?? 0
        let newer = entries.enumerated().filter { $0.element.revision > seen }
        return newer.sorted {
            $0.element.revision != $1.element.revision
                ? $0.element.revision > $1.element.revision : $0.offset < $1.offset
        }.map(\.element)
    }
}

/// Where the last revision shown is remembered.
public struct WhatsNewStore {
    /// The highest `WhatsNewCatalog` revision the user has been shown (or that
    /// a first install made moot). Missing for users who updated from a
    /// version without this screen.
    public static let lastSeenRevisionKey = "org.hdcola.peektran.lastSeenWhatsNewRevision"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var lastSeenRevision: Int? {
        defaults.object(forKey: Self.lastSeenRevisionKey) as? Int
    }

    public func markSeen(_ revision: Int = WhatsNewCatalog.latestRevision) {
        defaults.set(revision, forKey: Self.lastSeenRevisionKey)
    }

    /// What to show at launch. A first install (onboarding not yet completed)
    /// is marked as up to date and shows nothing; otherwise the unseen entries.
    /// Showing is not the same as seeing: the window marks it seen when closed.
    public func entriesAtLaunch(hasCompletedOnboarding: Bool) -> [WhatsNewEntry] {
        guard hasCompletedOnboarding else {
            markSeen()
            return []
        }
        return WhatsNewCatalog.entriesToShow(
            hasCompletedOnboarding: true, lastSeenRevision: lastSeenRevision
        )
    }
}
