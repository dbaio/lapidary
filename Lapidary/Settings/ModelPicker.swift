import LapidaryCore
import SwiftUI

/// Pick a model without knowing its exact ID. Suggestions come bundled, so this works with no
/// key; the provider's live list adds whatever is newer than this build.
struct ModelPicker: View {
    let environment: AppEnvironment
    let kind: ProviderKind
    /// A key typed in the form but not saved yet still has to work here.
    let typedKey: String
    @Binding var model: String
    @Environment(\.dismiss) private var dismiss

    @State private var selection = ""
    @State private var typedModel = ""
    @State private var liveModels: [String] = []
    @State private var liveStatus = LiveStatus.loading

    private enum LiveStatus: Equatable {
        case loading, loaded, failed(String)
    }

    private var defaults: ProviderDefaults? { environment.catalog.provider(kind) }
    private var suggestions: [ModelSuggestion] { defaults?.models ?? [] }
    private var suggested: ModelSuggestion? { suggestions.first { $0.suggested == true } }
    private var otherModels: [String] {
        let known = Set(suggestions.map(\.id))
        return liveModels.filter { !known.contains($0) }
    }
    private var chosen: String {
        let typed = typedModel.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? selection : typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose a model for \(kind.displayName)")
                .font(.title3.weight(.semibold))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let suggested { suggestionBox(suggested) }
                    if !suggestions.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(suggestions) { row($0) }
                        }
                    }
                    liveSection
                    TextField("Or type a model ID", text: $typedModel)
                        .textFieldStyle(.roundedBorder)
                    if suggestions.contains(where: { $0.costOfTypicalRun != nil }) {
                        Text("Costs are estimates for five rewrites of a 200-word text, from prices checked in November 2026. Your provider bills you directly.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }

            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Use this model") {
                    model = chosen
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 520, height: 560)
        .task {
            selection = model.isEmpty ? (defaults?.defaultModel ?? "") : model
            await loadLiveModels()
        }
    }

    private func suggestionBox(_ model: ModelSuggestion) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "star.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("Suggested: \(model.name)").font(.headline)
                Text(model.note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(.yellow.opacity(0.12), in: .rect(cornerRadius: 8))
    }

    private func row(_ model: ModelSuggestion) -> some View {
        choice(id: model.id) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).fontWeight(.medium)
                Text(model.note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let cost = model.costOfTypicalRun {
                Text("≈ \(Self.format(cost))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var liveSection: some View {
        switch liveStatus {
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Asking \(kind.displayName) for the models on your account…")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text("Couldn't load the full list: \(message)")
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        case .loaded where !otherModels.isEmpty:
            VStack(alignment: .leading, spacing: 6) {
                Text("Other models on your account").font(.subheadline.weight(.semibold))
                ForEach(otherModels, id: \.self) { id in
                    choice(id: id) {
                        Text(id).font(.callout.monospaced())
                        Spacer()
                    }
                }
            }
        case .loaded:
            EmptyView()
        }
    }

    private func choice(id: String, @ViewBuilder content: () -> some View) -> some View {
        let isSelected = typedModel.isEmpty && selection == id
        return Button {
            selection = id
            typedModel = ""
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                content()
            }
            .padding(10)
            .background(.quaternary.opacity(isSelected ? 0.8 : 0.3), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func loadLiveModels() async {
        guard let account = environment.catalog.makeAccount(kind: kind, model: "listing") else {
            liveStatus = .loaded
            return
        }
        do {
            var key = typedKey.isEmpty ? nil : Secret(typedKey)
            if key == nil { key = await environment.secrets.secret(account.keyRef) }
            var listing = account
            let saved = environment.settings.account(kind: kind)
            listing.workspaceID = saved?.workspaceID
            if kind.hasEditableURL, let url = saved?.baseURL { listing.baseURL = url }
            let lister = ModelLister(transport: URLSessionTransport(), catalog: environment.catalog)
            liveModels = try await lister.models(for: listing, key: key)
            liveStatus = .loaded
        } catch LapidaryError.missingAPIKey {
            liveStatus = .failed(String(localized: "add your API key first."))
        } catch let error as LapidaryError {
            liveStatus = .failed(error.userMessage)
        } catch {
            liveStatus = .failed(error.localizedDescription)
        }
    }

    private static func format(_ cost: Double) -> String {
        String(format: cost < 0.01 ? "$%.3f" : "$%.2f", cost)
    }
}

/// The form row: shows the current choice and opens the picker.
struct ModelRow: View {
    let environment: AppEnvironment
    let kind: ProviderKind
    var typedKey = ""
    var emptyTitle: String?
    @Binding var model: String
    @State private var isPicking = false

    private var defaults: ProviderDefaults? { environment.catalog.provider(kind) }

    private var title: String {
        let id = model.isEmpty ? defaults?.defaultModel : model
        guard let id else { return emptyTitle ?? String(localized: "Choose a model") }
        if model.isEmpty, let emptyTitle { return emptyTitle }
        return defaults?.models?.first { $0.id == id }?.name ?? id
    }

    var body: some View {
        LabeledContent("Model") {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(.secondary)
                Button("Choose…") { isPicking = true }
            }
        }
        .sheet(isPresented: $isPicking) {
            ModelPicker(environment: environment, kind: kind, typedKey: typedKey, model: $model)
        }
    }
}
