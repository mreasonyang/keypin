import AppKit
import SwiftUI

struct PreferencesView: View {
    static let logErrorID = "diagnostic-folder-error"

    @ObservedObject var model: AppModel
    @ObservedObject var updates: UpdateViewModel
    @Binding var showsHelp: Bool
    let showAbout: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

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
                        shortcut("ui.shortcut-clear", keys: ["esc"])
                        Text(L10n.text("ui.how-body")).secondaryLabel().padding(.top, 3)
                    }
                    .padding(.leading, PanelMetrics.settingInset)
                    .padding(.trailing, 10).padding(.bottom, 10)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("shortcut-list")
                }
            }

            SettingsGroup(title: L10n.text("ui.diagnostics")) {
                SettingSwitch(icon: .privacy, title: L10n.text("panel.diagnostic-metadata"), id: "diagnostic-metadata",
                              caption: L10n.text("panel.diagnostic-metadata-help"),
                              isOn: Binding(get: { model.diagnosticMetadataEnabled },
                                            set: model.setDiagnosticMetadataEnabled))
                InsetDivider()
                navigation(icon: .logs, title: L10n.text("ui.diagnostic-logs"),
                           caption: L10n.text("ui.logs-retention"),
                           accessory: model.logFolder == .failed ? "arrow.clockwise" : "arrow.up.forward", id: "diagnostic-logs",
                           busy: model.logFolder == .opening, action: model.openDiagnosticLogs)
                    .help(L10n.text(model.logFolder == .failed ? "ui.retry" : "ui.diagnostic-logs-help"))
                    .accessibilityHint(L10n.text(model.logFolder == .failed ? "ui.retry" : "ui.diagnostic-logs-help"))
                if model.logFolder == .failed {
                    let paint = PinTone.attention.palette(scheme)
                    Label(L10n.text("warn.diagnostic-logs"), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(contrast == .increased ? Color.primary : paint.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(paint.start))
                        .padding(.horizontal, 5).padding(.bottom, 5)
                        .accessibilityIdentifier(Self.logErrorID)
                        .id(Self.logErrorID)
                }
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

    @ViewBuilder private var loginRow: some View {
        if model.loginBusy {
            SettingRow(icon: .login, title: L10n.text("panel.login")) {
                ProgressView().controlSize(.small).frame(width: 32)
                    .accessibilityLabel(L10n.text("state.updating"))
                    .accessibilityIdentifier("login-progress")
            }
        } else {
            SettingSwitch(icon: .login, title: L10n.text("panel.login"), id: "login-enabled",
                          isOn: Binding(get: { model.loginEnabled }, set: model.setLogin))
                .accessibilityHint(L10n.text("panel.login.caption"))
                .help(L10n.text("panel.login.caption"))
        }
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

    private func navigation(icon: SettingIcon, title: String, caption: String? = nil,
                            accessory symbolName: String = "chevron.right",
                            id: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingRow(icon: icon, title: title, caption: caption) {
                if busy { ProgressView().controlSize(.small) }
                else { accessory(symbolName) }
            }
        }
        .buttonStyle(PanelButtonStyle(.row))
        .disabled(busy)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}
