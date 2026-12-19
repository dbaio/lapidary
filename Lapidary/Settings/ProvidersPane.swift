import LapidaryCore
import SwiftUI

struct ProvidersPane: View {
    let environment: AppEnvironment
    @State private var selected = ProviderKind.anthropic
    @State private var configured: Set<ProviderKind> = []

    private var settings: AppSettings { environment.settings }

    var body: some View {
        HStack(spacing: 0) {
            List(ProviderKind.allCases, id: \.self, selection: $selected) { kind in
                HStack {
                    Text(kind.displayName)
                    Spacer()
                    if settings.defaultAccount?.kind == kind {
                        Text("Default").font(.caption).foregroundStyle(.secondary)
                    } else if settings.account(kind: kind) != nil {
                        Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 210)

            ProviderDetail(environment: environment, kind: selected)
                .id(selected)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ProviderDetail: View {
    let environment: AppEnvironment
    let kind: ProviderKind

    @State private var key = ""
    @State private var keySaved = false
    @State private var fromEnvironment = false
    @State private var model = ""
    @State private var baseURL = ""
    @State private var workspaceID = ""
    @State private var status: Status?
    @State private var testing = false

    private enum Status {
        case ok(String), failed(String)
    }

    private var settings: AppSettings { environment.settings }
    private var defaults: ProviderDefaults? { environment.catalog.provider(kind) }
    private var account: ProviderAccount? { settings.account(kind: kind) }
    private var ref: SecretRef { SecretRef(id: kind.rawValue) }
    private var resolvedModel: String? {
        let typed = model.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? defaults?.defaultModel : typed
    }

    private var canSave: Bool {
        guard resolvedModel != nil else { return false }
        return !kind.needsKey || keySaved || fromEnvironment || !key.isEmpty
    }

    var body: some View {
        Form {
            Section(kind.displayName) {
                if kind.needsKey {
                    if fromEnvironment {
                        LabeledContent("API key", value: String(localized: "From the environment"))
                    } else {
                        SecureField("API key", text: $key, prompt: Text(keySaved ? "Saved in the Keychain" : "Paste your key"))
                    }
                }
                ModelRow(environment: environment, kind: kind, typedKey: key, model: $model)
                if kind.hasEditableURL {
                    TextField("Address", text: $baseURL, prompt: Text(defaults?.baseURL.absoluteString ?? ""))
                }
                if kind == .anthropic {
                    TextField("Workspace ID", text: $workspaceID, prompt: Text("Only for keys not tied to a workspace"))
                }
            }

            Section {
                HStack {
                    Button("Save") { Task { await save() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSave)
                    Button("Test connection") { Task { await test() } }
                        .disabled(!canSave || testing)
                    if testing { ProgressView().controlSize(.small) }
                    Spacer()
                    if account != nil, settings.defaultAccount?.kind != kind {
                        Button("Make default") { settings.defaultAccountID = account?.id }
                    }
                    if account != nil {
                        Button("Remove", role: .destructive) { Task { await remove() } }
                    }
                }
                if let status {
                    switch status {
                    case .ok(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failed(let message):
                        Label(message, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                }
            }

            Section {
                Text(kind.privacyNote).font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func load() async {
        model = account?.model == defaults?.defaultModel ? "" : account?.model ?? ""
        workspaceID = account?.workspaceID ?? ""
        if kind.hasEditableURL, let url = account?.baseURL, url != defaults?.baseURL {
            baseURL = url.absoluteString
        }
        guard kind.needsKey else { return }
        fromEnvironment = await environment.secrets.isFromEnvironment(ref)
        keySaved = await environment.secrets.hasKey(ref)
    }

    @discardableResult
    private func save() async -> ProviderAccount? {
        guard var updated = environment.catalog.makeAccount(kind: kind, model: resolvedModel) else { return nil }
        updated.id = account?.id ?? updated.id
        updated.workspaceID = workspaceID.isEmpty ? nil : workspaceID
        if kind.hasEditableURL, let url = URL(string: baseURL), url.scheme != nil {
            updated.baseURL = url
        }
        if !key.isEmpty {
            await environment.secrets.set(Secret(key), for: ref)
            key = ""
            keySaved = true
            if await environment.secrets.persistenceFailed {
                status = .failed(String(localized: "Couldn't write to the Keychain. The key works until you quit."))
            }
        }
        settings.upsert(updated)
        return updated
    }

    private func remove() async {
        await environment.secrets.set(nil, for: ref)
        settings.removeAccount(kind: kind)
        keySaved = false
        status = nil
    }

    /// Sends a one-word request through the same engine as a real run, so this tests what a run
    /// would do, parameters included.
    private func test() async {
        guard let saved = await save() else { return }
        testing = true
        defer { testing = false }
        status = nil

        let preset = Preset(name: "Connection test", instruction: "Return the text unchanged.")
        let plan = RunPlan(text: "ok", jobs: [RunJob(preset: preset, account: saved, maxOutputTokens: 64)])
        let start = ContinuousClock.now
        let handle = await environment.engine.run(plan)
        for await event in handle.events {
            switch event {
            case .finished:
                let elapsed = start.duration(to: .now).components.seconds
                status = .ok(String(localized: "Connected in about \(max(elapsed, 1)) s."))
            case .failed(_, let error):
                status = .failed(error.userMessage)
            default:
                break
            }
        }
    }
}
