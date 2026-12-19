import AppKit
import ApplicationServices

/// The app the hotkey was pressed in: how to get text out of it, and back in.
///
/// Every path degrades to something that works: Accessibility, then a synthetic Cmd+C, then the
/// person pastes. Replacing goes Accessibility, then Cmd+V, then the clipboard.
final class TextTarget {
    enum Capture {
        case text(String), noSelection, permissionNeeded, secureField, unreadable(appName: String)
    }

    enum Replace {
        case replaced, copiedInstead
    }

    private static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "company.thebrowser.Browser", "com.operasoftware.Opera",
    ]

    private let bridge = AccessibilityBridge()
    private(set) var app: NSRunningApplication?

    var canReplace: Bool {
        guard let app else { return false }
        return !app.isTerminated
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system dialog and adds Lapidary to the list in System Settings.
    static func requestPermission() {
        // The literal value of kAXTrustedCheckOptionPrompt, a mutable global Swift 6 rejects.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Call before showing the panel: a synthetic Cmd+C reaches whichever window holds the keyboard.
    func capture(copyFallback: Bool) async -> Capture {
        let front = NSWorkspace.shared.frontmostApplication
        guard let front, front != .current else {
            app = nil
            return .noSelection
        }
        app = front
        guard Self.isTrusted else { return .permissionNeeded }

        let id = front.bundleIdentifier ?? ""
        let read = await bridge.readSelection(pid: front.processIdentifier, isElectron: isElectron(front))
        switch read {
        case .text(let text):
            return .text(text)
        case .secureField:
            app = nil
            return .secureField
        case .emptySelection where !Self.chromiumBrowsers.contains(id):
            return .noSelection
        case .emptySelection, .unreadable:
            guard copyFallback else { return .unreadable(appName: front.localizedName ?? "this app") }
            if let text = await Clipboard.selectionViaCopy() { return .text(text) }
            return .unreadable(appName: front.localizedName ?? "this app")
        }
    }

    func replace(with text: String) async -> Replace {
        guard let app, !app.isTerminated, Self.isTrusted else {
            Clipboard.copy(text)
            return .copiedInstead
        }
        guard await bringToFront(app) else {
            Clipboard.copy(text)
            return .copiedInstead
        }

        defer { self.app = nil }
        switch await bridge.replaceSelection(with: text) {
        case .replaced:
            await bridge.forget()
            return .replaced
        case .selectionChanged:
            // The person moved on. Writing now would land in the wrong place.
            await bridge.forget()
            Clipboard.copy(text)
            return .copiedInstead
        case .failed:
            await bridge.forget()
            await Clipboard.paste(text)
            return .replaced
        }
    }

    private func bringToFront(_ app: NSRunningApplication) async -> Bool {
        if NSWorkspace.shared.frontmostApplication != app { app.activate() }
        for _ in 0..<25 {
            if NSWorkspace.shared.frontmostApplication == app {
                // Keyboard focus follows a moment after the app comes forward.
                try? await Task.sleep(for: .milliseconds(60))
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func isElectron(_ app: NSRunningApplication) -> Bool {
        guard let path = app.bundleURL?.appending(path: "Contents/Frameworks/Electron Framework.framework") else {
            return false
        }
        return FileManager.default.fileExists(atPath: path.path(percentEncoded: false))
    }
}
