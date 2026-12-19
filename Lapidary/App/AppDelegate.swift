import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let openPanel = Self("openPanel", initial: .init(.l, modifiers: [.control, .option]))
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var environment: AppEnvironment?
    private var panel: PanelController?
    private var settingsWindow: SettingsWindowController?
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()

        let environment: AppEnvironment
        do {
            environment = try AppEnvironment()
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Lapidary could not start."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        let settingsWindow = SettingsWindowController(environment: environment)
        let panel = PanelController(environment: environment) { pane in
            settingsWindow.show(pane)
        }
        let statusItem = StatusItemController(panel: panel, settings: settingsWindow)

        self.environment = environment
        self.settingsWindow = settingsWindow
        self.panel = panel
        self.statusItem = statusItem

        KeyboardShortcuts.onKeyDown(for: .openPanel) { [weak panel] in
            panel?.toggle()
        }

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        // The first launch has no key and no hotkey habit, so show where things are.
        if !environment.settings.hasLaunchedBefore {
            environment.settings.hasLaunchedBefore = true
            panel.present()
        }
    }

    /// Services menu. Works without the Accessibility permission, so it is the path that always
    /// has the text.
    @objc func openInLapidary(
        _ pasteboard: NSPasteboard, userData: String,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        panel?.present(text: pasteboard.string(forType: .string))
    }
}

/// An accessory app shows no menu bar, but key equivalents still route through this menu. Without
/// it, Cmd+V does nothing in the panel.
enum MainMenu {
    static func make() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let editItem = NSMenuItem()
        editItem.submenu = edit
        let menu = NSMenu()
        menu.addItem(editItem)
        return menu
    }
}
