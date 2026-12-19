import AppKit
import Carbon.HIToolbox

enum Clipboard {
    private typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    /// Clipboard managers skip anything carrying this type. See nspasteboard.org.
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The selection of the frontmost app, read with a synthetic Cmd+C. Leaves the clipboard as it
    /// was. Must run before the panel takes the keyboard, or the keystroke goes to the panel.
    static func selectionViaCopy() async -> String? {
        await waitForModifierRelease()
        let pasteboard = NSPasteboard.general
        let saved = await snapshot()
        let start = pasteboard.changeCount

        post(CGKeyCode(kVK_ANSI_C))
        for _ in 0..<40 where pasteboard.changeCount == start {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard pasteboard.changeCount != start else { return nil }

        let text = pasteboard.string(forType: .string)
        restore(saved)
        return text?.isEmpty == false ? text : nil
    }

    /// Pastes into the frontmost app, then puts the clipboard back.
    static func paste(_ text: String) async {
        await waitForModifierRelease()
        let pasteboard = NSPasteboard.general
        let saved = await snapshot()

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: transient)
        pasteboard.writeObjects([item])

        post(CGKeyCode(kVK_ANSI_V))
        // Too early and the target pastes the restored clipboard instead.
        try? await Task.sleep(for: .milliseconds(350))
        restore(saved)
    }

    /// Reading a format can wait on the app that owns the clipboard, which may take seconds to
    /// produce one it only promised. That wait must not hold the main thread.
    @concurrent
    private nonisolated static func snapshot() async -> Snapshot {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
    }

    private static func restore(_ snapshot: Snapshot) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = snapshot.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    private static func post(_ key: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// The hotkey fires with its modifiers still down, and they would mix with the synthetic chord.
    private static func waitForModifierRelease() async {
        let held: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        for _ in 0..<30 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
