import AppKit
import SwiftUI

enum SettingsPane: Hashable {
    case providers, presets, languages, shortcuts, general
}

/// A plain window instead of a SwiftUI Settings scene, which needs workarounds in an app with no
/// Dock icon. This is the only place that activates Lapidary.
final class SettingsWindowController {
    private let window: NSWindow
    private let selection: SettingsSelection

    init(environment: AppEnvironment) {
        let selection = SettingsSelection()
        self.selection = selection
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = String(localized: "Lapidary Settings")
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: SettingsView(environment: environment, selection: selection))
        window.setContentSize(NSSize(width: 760, height: 540))
        window.center()
    }

    func show(_ pane: SettingsPane = .providers) {
        selection.pane = pane
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

@Observable
final class SettingsSelection {
    var pane = SettingsPane.providers
}
