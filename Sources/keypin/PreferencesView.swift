import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: UpdateViewModel
    @Binding var showsHelp: Bool
    let showAbout: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingsGroup {
                loginRow
                InsetDivider()
                SettingRow(icon: .language, title: L10n.text("panel.language")) {
                    languageMenu
                }
            }

            SettingsGroup {
                navigation(icon: .keyboard, title: L10n.text("ui.keyboard-settings"),
                           accessory: "arrow.up.forward", id: "settings-keyboard") {
                    openKeyboardSettings(isPreview: model.isPreview)
                }
                InsetDivider()
                navigation(icon: .setup, title: L10n.text("setup.reopen"),
                           id: "setup-reopen", action: model.beginSetup)
                    .disabled(model.configError || model.loginBusy)
                InsetDivider()
                navigation(icon: .help, title: L10n.text("ui.how-title"),
                           accessory: showsHelp ? "chevron.up" : "chevron.down", id: "keeping-help") {
                    showsHelp.toggle()
                }
                .accessibilityValue(L10n.text(showsHelp ? "ui.less" : "ui.details"))
                if showsHelp {
                    VStack(alignment: .leading, spacing: 6) {
                        shortcut("ui.shortcut-toggle", keys: ["⇧⌘P"])
                        shortcut("ui.search", keys: ["⌘F"])
                        shortcut("ui.shortcut-select", keys: ["↑", "↓", "↩"])
                        Text(L10n.text("ui.how-body")).secondaryLabel().padding(.top, 3)
                    }
                    .padding(.leading, PanelMetrics.settingInset)
                    .padding(.trailing, 10).padding(.bottom, 10)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("shortcut-list")
                }
            }

            SettingsGroup(title: L10n.text("ui.diagnostics")) {
                SettingRow(icon: .privacy, title: L10n.text("panel.diagnostic-metadata"),
                           caption: L10n.text("panel.diagnostic-metadata-help")) {
                    Toggle(L10n.text("panel.diagnostic-metadata"), isOn: Binding(
                        get: { model.diagnosticMetadataEnabled }, set: model.setDiagnosticMetadataEnabled))
                        .panelSwitch()
                        .accessibilityHint(L10n.text("panel.diagnostic-metadata-help"))
                        .accessibilityIdentifier("diagnostic-metadata")
                }
                InsetDivider()
                navigation(icon: .logs, title: L10n.text("ui.diagnostic-logs"),
                           accessory: "arrow.up.forward", id: "diagnostic-logs", action: openDiagnosticLogs)
                    .help(L10n.text("ui.diagnostic-logs-help"))
                    .accessibilityHint(L10n.text("ui.diagnostic-logs-help"))
            }

            SettingsGroup {
                Button(action: showAbout) {
                    SettingRow(icon: .about, title: L10n.text("about.title")) {
                        if let version = updates.pendingUpdateVersion {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                                .accessibilityLabel(L10n.format("about.update.available", version))
                        } else if let version = updates.info.version {
                            Text(version).monospacedDigit().secondaryLabel()
                        }
                        accessory("chevron.right")
                    }
                }
                .buttonStyle(PanelButtonStyle(.row))
                .accessibilityIdentifier("about")
            }
        }
    }

    private func shortcut(_ key: String, keys: [String]) -> some View {
        HStack(spacing: 3) {
            Text(L10n.text(key)).secondaryLabel()
            Spacer(minLength: 3)
            ForEach(keys, id: \.self) { ShortcutKey(text: $0) }
        }
        .accessibilityElement(children: .combine)
    }

    private var loginRow: some View {
        SettingRow(icon: .login, title: L10n.text("panel.login")) {
            if model.loginBusy {
                ProgressView().controlSize(.small).frame(width: 32)
                    .accessibilityLabel(L10n.text("state.updating"))
                    .accessibilityIdentifier("login-progress")
            } else {
                Toggle(L10n.text("panel.login"), isOn: Binding(get: { model.loginEnabled }, set: model.setLogin))
                    .panelSwitch()
                    .accessibilityHint(L10n.text("panel.login.caption"))
                    .accessibilityIdentifier("login-enabled")
            }
        }
        .help(L10n.text("panel.login.caption"))
    }

    private static let languages = [("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"),
                                    ("ja", "日本語"), ("ko", "한국어")]

    private var languageMenu: some View {
        let title = Self.languages.first { $0.0 == model.language }?.1 ?? L10n.text("lang.system.short")
        return Menu {
            Picker(L10n.text("panel.language"), selection: Binding(get: { model.language ?? "" },
                        set: { model.setLanguage($0.isEmpty ? nil : $0) })) {
                Text(L10n.text("lang.system")).tag("")
                Divider()
                ForEach(Self.languages, id: \.0) { code, name in Text(name).tag(code) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(title).accessibilityLabel(L10n.text("panel.language"))
        }
        .menuStyle(.borderlessButton)
        .disabled(model.configError)
        .accessibilityLabel(L10n.text("panel.language"))
        .accessibilityValue(title)
        .accessibilityIdentifier("language")
    }

    private func accessory(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary).frame(width: 14).accessibilityHidden(true)
    }

    private func navigation(icon: SettingIcon, title: String, accessory symbolName: String = "chevron.right",
                            id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingRow(icon: icon, title: title) { accessory(symbolName) }
        }
        .buttonStyle(PanelButtonStyle(.row))
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func openDiagnosticLogs() {
        guard !model.isPreview else { return }
        do {
            let directory = try DiagnosticLogStore.shared.prepareDirectory()
            guard NSWorkspace.shared.open(directory) else { throw CocoaError(.fileReadUnknown) }
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.text("warn.diagnostic-logs")
            alert.runModal()
        }
    }
}
