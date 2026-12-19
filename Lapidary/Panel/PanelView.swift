import LapidaryCore
import SwiftUI

struct PanelView: View {
    /// Set by the state renderer: materials are composited by the window server and come out
    /// transparent offscreen.
    static var isSnapshot = false

    @Bindable var model: PanelModel
    @FocusState private var focus: PanelModel.Zone?

    var body: some View {
        let rows = model.rows
        VStack(spacing: 0) {
            composer(hasResults: !rows.isEmpty)
            chips
            if let notice = model.notice {
                NoticeBar(notice: notice, model: model)
            }
            if rows.isEmpty {
                emptyState
            } else {
                results(rows)
            }
            footer
        }
        // The window is clear, so anything the content left uncovered would be a hole.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PanelSurface())
        .background(shortcuts)
        .onChange(of: model.focusRequest.tick) { focus = model.focusRequest.zone }
        .onAppear { focus = model.focusRequest.zone }
    }

    // MARK: Composer

    private func composer(hasResults: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.input)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($focus, equals: .editor)
                if model.input.isEmpty {
                    Text("Paste or type the text to improve")
                        .foregroundStyle(.secondary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: focus == .editor || !hasResults ? 120 : 52)

            HStack(spacing: 8) {
                languageMenu
                Spacer()
                Button {
                    model.openSettings(.providers)
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")

                if model.isRunning {
                    Button("Stop") { model.stop() }
                        .help("⌘.")
                } else {
                    Button(hasResults ? "Run again  ⌘↩" : "Run  ⌘↩") { model.run() }
                        .disabled(!model.hasText)
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 12))
        .padding([.horizontal, .top], 12)
        .animation(.snappy(duration: 0.15), value: focus)
    }

    private var languageMenu: some View {
        Menu {
            Picker("Language", selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                Text("Keep the input's language").tag(LanguageTarget.keepInput)
                Divider()
                ForEach(model.settings.myLanguages, id: \.self) { tag in
                    Text(LanguageCatalog.name(of: tag)).tag(LanguageTarget.target(tag))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(languageTitle, systemImage: "globe")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("⌘L")
    }

    private var languageTitle: String {
        switch model.language {
        case .keepInput: String(localized: "Keep language")
        case .target(let tag): LanguageCatalog.name(of: tag)
        }
    }

    // MARK: Chips

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.presets) { preset in
                    Toggle(preset.name, isOn: Binding(
                        get: { model.activePresets.contains(preset.id) },
                        set: { _ in model.toggle(preset) }))
                    .toggleStyle(ChipStyle())
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 10)
    }

    // MARK: Results

    private func results(_ rows: [PanelModel.Row]) -> some View {
        let selected = model.selectedRowIndex
        let common = model.commonModel
        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: estimated heights make rows jump while text streams in.
                VStack(spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        ResultRow(
                            row: row, number: index + 1, isSelected: index == selected,
                            modelName: row.lead.job.account.model == common ? nil : modelName(row.lead)
                        )
                        .equatable()
                        .id(row.id)
                        .onTapGesture { model.selectRow(at: index) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .cards)
            .onKeyPress(phases: .down, action: handle)
            .onChange(of: model.selectedRowIndex) { _, index in
                guard let index, rows.indices.contains(index) else { return }
                withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(rows[index].id) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Spacer()
            Text("Results appear here, one per preset.").foregroundStyle(.secondary)
            Text("⌘Return runs the presets above.").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Footer

    private var footer: some View {
        let row = model.selectedRow
        let usable = row?.lead.usableText != nil
        return HStack(spacing: 6) {
            if let toast = model.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            } else {
                Text(footerStatus(row))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let row {
                if usable {
                    Button(row.lead.showsDiff ? "Hide changes  D" : "Show changes  D") { model.toggleDiff() }
                        .buttonStyle(.borderless)
                }
                if !row.isBusy {
                    Button(row.lead.isTruncated ? "Retry longer  R" : "Retry  R") { model.retrySelected() }
                        .buttonStyle(.borderless)
                }
                Button("Copy  ⌘C") { model.copySelected() }
                    .disabled(!usable)
                // No keyboard shortcut here: Return in the editor must stay a newline. The results
                // list handles Return itself.
                Button(model.canReplace ? "Replace  ↩" : "Copy and close  ↩") { model.acceptSelected() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!usable)
            }
        }
        .font(.callout)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(.quaternary.opacity(0.35))
    }

    private func footerStatus(_ row: PanelModel.Row?) -> String {
        if model.isRunning {
            let done = model.cards.filter { !$0.isBusy }.count
            return String(localized: "\(done) of \(model.cards.count) done")
        }
        guard let card = row?.lead else {
            return String(localized: "⌘Return run · ⌘L language · Esc close")
        }
        var parts = [modelName(card), card.job.account.kind.displayName]
        if case .done(let result) = card.phase {
            let (seconds, attoseconds) = result.duration.components
            parts.append(String(format: "%.1f s", Double(seconds) + Double(attoseconds) / 1e18))
        }
        return parts.joined(separator: " · ")
    }

    private func modelName(_ card: PanelModel.Card) -> String {
        model.environment.modelName(card.job.account)
    }

    // MARK: Keyboard

    /// Only Command shortcuts live here: they resolve before the editor sees a key, so a plain
    /// letter or Return would fire while typing. Those go through the results list instead.
    private var shortcuts: some View {
        Group {
            Button("") { model.run() }.keyboardShortcut(.return, modifiers: .command)
            Button("") { model.run() }.keyboardShortcut("r", modifiers: .command)
            Button("") { model.stop() }.keyboardShortcut(".", modifiers: .command)
            Button("") { model.cycleLanguage() }.keyboardShortcut("l", modifiers: .command)
            Button("") { model.requestFocus(.editor) }.keyboardShortcut("e", modifiers: .command)
            Button("") { model.openSettings(.providers) }.keyboardShortcut(",", modifiers: .command)
            Button("") { model.copySelected() }
                .keyboardShortcut("c", modifiers: .command)
                .disabled(focus != .cards)
            ForEach(1..<10) { number in
                Button("") { model.selectRow(at: number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .upArrow:
            model.moveSelection(by: -1)
        case .downArrow:
            model.moveSelection(by: 1)
        case .return where press.modifiers.contains(.shift):
            model.copySelected()
            model.close()
        case .return:
            model.acceptSelected()
        default:
            switch press.characters {
            case "j": model.moveSelection(by: 1)
            case "k": model.moveSelection(by: -1)
            case "r": model.retrySelected()
            case "d": model.toggleDiff()
            case "1"..."9": model.selectRow(at: (Int(press.characters) ?? 1) - 1)
            default: return .ignored
            }
        }
        return .handled
    }
}

/// Liquid Glass behind the whole panel. The surfaces inside stay plain fills: glass on top of
/// glass is hard to read.
private struct PanelSurface: ViewModifier {
    func body(content: Content) -> some View {
        if PanelView.isSnapshot {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else {
            content.glassEffect(.regular, in: ConcentricRectangle())
        }
    }
}

/// Neutral capsules with a check when on. The accent color stays for selection and the one
/// primary action.
private struct ChipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                if configuration.isOn {
                    Image(systemName: "checkmark").font(.caption2.weight(.bold))
                }
                configuration.label
            }
            .font(.callout)
            .foregroundStyle(configuration.isOn ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background {
                if configuration.isOn {
                    Capsule().fill(.quaternary)
                } else {
                    Capsule().strokeBorder(.quaternary)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

private struct NoticeBar: View {
    let notice: PanelModel.Notice
    let model: PanelModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            actions.controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var message: String {
        switch notice {
        case .noProvider:
            String(localized: "Add an API key to start.")
        case .permissionNeeded:
            String(localized: "To read your selection, Lapidary needs the Accessibility permission.")
        case .unreadable(let appName):
            String(localized: "Couldn't read the selection in \(appName). Paste it here.")
        case .secureField:
            String(localized: "Lapidary doesn't read password fields.")
        case .tooLong(let characters):
            String(localized: "This text has \(characters) characters, so it didn't run on its own.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch notice {
        case .noProvider:
            Button("Add a key") { model.openSettings(.providers) }
        case .permissionNeeded:
            Button("Not now, I'll paste") { model.dismissPermissionNotice() }
            Button("Open System Settings") { TextTarget.requestPermission() }
        case .tooLong:
            Button("Run anyway") { model.run() }
        case .unreadable, .secureField:
            EmptyView()
        }
    }
}
