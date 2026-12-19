#if DEBUG
import AppKit
import LapidaryCore
import SwiftUI

/// `swift run Lapidary --render-states <dir>` writes one PNG per panel state, so a change to the
/// panel can be checked without the Screen Recording permission. Debug builds only. It uses a
/// temporary settings domain and presets folder, so real settings and keys are never touched.
final class StateRenderer: NSObject, NSApplicationDelegate {
    private static let suite = "io.github.dbaio.lapidary.render-states"
    private let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try renderAll()
            print("Wrote the panel states to \(directory.path(percentEncoded: false))")
        } catch {
            print("render-states failed: \(error)")
        }
        UserDefaults.standard.removePersistentDomain(forName: Self.suite)
        NSApp.terminate(nil)
    }

    private func renderAll() throws {
        AppSettings.defaults = UserDefaults(suiteName: Self.suite) ?? .standard
        PanelView.isSnapshot = true
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let support = FileManager.default.temporaryDirectory.appending(path: "lapidary-render-states")
        let environment = try AppEnvironment(supportDirectory: support)
        let fixtures = Fixtures(environment: environment)
        for scene in fixtures.scenes {
            try render(scene, environment: environment, appearance: .darkAqua)
            if scene.name == "results" { try render(scene, environment: environment, appearance: .aqua) }
        }
    }

    private func render(_ scene: Fixtures.Scene, environment: AppEnvironment, appearance: NSAppearance.Name) throws {
        let model = PanelModel(environment: environment)
        scene.build(model)

        let view = NSHostingView(rootView: PanelView(model: model))
        view.safeAreaRegions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: scene.height),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        // SwiftUI lays out and resolves state on the run loop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let suffix = appearance == .aqua ? "light" : "dark"
        let url = directory.appending(path: "\(scene.name)-\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

private struct Fixtures {
    struct Scene {
        let name: String
        var height: CGFloat = 560
        let build: (PanelModel) -> Void
    }

    let environment: AppEnvironment

    private let source = "hi, heres the report you asked for, theres a few points that needs reviewed before we send it to teh client"
    private let commit = "feat: Add new boiler plate here"

    var scenes: [Scene] {
        [
            Scene(name: "empty") { _ in },
            Scene(name: "no-key") { $0.notice = .noProvider },
            Scene(name: "results") { model in
                fill(model, input: source, canReplace: true, [
                    done("Hi, here's the report you asked for. There are a few points that need to be reviewed before we send it to the client."),
                    done("Hi, here is the report you asked for. Some points need a review before it goes to the client."),
                    done("hi, here's the report you asked for... a few points need a look before we send it to the client"),
                    done("Hi! Here's the report you asked for. A few points still need to be reviewed before we send it to the client."),
                    done("Hello, please find the report you requested. Several points require review before it is sent to the client.", model: "claude-sonnet-5-5"),
                ])
            },
            Scene(name: "grouped", height: 460) { model in
                fill(model, input: commit, canReplace: false, [
                    done("feat: Add new boilerplate here"),
                    done("feat: Add new boilerplate here"),
                    done("feat: add new boiler plate here"),
                    done("feat: Add new boilerplate here"),
                    done("feat: Add new boilerplate here"),
                ])
            },
            Scene(name: "running") { model in
                fill(model, input: source, canReplace: true, [
                    done("Hi, here's the report you asked for. There are a few points that need to be reviewed before we send it to the client."),
                    .streaming("Hi, here is the report you asked for. Some points need"),
                    .waiting,
                    .failed(.http(status: 429, code: "rate_limit_error", message: "Number of requests has exceeded your rate limit.")),
                    done("Hello, please find the report you requested. Several points require", finish: .truncated),
                ])
            },
            Scene(name: "declined", height: 420) { model in
                fill(model, input: source, canReplace: false, [
                    done("", finish: .refused(nil)),
                    .failed(.cancelled),
                ])
            },
        ]
    }

    private enum Outcome {
        case waiting, streaming(String), failed(LapidaryError)
        case done(String, Finish, String?)
    }

    private func done(_ text: String, finish: Finish = .complete, model: String? = nil) -> Outcome {
        .done(text, finish, model)
    }

    private func fill(_ model: PanelModel, input: String, canReplace: Bool, _ outcomes: [Outcome]) {
        guard let account = environment.catalog.makeAccount(kind: .anthropic) else { return }
        model.input = input
        model.canReplace = canReplace
        model.cards = zip(environment.library.presets, outcomes).map { preset, outcome in
            var job = RunJob(preset: preset, account: account)
            var card = PanelModel.Card(job: job, source: input, showsDiff: preset.showsDiff)
            switch outcome {
            case .waiting:
                break
            case .streaming(let text):
                card.text = text
                card.phase = .streaming
            case .failed(let error):
                card.phase = .failed(error)
            case .done(let text, let finish, let otherModel):
                if let otherModel {
                    job.account.model = otherModel
                    card.job = job
                }
                card.text = text
                card.phase = .done(CardResult(text: text, finish: finish, duration: .milliseconds(900)))
                if preset.showsDiff { card.diff = WordDiff.compute(old: input, new: text) }
            }
            return card
        }
        model.selectedID = model.cards.first?.id
        model.requestFocus(.cards)
    }
}
#endif
