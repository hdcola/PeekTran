import Foundation
import Testing
@testable import PeekTranCore

@Suite("WhatsNewCatalog")
struct WhatsNewTests {
    private let entries = [
        WhatsNewEntry(revision: 1, title: "A", bullets: []),
        WhatsNewEntry(revision: 2, title: "B", bullets: []),
        WhatsNewEntry(revision: 2, title: "C", bullets: []),
        WhatsNewEntry(revision: 3, title: "D", bullets: []),
    ]

    private func makeStore() -> WhatsNewStore {
        let suite = "WhatsNewTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return WhatsNewStore(defaults: defaults)
    }

    @Test("a first install shows nothing — onboarding covers it")
    func firstRun() {
        #expect(WhatsNewCatalog.entriesToShow(hasCompletedOnboarding: false, lastSeenRevision: nil, in: entries).isEmpty)
    }

    @Test("a user who updated from before this screen existed sees everything")
    func neverSeen() {
        let shown = WhatsNewCatalog.entriesToShow(hasCompletedOnboarding: true, lastSeenRevision: nil, in: entries)
        #expect(shown.map(\.title) == ["D", "B", "C", "A"])
    }

    @Test("only entries newer than the last seen revision show, newest first")
    func onlyNewer() {
        let shown = WhatsNewCatalog.entriesToShow(hasCompletedOnboarding: true, lastSeenRevision: 2, in: entries)
        #expect(shown.map(\.title) == ["D"])
    }

    @Test("nothing shows once the latest revision has been seen")
    func upToDate() {
        #expect(WhatsNewCatalog.entriesToShow(hasCompletedOnboarding: true, lastSeenRevision: 3, in: entries).isEmpty)
    }

    @Test("the full list holds every catalog entry, newest first")
    func allEntries() {
        let all = WhatsNewCatalog.allEntriesNewestFirst
        #expect(all.count == WhatsNewCatalog.entries.count)
        #expect(all.map(\.revision) == all.map(\.revision).sorted(by: >))
    }

    @Test("the latest revision is the highest entry revision")
    func latest() {
        #expect(WhatsNewCatalog.latestRevision == WhatsNewCatalog.entries.map(\.revision).max())
        #expect(WhatsNewCatalog.latestRevision >= 1)
    }

    @Test("entry titles are unique (they are the identity)")
    func uniqueTitles() {
        let titles = WhatsNewCatalog.entries.map(\.title)
        #expect(Set(titles).count == titles.count)
    }

    @Test("first install: nothing shown, and marked seen so the next launch shows nothing either")
    func storeFirstInstall() {
        let store = makeStore()
        #expect(store.entriesAtLaunch(hasCompletedOnboarding: false).isEmpty)
        #expect(store.lastSeenRevision == WhatsNewCatalog.latestRevision)
        #expect(store.entriesAtLaunch(hasCompletedOnboarding: true).isEmpty)
    }

    @Test("upgrade from a version without this screen: shows the catalog once")
    func storeUpgrade() {
        let store = makeStore()
        #expect(store.entriesAtLaunch(hasCompletedOnboarding: true).count == WhatsNewCatalog.entries.count)
        // Not marked until the window is closed…
        #expect(store.lastSeenRevision == nil)
        store.markSeen()
        // …after which it never shows again for this revision.
        #expect(store.entriesAtLaunch(hasCompletedOnboarding: true).isEmpty)
    }

    @Test("a later revision shows only what is new")
    func storeLaterRevision() {
        let store = makeStore()
        store.markSeen(1)
        let shown = WhatsNewCatalog.entriesToShow(
            hasCompletedOnboarding: true, lastSeenRevision: store.lastSeenRevision, in: entries
        )
        #expect(shown.map(\.title) == ["D", "B", "C"])
    }
}

@Suite("WhatsNew localization")
struct WhatsNewLocalizationTests {
    /// Parses `"key" = "value";` lines of the zh-Hans strings file.
    private func zhHans() throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/zh-Hans.lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$"#, options: .anchorsMatchLines)
        var table: [String: String] = [:]
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            table[String(text[Range(match.range(at: 1), in: text)!])] = String(text[Range(match.range(at: 2), in: text)!])
        }
        return table
    }

    @Test("every What's New title and bullet has a zh-Hans translation")
    func everyEntryIsTranslated() throws {
        let table = try zhHans()
        for entry in WhatsNewCatalog.entries {
            for text in [entry.title] + entry.bullets {
                let translated = try #require(table[text], "missing zh-Hans for: \(text)")
                #expect(!translated.isEmpty)
                #expect(translated != text, "zh-Hans left untranslated: \(text)")
            }
        }
    }

    @Test("the window's own strings are translated too")
    func windowStringsAreTranslated() throws {
        let table = try zhHans()
        for key in [
            "What's New", "See What's New", "What's new in PeekTran", "Highlights from this update", "Got It",
            "%lld highlights from this update — scroll down for all of them",
        ] {
            #expect(table[key] != nil, "missing zh-Hans for: \(key)")
        }
    }

    @Test("notes and their translations never name the retired model HY-MT1.5")
    func noRetiredModelName() throws {
        let table = try zhHans()
        for entry in WhatsNewCatalog.entries {
            for text in [entry.title] + entry.bullets {
                #expect(!text.contains("HY-MT1.5"), "English still names HY-MT1.5: \(text)")
                #expect(!(table[text] ?? "").contains("HY-MT1.5"), "zh-Hans still names HY-MT1.5: \(text)")
            }
        }
    }
}
