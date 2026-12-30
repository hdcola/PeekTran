import AppKit
import PeekTranCore
import SwiftUI

enum SettingsWindowLayout {
    /// Capped to the screen's height; the long tabs scroll inside it.
    static var height: CGFloat {
        min(620, (NSScreen.main?.visibleFrame.height ?? 800) - 120)
    }

    /// One size for every tab, so the window doesn't jump when switching.
    static let width: CGFloat = 640
}

/// Settings window — a `TabView` whose tabs macOS shows as toolbar buttons
/// (the window title follows the selected tab): General, Translation Backend, Model Library, Model Sharing, About.
/// Each tab is a grouped `Form`, as in OmniVoice.
struct SettingsView: View {
    @EnvironmentObject private var navigation: SettingsNavigationState
    @EnvironmentObject private var selectionController: SelectionTranslationController
    @EnvironmentObject private var appDelegate: AppDelegate
    @ObservedObject var backend: TranslationBackendConfiguration
    @ObservedObject var shareNode: ShareNode
    @ObservedObject var pairing: NodePairingController

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            Tab(SettingsTab.general.title, systemImage: SettingsTab.general.systemImage, value: .general) {
                GeneralSettingsView(languages: selectionController.translator.languages, speaker: selectionController.speaker)
                    .settingsTabFrame()
            }
            Tab(SettingsTab.translation.title, systemImage: SettingsTab.translation.systemImage, value: .translation) {
                TranslationSettingsView(
                    backend: backend, configuration: backend.customAPI, pairing: pairing,
                    languages: selectionController.translator.languages).settingsTabFrame()
            }
            Tab(SettingsTab.models.title, systemImage: SettingsTab.models.systemImage, value: .models) {
                ModelLibraryView(backend: backend).settingsTabFrame()
            }
            Tab(SettingsTab.sharing.title, systemImage: SettingsTab.sharing.systemImage, value: .sharing) {
                ShareSettingsView(node: shareNode, backend: backend).settingsTabFrame()
            }
            Tab(SettingsTab.about.title, systemImage: SettingsTab.about.systemImage, value: .about) {
                aboutTab.settingsTabFrame()
            }
        }
        .background(TabShortcuts(selection: $navigation.selectedTab))
        // Settings is a SwiftUI `Settings` scene (no NSWindow of ours), so
        // pick its window up here to give the app a Dock icon while it's open.
        .background(WindowReader { appDelegate.trackForDock($0, id: "settings") })
    }

    // MARK: - About

    private static let repositoryURL = URL(string: "https://github.com/hdcola/PeekTran")!

    private var aboutTab: some View {
        GeometryReader { proxy in
            ScrollView {
                aboutContent
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
    }

    private var aboutContent: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 84, height: 84)
                Text("PeekTran").font(.system(size: 24, weight: .bold))
                Text("v\(appVersionString)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text("Screenshot and selection translation in your menu bar")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            .padding(.bottom, 4)

            SettingsCard {
                aboutButton("See What's New", icon: "sparkles") { appDelegate.showAllWhatsNew() }
                SettingsDivider()
                aboutLink("GitHub", icon: "chevron.left.forwardslash.chevron.right", url: Self.repositoryURL)
                SettingsDivider()
                aboutLink("Report an Issue", icon: "exclamationmark.bubble", url: Self.repositoryURL.appendingPathComponent("issues"))
            }

            Text("Hot key, screenshot capture and selection-reading code is adapted from Cida (Apache License 2.0). See NOTICE.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(16)
    }

    private func aboutButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                Text(title).font(.system(size: 13))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func aboutLink(_ title: LocalizedStringKey, icon: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                Text(title).font(.system(size: 13))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var appVersionString: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        return build.map { "\(shortVersion) (\($0))" } ?? shortVersion
    }
}

private extension View {
    /// Every tab fills the same window size (see `SettingsWindowLayout`).
    func settingsTabFrame() -> some View {
        frame(width: SettingsWindowLayout.width, height: SettingsWindowLayout.height)
    }
}

/// ⌘1–⌘5 select the tabs in order. Invisible zero-size buttons, so the
/// shortcuts work from any tab.
private struct TabShortcuts: View {
    @Binding var selection: SettingsTab

    var body: some View {
        ZStack {
            ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element.id) { index, tab in
                Button(tab.title) { selection = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// Hands the hosting `NSWindow` to `onWindow` whenever the view (re)attaches
/// to one — SwiftUI offers no direct handle on a `Settings` scene's window.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { WindowReportingView(onWindow: onWindow) }
    func updateNSView(_ view: NSView, context: Context) {
        (view as? WindowReportingView)?.onWindow = onWindow
    }

    private final class WindowReportingView: NSView {
        var onWindow: (NSWindow) -> Void
        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [onWindow] in onWindow(window) }
        }
    }
}
