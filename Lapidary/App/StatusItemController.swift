import AppKit

final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel: PanelController
    private let settings: SettingsWindowController
    private let permissionItem = NSMenuItem()

    init(panel: PanelController, settings: SettingsWindowController) {
        self.panel = panel
        self.settings = settings
        super.init()

        item.button?.image = NSImage(systemSymbolName: "diamond", accessibilityDescription: "Lapidary")
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(makeItem("Open Lapidary", #selector(open)))
        menu.addItem(makeItem("Settings…", #selector(openSettings), key: ","))
        menu.addItem(.separator())
        permissionItem.target = self
        permissionItem.action = #selector(enableAccessibility)
        menu.addItem(permissionItem)
        menu.addItem(.separator())
        menu.addItem(makeItem("About Lapidary", #selector(about)))
        menu.addItem(makeItem("Quit Lapidary", #selector(quit), key: "q"))
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let trusted = TextTarget.isTrusted
        permissionItem.title = trusted ? "Accessibility: enabled" : "Enable Accessibility…"
        permissionItem.isEnabled = !trusted
    }

    private func makeItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func open() { panel.toggle() }
    @objc private func openSettings() { settings.show() }
    @objc private func enableAccessibility() { TextTarget.requestPermission() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func about() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}
