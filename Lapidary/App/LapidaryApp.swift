import AppKit

@main
enum LapidaryApp {
    // Static because NSApplication holds its delegate weakly.
    private static let delegate = AppDelegate()
    #if DEBUG
    private static var renderer: StateRenderer?
    #endif

    static func main() {
        let application = NSApplication.shared
        #if DEBUG
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--render-states"), arguments.indices.contains(flag + 1) {
            renderer = StateRenderer(directory: URL(filePath: arguments[flag + 1]))
            application.delegate = renderer
            application.setActivationPolicy(.prohibited)
            application.run()
            return
        }
        #endif
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}
