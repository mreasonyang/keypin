import SwiftUI

/// The draft lives in AppModel so the menu-bar panel and window cannot
/// accidentally save different settings. Filtering is local to each view.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @Binding var search: SourceSearch
    let available: CGFloat
    let escape: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.setupStep == 0 {
                HStack(spacing: 12) {
                    PinKey(size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("setup.choose-title"))
                            .font(.system(size: 18, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.text("setup.choose-body"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                choice
            } else {
                confirmation
            }
        }
    }

    private var choice: some View {
        VStack(alignment: .leading, spacing: 6) {
            SourcePicker(model: model, search: $search, isSetup: true,
                         viewport: min(PanelMetrics.viewport, max(100, available - 178)), escape: escape)
            HStack {
                Button { openKeyboardSettings(isPreview: model.isPreview) } label: {
                    Label(L10n.text("ui.keyboard-settings"), systemImage: "keyboard")
                }
                .accessibilityIdentifier("setup-keyboard-settings")
                Spacer(minLength: 2)
                Button(action: model.refreshSourceArtwork) {
                    Label(L10n.text("setup.refresh"), systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("setup-refresh")
            }
            .buttonStyle(PanelButtonStyle())
            .padding(.horizontal, -2)
        }
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if let id = model.setupSourceID, let name = model.setupSourceName {
                    SourceArtwork(image: model.sourceIcon(for: id), name: name, size: 36)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title).foregroundStyle(.orange)
                        .frame(width: 36).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("ui.target")).font(.callout).foregroundStyle(.secondary)
                    Text(model.setupSourceName ?? L10n.text("setup.source-gone"))
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(model.setupSourceName ?? L10n.text("setup.source-gone"))
                        .accessibilityIdentifier("setup-target")
                    if let id = model.setupSourceID, let name = model.setupSourceName,
                       model.duplicateSourceNames.contains(name) {
                        Text(id).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(id)
                    }
                }
            }
            .padding(.horizontal, 6)
            SettingsGroup {
                SettingRow(symbol: "pin", title: L10n.text("setup.keep"),
                           caption: L10n.text(model.setupKeepEnabled ? "setup.keep-caption" : "setup.save-caption")) {
                    Toggle(L10n.text("setup.keep"), isOn: $model.setupKeepEnabled)
                        .panelSwitch()
                        .accessibilityIdentifier("setup-keep")
                }
                InsetDivider()
                SettingRow(symbol: "power", title: L10n.text("panel.login"), caption: L10n.text("panel.login.caption")) {
                    Toggle(L10n.text("panel.login"), isOn: Binding(
                        get: { model.setupLoginRequested ?? model.loginEnabled },
                        set: { model.setupLoginRequested = $0 }))
                        .panelSwitch()
                        .accessibilityIdentifier("setup-login")
                }
            }
            .disabled(model.loginBusy || model.configError)
            Label {
                Text(L10n.text("setup.menu-body")).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "menubar.rectangle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
    }
}

/// Keep the confirmation action visible on short screens. Using the current
/// source is explicit and still goes through confirmation before any writes.
struct SetupActions: View {
    @ObservedObject var model: AppModel
    @Binding var search: SourceSearch
    let completed: () -> Void

    private var choice: InputChoice? {
        search.setupChoice(in: model.sources, draftID: model.setupSourceID, currentID: model.currentID)
    }

    private var actionLabel: String {
        if model.setupStep == 1 { return L10n.text(model.setupKeepEnabled ? "setup.finish" : "setup.save") }
        let useCurrent = model.setupSourceID == nil && !search.isFiltering && search.cursorID == nil && choice != nil
        return L10n.text(useCurrent ? "setup.use-current" : "setup.next")
    }

    private var canProceed: Bool {
        if model.setupStep == 1 { return model.canFinishSetup }
        return choice != nil && !model.configError && !model.loginBusy
    }

    // The default button's key equivalent can fire before the next render.
    // Resolve the highlighted row from the live binding at the time of Return.
    func advance() {
        if model.setupStep == 0 {
            if let choice { model.confirmSetupChoice(choice.id) }
        } else {
            model.finishSetup()
            if !model.showsOnboarding { completed() }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if model.setupStep == 1 {
                Button { model.setupStep = 0 } label: {
                    Label(L10n.text("ui.back"), systemImage: "chevron.left")
                }
                .buttonStyle(PanelButtonStyle())
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .accessibilityIdentifier("setup-back")
            }
            Text(L10n.format("setup.progress", model.setupStep + 1))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("setup-progress")
            Spacer(minLength: 2)
            Button(action: advance) {
                Text(actionLabel).fontWeight(.semibold).padding(.horizontal, 5).frame(minHeight: 18)
            }
            .modifier(PanelActionStyle(prominent: true))
            .controlSize(.large)
            .fixedSize()
            .disabled(!canProceed)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("setup-next")
        }
        .padding(.horizontal, PanelMetrics.padding + 3)
    }
}
