import PeekTranCore
import SwiftUI

@main
struct PeekTranApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let settingsNavigation = SettingsNavigationState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(apiConfiguration: appDelegate.apiConfiguration)
                .environmentObject(appDelegate)
                .environmentObject(settingsNavigation)
                .environmentObject(appDelegate.selectionController)
        } label: {
            MenuBarLabel()
        }
        // A popover rather than a menu: it holds live status and tiles a menu can't show.
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(apiConfiguration: appDelegate.apiConfiguration)
                .environmentObject(settingsNavigation)
                .environmentObject(appDelegate.selectionController)
                .environmentObject(appDelegate)
        }
    }
}
