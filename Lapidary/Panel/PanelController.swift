import AppKit
import SwiftUI

final class PanelController {
    private static let defaultSize = NSSize(width: 720, height: 560)

    private let environment: AppEnvironment
    private let panel = FloatingPanel()
    private let model: PanelModel
    private var opening = false
    private var hiding = false

    init(environment: AppEnvironment, openSettings: @escaping (SettingsPane) -> Void) {
        self.environment = environment
        model = PanelModel(environment: environment)
        let hosting = NSHostingController(rootView: PanelView(model: model))
        // Otherwise the window follows the content's ideal height, which grew it to 1352 points,
        // and the hidden title bar leaves an empty band at the top.
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        panel.contentViewController = hosting
        panel.setContentSize(Self.defaultSize)
        panel.setFrameAutosaveName("LapidaryPanel")
        if panel.frame.height > 900 || panel.frame.width > 1400 {
            panel.setContentSize(Self.defaultSize)
        }
        panel.onCancel = { [weak self] in self?.hide() }
        // Losing the keyboard means Esc would go to another app, so the panel has to leave.
        panel.onResignKey = { [weak self] in self?.hide() }

        model.openSettings = { [weak self] pane in
            self?.hide()
            openSettings(pane)
        }
        model.close = { [weak self] in self?.hide() }
        model.replace = { [weak self] text in self?.replace(with: text) }
    }

    func toggle() {
        panel.isVisible ? hide() : captureAndShow()
    }

    /// Opens with no capture, or with text that arrived from the Services menu.
    func present(text: String? = nil) {
        model.begin(capture: text.map(TextTarget.Capture.text) ?? .noSelection, canReplace: false)
        show()
    }

    private func captureAndShow() {
        guard !opening else { return }
        opening = true
        Task {
            // Before show(): a synthetic Cmd+C goes to whichever window holds the keyboard.
            let capture = await environment.target.capture(copyFallback: environment.settings.copyFallback)
            model.begin(capture: capture, canReplace: environment.target.canReplace)
            show()
            opening = false
        }
    }

    private func show() {
        placeOnActiveScreen()
        panel.makeKeyAndOrderFront(nil)
        // After ordering front: focus requested on a hidden window is dropped.
        model.requestFocus(model.focusZoneOnShow)
    }

    private func hide() {
        // orderOut resigns key, which calls back into hide(). The flag stops that second pass.
        guard !hiding, panel.isVisible else { return }
        hiding = true
        defer { hiding = false }
        model.stop()
        panel.orderOut(nil)
    }

    private func replace(with text: String) {
        hide()
        Task {
            if await environment.target.replace(with: text) == .copiedInstead {
                model.showCopiedInstead()
                show()
            }
        }
    }

    private func placeOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              !screen.visibleFrame.intersects(panel.frame) || panel.frame.origin == .zero
        else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(
            x: frame.midX - panel.frame.width / 2,
            y: frame.midY - panel.frame.height / 2))
    }
}
