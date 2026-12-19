import Foundation
import LapidaryCore
import Observation

@Observable
final class PanelModel {
    struct Card: Identifiable, Equatable {
        enum Phase: Equatable {
            case waiting, streaming
            case done(CardResult)
            case failed(LapidaryError)
        }

        var job: RunJob
        /// The text this run was given. Diffs compare against it, not against the editor, which
        /// may have changed since.
        var source: String
        var text = ""
        var phase = Phase.waiting
        var showsDiff: Bool
        var diff: WordDiff?

        var id: RunJob.ID { job.id }

        var isBusy: Bool {
            switch phase {
            case .waiting, .streaming: true
            case .done, .failed: false
            }
        }

        /// Refused output is discarded, so only a real result can be replaced or copied.
        var usableText: String? {
            guard case .done(let result) = phase, !text.isEmpty else { return nil }
            if case .refused = result.finish { return nil }
            return text
        }

        var isTruncated: Bool {
            if case .done(let result) = phase { return result.finish == .truncated }
            return false
        }

        /// Only complete results group: a cut-off text matching another is worth seeing apart.
        var groupingKey: String? {
            guard case .done(let result) = phase, result.finish == .complete, let text = usableText else { return nil }
            return ResultGrouping.key(for: text)
        }
    }

    /// One visible line: a card, or several cards that produced the same text.
    struct Row: Identifiable, Equatable {
        var cards: [Card]

        var lead: Card { cards[0] }
        var id: RunJob.ID { lead.id }
        var isBusy: Bool { cards.contains(where: \.isBusy) }
    }

    enum Notice: Equatable {
        case noProvider
        case permissionNeeded
        case unreadable(appName: String)
        case secureField
        case tooLong(characters: Int)
    }

    enum Zone { case editor, cards }

    var input = ""
    var cards: [Card] = []
    var selectedID: RunJob.ID?
    var language = LanguageTarget.keepInput
    var activePresets: Set<UUID> = []
    var notice: Notice?
    var toast: String?
    var canReplace = false
    /// Bumped to move focus, so asking for the same zone twice still works.
    var focusRequest = (zone: Zone.editor, tick: 0)

    var openSettings: (SettingsPane) -> Void = { _ in }
    var close: () -> Void = {}
    var replace: (String) -> Void = { _ in }

