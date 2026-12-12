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
                SettingRow(symbol: "globe", title: L10n.text("panel.language")) {
                    languageMenu
                }
            }

            SettingsGroup {
                navigation(symbol: "keyboard", title: L10n.text("ui.keyboard-settings"),
                           accessory: "arrow.up.forward", id: "settings-keyboard") {
                    openKeyboardSettings(isPreview: model.isPreview)
                }
                InsetDivider()
                navigation(symbol: "wand.and.stars", title: L10n.text("setup.reopen"),
                           id: "setup-reopen", action: model.beginSetup)
                    .disabled(model.configError || model.loginBusy)
                InsetDivider()
                navigation(symbol: "questionmark.circle", title: L10n.text("ui.how-title"),
                           accessory: showsHelp ? "chevron.up" : "chevron.down", id: "keeping-help") {
                    showsHelp.toggle()
                }
                .accessibilityValue(L10n.text(showsHelp ? "ui.less" : "ui.details"))
                if showsHelp {
                    Text(L10n.text("ui.how-body")).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 39).padding(.trailing, 10).padding(.bottom, 9)
                }
            }

            SettingsGroup(title: L10n.text("ui.diagnostics")) {
                SettingRow(symbol: "hand.raised", title: L10n.text("panel.diagnostic-metadata"),
                           caption: L10n.text("panel.diagnostic-metadata-help")) {
                    Toggle(L10n.text("panel.diagnostic-metadata"), isOn: Binding(
                        get: { model.diagnosticMetadataEnabled }, set: model.setDiagnosticMetadataEnabled))
                        .panelSwitch()
                        .accessibilityHint(L10n.text("panel.diagnostic-metadata-help"))
                        .accessibilityIdentifier("diagnostic-metadata")
                }
                InsetDivider()
                navigation(symbol: "folder", title: L10n.text("ui.diagnostic-logs"),
                           accessory: "arrow.up.forward", id: "diagnostic-logs", action: openDiagnosticLogs)
                    .help(L10n.text("ui.diagnostic-logs-help"))
                    .accessibilityHint(L10n.text("ui.diagnostic-logs-help"))
            }

            SettingsGroup {
                Button(action: showAbout) {
                    SettingRow(symbol: "info.circle", title: L10n.text("about.title")) {
                        if let version = updates.pendingUpdateVersion {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                                .accessibilityLabel(L10n.format("about.update.available", version))
                        } else if let version = updates.info.version {
                            Text(version).font(.callout).foregroundStyle(.secondary)
                        }
                        accessory("chevron.right")
                    }
                }
                .buttonStyle(PanelButtonStyle(isRow: true))
                .accessibilityIdentifier("about")
            }
        }
    }

    private var loginRow: some View {
        SettingRow(symbol: "power", title: L10n.text("panel.login")) {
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

    private func navigation(symbol: String, title: String, accessory symbolName: String = "chevron.right",
                            id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingRow(symbol: symbol, title: title) { accessory(symbolName) }
        }
        .buttonStyle(PanelButtonStyle(isRow: true))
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
