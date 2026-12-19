import AppKit

/// Takes the keyboard without activating Lapidary, so the app you were in stays in front and
/// keeps its selection.
final class FloatingPanel: NSPanel {
    var onCancel: (() -> Void)?
    /// Fires when the panel stops taking keystrokes, such as when the person clicks another app.
    /// `hidesOnDeactivate` does not cover this: the panel never activates the app.
    var onResignKey: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        // Clear, so the panel's Liquid Glass shows what is behind the window.
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        minSize = NSSize(width: 520, height: 360)
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}
