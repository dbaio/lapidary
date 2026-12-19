import AppKit
import LapidaryCore
import SwiftUI
import UniformTypeIdentifiers

struct PresetsPane: View {
    let environment: AppEnvironment
    @State private var selectedID: UUID?
    @State private var message: String?

    private var library: PresetLibrary { environment.library }

    private var selected: Preset? {
        library.presets.first { $0.id == selectedID }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selectedID) {
                    ForEach(library.presets) { preset in
                        HStack {
                            Toggle("", isOn: Binding(
                                get: { preset.runsByDefault },
                                set: { isOn in
                                    var updated = preset
                                    updated.runsByDefault = isOn
                                    attempt { try library.save(updated) }
                                }))
                            .labelsHidden()
                            .help("Run by default")
                            Text(preset.name)
                        }
                        .tag(preset.id)
                    }
                    .onMove { library.move(from: $0, to: $1) }
                }
                Divider()
                toolbar
            }
            .frame(width: 240)

            if let selected {
                PresetEditor(environment: environment, preset: selected) {
                    selectedID = nil
                }
                .id(selected.id)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 6) {
                    Text("Pick a preset to edit it.").foregroundStyle(.secondary)
                    Text("Checked presets run by default.").font(.callout).foregroundStyle(.tertiary)
                    if let message {
                        Text(message).font(.callout).padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button {
                addPreset()
            } label: {
                Image(systemName: "plus")
            }
            .help("New preset")
            Menu {
                Button("Import…") { importPresets() }
                Button("Export all…") { exportPresets() }
                Divider()
                Button("Restore the original presets") {
                    attempt { try library.restoreSeeds() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
        }
        .buttonStyle(.borderless)
        .padding(8)
    }

    private func addPreset() {
        let preset = Preset(name: String(localized: "New preset"), instruction: "", runsByDefault: false)
        attempt {
            try library.save(preset)
            selectedID = preset.id
        }
    }

    private func importPresets() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [presetType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            let count = try library.importPresets(from: url)
            message = String(localized: "Imported \(count) preset(s).")
        }
    }

    private func exportPresets() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [presetType]
        panel.nameFieldStringValue = "Lapidary presets"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try library.exportPresets(library.presets, to: url) }
    }

    private var presetType: UTType {
        UTType("io.github.dbaio.lapidary.preset") ?? .json
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            message = error.localizedDescription
        }
    }
}

private struct PresetEditor: View {
    let environment: AppEnvironment
    @State var preset: Preset
    let onDelete: () -> Void

    @State private var accountID: UUID?
    @State private var model = ""
    @State private var fixedLanguage: LanguageTag?
    @State private var saveError: String?

    private var settings: AppSettings { environment.settings }

    private var presetProvider: ProviderKind? {
        (accountID.flatMap(settings.account(id:)) ?? settings.defaultAccount)?.kind
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $preset.name)
                VStack(alignment: .leading) {
                    Text("Instruction")
                    TextEditor(text: $preset.instruction)
                        .font(.body)
                        .frame(minHeight: 120)
                }
                Toggle("Show the changes as a diff", isOn: $preset.showsDiff)
            }
            Section("Output language") {
                Picker("Language", selection: $fixedLanguage) {
                    Text("Follow the panel").tag(LanguageTag?.none)
                    ForEach(settings.myLanguages, id: \.self) { tag in
                        Text(LanguageCatalog.name(of: tag)).tag(LanguageTag?.some(tag))
                    }
                }
            }
            Section("Model") {
                Picker("Provider", selection: $accountID) {
                    Text("Default provider").tag(UUID?.none)
                    ForEach(settings.accounts) { account in
                        Text(account.kind.displayName).tag(UUID?.some(account.id))
                    }
                }
                if let kind = presetProvider {
                    ModelRow(environment: environment, kind: kind, emptyTitle: String(localized: "Provider's default"), model: $model)
                    if !model.isEmpty {
                        Button("Use the provider's default") { model = "" }
                    }
                }
            }
            Section {
                HStack {
                    Button("Save") { save() }.buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Delete", role: .destructive) { delete() }
                }
                if let saveError {
                    Text(saveError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            let binding = settings.binding(for: preset.id)
            accountID = binding?.accountID
            model = binding?.model ?? ""
            if case .fixed(let tag) = preset.outputLanguage { fixedLanguage = tag }
        }
    }

    private func save() {
        preset.outputLanguage = fixedLanguage.map(PresetLanguage.fixed) ?? .followRun
        do {
            try environment.library.save(preset)
            settings.setBinding(PresetBinding(
                presetID: preset.id, accountID: accountID, model: model.isEmpty ? nil : model))
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func delete() {
        do {
            try environment.library.delete(preset)
            onDelete()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