    let environment: AppEnvironment
    /// One run per card, so a card can be cancelled alone. The engine keeps one gate per account
    /// across runs, so the provider's concurrency cap still holds.
    private var runs: [RunJob.ID: (handle: RunHandle?, task: Task<Void, Never>)] = [:]
    private var toastTask: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        activePresets = Set(environment.library.presets.filter(\.runsByDefault).map(\.id))
    }

    var presets: [Preset] { environment.library.presets }
    var settings: AppSettings { environment.settings }
    var hasText: Bool { !input.allSatisfy(\.isWhitespace) }
    var isRunning: Bool { cards.contains(where: \.isBusy) }

    var rows: [Row] {
        ResultGrouping.groups(cards.map(\.groupingKey)).map { group in
            Row(cards: group.map { cards[$0] })
        }
    }

    /// The selection follows a card, so it survives that card joining a group.
    var selectedRowIndex: Int? {
        let rows = rows
        guard !rows.isEmpty else { return nil }
        guard let selectedID else { return 0 }
        return rows.firstIndex { row in row.cards.contains { $0.id == selectedID } } ?? 0
    }

    var selectedRow: Row? {
        selectedRowIndex.map { rows[$0] }
    }

    /// The model most cards used. A row names its model only when it differs from this one.
    /// Ties go to the first model in card order, so the label doesn't hop between rows on redraw.
    var commonModel: String? {
        let models = cards.map(\.job.account.model)
        let counts = Dictionary(grouping: models, by: { $0 }).mapValues(\.count)
        guard let top = counts.values.max() else { return nil }
        return models.first { counts[$0] == top }
    }

    var focusZoneOnShow: Zone { cards.isEmpty ? .editor : .cards }

    /// Called each time the panel opens. A failed capture keeps the last run on screen, which
    /// is how an accidental Esc gets recovered.
    func begin(capture: TextTarget.Capture, canReplace: Bool) {
        self.canReplace = false
        notice = settings.defaultAccount == nil ? .noProvider : nil
        activePresets = Set(presets.filter(\.runsByDefault).map(\.id))

        switch capture {
        case .text(let text):
            input = text
            cards = []
            self.canReplace = canReplace
            if notice == nil { autoRun() }
        case .permissionNeeded where !settings.permissionNoticeDismissed:
            notice = notice ?? .permissionNeeded
        case .secureField:
            notice = notice ?? .secureField
        case .unreadable(let appName):
            notice = notice ?? .unreadable(appName: appName)
        case .noSelection, .permissionNeeded:
            break
        }
        // The last run stays on screen, so the chips must match its cards, not the defaults.
        if !cards.isEmpty {
            activePresets = Set(cards.map(\.job.preset.id))
        }
    }

    private func autoRun() {
        guard settings.autoRun else { return }
        guard input.count <= settings.autoRunLimit else {
            notice = .tooLong(characters: input.count)
            return
        }
        run()
    }

    func run() {
        stop()
        notice = nil
        guard hasText else { return }
        let jobs = presets.filter { activePresets.contains($0.id) }.compactMap(environment.job(for:))
        guard !jobs.isEmpty else {
            notice = settings.defaultAccount == nil ? .noProvider : nil
            cards = []
            return
        }
        cards = jobs.map { Card(job: $0, source: input, showsDiff: $0.preset.showsDiff) }
        selectedID = cards.first?.id
        start(jobs, text: input)
        requestFocus(.cards)
    }

    /// Cards still running show as stopped instead of waiting forever.
    func stop() {
        for run in runs.values {
            run.handle?.cancel()
            run.task.cancel()
        }
        runs = [:]
        for index in cards.indices where cards[index].isBusy {
            cards[index].phase = .failed(.cancelled)
        }
    }

    /// Retrying a merged row retries every card in it, so the group cannot half-dissolve.
    func retrySelected() {
        guard let row = selectedRow, !row.isBusy else { return }
        let doubling = row.lead.isTruncated
        var jobs: [RunJob] = []
        for card in row.cards {
            guard let index = cards.firstIndex(where: { $0.id == card.id }) else { continue }
            if doubling {
                var notes: [CardNote] = []
                if case .done(let result) = cards[index].phase { notes = result.notes }
                cards[index].job.maxOutputTokens = RetryPolicy.longerOutputCap(
                    jobCap: cards[index].job.maxOutputTokens, characters: cards[index].source.count, notes: notes)
            }
            cards[index].text = ""
            cards[index].diff = nil
            cards[index].phase = .waiting
            jobs.append(cards[index].job)
        }
        start(jobs, text: row.lead.source)
    }

    func toggle(_ preset: Preset) {
        if activePresets.remove(preset.id) != nil {
            for card in cards where card.job.preset.id == preset.id { cancelRun(card.id) }
            cards.removeAll { $0.job.preset.id == preset.id }
            return
        }
        activePresets.insert(preset.id)
        guard let source = cards.first?.source, let job = environment.job(for: preset) else { return }
        cards.append(Card(job: job, source: source, showsDiff: preset.showsDiff))
        start([job], text: source)
    }

    func setLanguage(_ target: LanguageTarget) {
        guard target != language else { return }
        language = target
        if !cards.isEmpty { run() }
    }

    func cycleLanguage() {
        let options = [LanguageTarget.keepInput] + settings.myLanguages.map(LanguageTarget.target)
        let next = ((options.firstIndex(of: language) ?? 0) + 1) % options.count
        setLanguage(options[next])
    }

    func selectRow(at index: Int) {
        let rows = rows
        guard rows.indices.contains(index) else { return }
        selectedID = rows[index].id
        requestFocus(.cards)
    }

    func moveSelection(by delta: Int) {
        let count = rows.count
        guard count > 0 else { return }
        selectRow(at: ((selectedRowIndex ?? 0) + delta + count) % count)
    }

    /// Shows or hides the changes on every result at once, so the rewrites can be compared. The
    /// selected row decides which way, since it is the one the footer button describes.
    func toggleDiff() {
        guard let row = selectedRow, row.lead.usableText != nil else { return }
        let showing = !row.lead.showsDiff
        for index in cards.indices {
            cards[index].showsDiff = showing
            fillDiff(at: index)
        }
    }

    /// Return on a row: replace when there is somewhere to put it, otherwise copy and close.
    func acceptSelected() {
        guard let text = selectedRow?.lead.usableText else { return }
        if canReplace {
            replace(text)
        } else {
            copySelected()
            close()
        }
    }

    func copySelected() {
        guard let text = selectedRow?.lead.usableText else { return }
        Clipboard.copy(text)
        show(toast: String(localized: "Copied"))
    }

    func showCopiedInstead() {
        canReplace = false
        show(toast: String(localized: "Couldn't replace it. Copied: paste with ⌘V."))
    }

    func requestFocus(_ zone: Zone) {
        focusRequest = (zone, focusRequest.tick + 1)
    }

    func dismissPermissionNotice() {
        settings.permissionNoticeDismissed = true
        notice = nil
    }

    private func show(toast text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func start(_ jobs: [RunJob], text: String) {
        let engine = environment.engine
        for job in jobs {
            // A retry can arrive while the card's last run is still closing its stream.
            cancelRun(job.id)
            let plan = RunPlan(text: text, language: language, myLanguages: settings.myLanguages, jobs: [job])
            let task = Task { [weak self] in
                let handle = await engine.run(plan)
                // Stop can land while the engine is starting, before there is a handle to cancel.
                guard !Task.isCancelled else {
                    handle.cancel()
                    return
                }
                self?.runs[job.id]?.handle = handle
                for await event in handle.events {
                    // Events already queued still arrive after Stop. Applying them would bring a
                    // stopped card back as running, and the engine sends nothing to correct it.
                    guard !Task.isCancelled else { break }
                    self?.apply(event)
                }
                // A cancelled run was already taken out, and the entry may belong to a newer one.
                if !Task.isCancelled { self?.runs[job.id] = nil }
            }
            runs[job.id] = (nil, task)
        }
    }

    private func cancelRun(_ id: RunJob.ID) {
        guard let run = runs.removeValue(forKey: id) else { return }
        run.handle?.cancel()
        run.task.cancel()
    }

    private func apply(_ event: RunEvent) {
        switch event {
        case .started(let id, _):
            update(id) { $0.text = ""; $0.phase = .waiting }
        case .text(let id, let snapshot):
            update(id) { $0.text = snapshot; $0.phase = .streaming }
        case .retrying(let id, _, _):
            update(id) { $0.text = ""; $0.phase = .waiting }
        case .finished(let id, let result):
            update(id) {
                $0.text = result.text
                $0.diff = result.diff
                $0.phase = .done(result)
            }
            if let index = cards.firstIndex(where: { $0.id == id }) { fillDiff(at: index) }
        case .failed(let id, let error):
            update(id) { $0.phase = .failed(error) }
        case .runCompleted:
            break
        }
    }

    private func update(_ id: RunJob.ID, _ change: (inout Card) -> Void) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        change(&cards[index])
    }

    private func fillDiff(at index: Int) {
        let card = cards[index]
        guard card.showsDiff, card.diff == nil, let text = card.usableText else { return }
        cards[index].diff = WordDiff.compute(old: card.source, new: text)
    }
}
