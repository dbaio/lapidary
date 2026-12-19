import KeyboardShortcuts
import LapidaryCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    let environment: AppEnvironment
    @Bindable var selection: SettingsSelection

    var body: some View {
        TabView(selection: $selection.pane) {
            ProvidersPane(environment: environment)
                .tabItem { Label("Providers", systemImage: "key") }
                .tag(SettingsPane.providers)
            PresetsPane(environment: environment)
                .tabItem { Label("Presets", systemImage: "slider.horizontal.3") }
                .tag(SettingsPane.presets)
            LanguagesPane(settings: environment.settings)
                .tabItem { Label("Languages", systemImage: "globe") }
                .tag(SettingsPane.languages)
            ShortcutsPane()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
                .tag(SettingsPane.shortcuts)
            GeneralPane(settings: environment.settings)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsPane.general)
        }
        .frame(minWidth: 680, minHeight: 460)
    }
}

enum LanguageCatalog {
    static let tags = [
        "en", "pt-BR", "pt-PT", "es", "fr", "de", "it", "nl", "pl", "ru", "uk", "tr", "ar", "hi",
        "ja", "ko", "zh-Hans", "zh-Hant",
    ].map(LanguageTag.init(rawValue:))

    static func name(of tag: LanguageTag) -> String {
        Locale.current.localizedString(forIdentifier: tag.rawValue) ?? tag.rawValue
    }
}

private struct LanguagesPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                ForEach(LanguageCatalog.tags, id: \.self) { tag in
                    Toggle(LanguageCatalog.name(of: tag), isOn: Binding(
                        get: { settings.myLanguages.contains(tag) },
                        set: { isOn in
                            if isOn {
                                settings.myLanguages.append(tag)
                            } else {
                                settings.myLanguages.removeAll { $0 == tag }
                            }
                        }))
                }
            } header: {
                Text("My languages")
            } footer: {
                Text("These appear in the panel's language menu. By default a text keeps its own language, including Portuguese and English mixed together.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutsPane: View {
    var body: some View {
        Form {
            KeyboardShortcuts.Recorder("Open Lapidary", name: .openPanel)
        }
        .formStyle(.grouped)
    }
}

private struct GeneralPane: View {
    @Bindable var settings: AppSettings
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var trusted = TextTarget.isTrusted

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Running") {
                Toggle("Run automatically when text is captured", isOn: $settings.autoRun)
                Stepper(value: $settings.autoRunLimit, in: 500...50_000, step: 500) {
                    Text("Ask first above \(settings.autoRunLimit) characters")
                }
            }
            Section("Capturing text") {
                LabeledContent("Accessibility") {
                    if trusted {
                        Label("Enabled", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Enable…") { TextTarget.requestPermission() }
                    }
                }
                Toggle("Use the clipboard when an app can't be read directly", isOn: $settings.copyFallback)
            }
            Section("Where your text goes") {
                Text("Text goes directly from this Mac, over HTTPS, to the provider chosen for each preset, with your key. There is no Lapidary server, no analytics and no crash reporting. Lapidary writes nothing to disk except your settings and presets, and it keeps no history.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { trusted = TextTarget.isTrusted }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
