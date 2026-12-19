import ApplicationServices
import Foundation

nonisolated enum SelectionRead: Sendable {
    case text(String), emptySelection, unreadable, secureField
}

nonisolated enum SelectionWrite: Sendable {
    case replaced, selectionChanged, failed
}

/// Holds the AX elements, which are not Sendable, and keeps calls into a slow or hung app off the
/// main thread.
actor AccessibilityBridge {
    private var element: AXUIElement?
    private var captured: String?
    private var range: CFRange?
    private var manualPID: pid_t?

    func readSelection(pid: pid_t, isElectron: Bool) -> SelectionRead {
        forget()
        let first = read(pid: pid)
        guard isElectron, case .unreadable = first else {
            return first
        }
        // Electron builds its accessibility tree only when asked, and it takes a moment.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        manualPID = pid
        Thread.sleep(forTimeInterval: 0.15)
        return read(pid: pid)
    }

    func replaceSelection(with text: String) -> SelectionWrite {
        guard let element, let captured else { return .failed }
        if selectedText(element) != captured {
            // Notes drops the selection while a panel holds the keyboard, so put it back first.
            restoreRange(on: element)
            guard selectedText(element) == captured else { return .selectionChanged }
        }

        let error = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString)
        guard error == .success else { return .failed }
        Thread.sleep(forTimeInterval: 0.08)

        // Apps can report success and change nothing, so read it back. When the value cannot be
        // read, a moved selection is the evidence. Pasting after a real change would insert twice.
        if let value = string(element, kAXValueAttribute).0 { return value.contains(text) ? .replaced : .failed }
        return selectedText(element) == captured ? .failed : .replaced
    }

    func forget() {
        if let manualPID {
            let app = AXUIElementCreateApplication(manualPID)
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanFalse)
        }
        manualPID = nil
        element = nil
        captured = nil
        range = nil
    }

    private func read(pid: pid_t) -> SelectionRead {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value)
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return .unreadable
        }
        let focused = value as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.3)

        if string(focused, kAXSubroleAttribute).0 == (kAXSecureTextFieldSubrole as String) {
            return .secureField
        }
        let (text, textError) = string(focused, kAXSelectedTextAttribute)
        guard textError == .success else { return .unreadable }
        guard let text, !text.isEmpty else { return .emptySelection }

        element = focused
        captured = text
        range = selectedRange(focused)
        return .text(text)
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> (String?, AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (value as? String, error)
    }

    private func selectedText(_ element: AXUIElement) -> String? {
        string(element, kAXSelectedTextAttribute).0
    }

    private func selectedRange(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    private func restoreRange(on element: AXUIElement) {
        guard var range, let value = AXValueCreate(.cfRange, &range) else { return }
        AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
        Thread.sleep(forTimeInterval: 0.05)
    }
}
