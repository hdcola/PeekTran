import Foundation
import SwiftUI

/// One of `SettingsView`'s tabs.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case translation
    case models
    case sharing
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .translation: return String(localized: "Translation Backend")
        case .models: return String(localized: "Model Library")
        case .sharing: return String(localized: "Model Sharing")
        case .about: return String(localized: "About")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .translation: return "character.bubble"
        case .models: return "shippingbox"
        case .sharing: return "wifi.router"
        case .about: return "info.circle"
        }
    }
}

/// Shared across the app (one instance, injected via `.environmentObject`)
/// so a click on the menu bar's "Settings…" — or the panel's "Open
/// Settings…" button, which fire *before* `SettingsView` even exists, since a
/// `Settings { ... }` scene only constructs its content on first open — can
/// still steer which tab that view lands on.
@MainActor
final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()

    /// Set by `MenuBarLabel` once it appears; wraps SwiftUI's `openSettings`.
    /// A request that arrived before then runs as soon as it is set.
    var openSettingsWindow: (() -> Void)? {
        didSet {
            if pendingOpenSettings, let open = openSettingsWindow {
                pendingOpenSettings = false
                open()
            }
        }
    }
    private var pendingOpenSettings = false

    func requestOpenSettings() {
        if let open = openSettingsWindow {
            open()
        } else {
            pendingOpenSettings = true
        }
    }

    private static let defaultsKey = "org.hdcola.peektran.settingsSelectedTab"

    @Published var selectedTab: SettingsTab {
        didSet { UserDefaults.standard.set(selectedTab.rawValue, forKey: Self.defaultsKey) }
    }

    init() {
        selectedTab = UserDefaults.standard.string(forKey: Self.defaultsKey).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }

    /// The direction a "language pack missing" message was about. `source` is nil when unknown
    /// (the pair from Settings is used then).
    struct LanguagePackRequest: Equatable {
        var source: String?
        var target: String
    }

    /// Set when the user came from a "language pack missing" message: the Apple Translation
    /// status view opens the system download for exactly this direction, then clears this.
    @Published var pendingLanguagePackDownload: LanguagePackRequest?

    func open(_ tab: SettingsTab) {
        selectedTab = tab
        requestOpenSettings()
    }
}
