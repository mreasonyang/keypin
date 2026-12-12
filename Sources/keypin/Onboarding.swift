import SwiftUI

/// The draft lives in AppModel so the menu-bar panel and window cannot
/// accidentally save different settings. Filtering is local to each view.
struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @Binding var search: SourceSearch
    let available: CGFloat
    let escape: () -> Void

    // In the short panel, keep enough room to compare several search results
    // without having to scroll the introduction out of the way first.
    private var compact: Bool { available < 390 || model.sources.count > PanelMetrics.visibleRows }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.setupStep == 0 {
                introduction
                choice
            } else {
                confirmation
            }
        }
    }

    @ViewBuilder private var introduction: some View {
        if compact {
            HStack(spacing: 12) {
                PinKey(size: 42)
                introductionText
            }
            .padding(.horizontal, 4)
        } else {
            VStack(spacing: 12) {
                HStack(alignment: .bottom, spacing: -3) {
                    LetterKey(letter: "A", size: 37).rotationEffect(.degrees(-12))
                    PinKey(size: 53).zIndex(1)
                    LetterKey(letter: "文", size: 37).rotationEffect(.degrees(12))
                }
                .padding(.bottom, 3)
                introductionText
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private var introductionText: some View {
        VStack(alignment: compact ? .leading : .center, spacing: 5) {
            Text(L10n.text("setup.choose-title"))
                .font(.system(size: compact ? 17 : 20, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text(L10n.text("setup.choose-body")).secondaryLabel()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var choice: some View {
        VStack(alignment: .leading, spacing: 6) {
            SourcePicker(model: model, search: $search, isSetup: true,
                         viewport: min(PanelMetrics.viewport, max(100, available - (compact ? 175 : 250))), escape: escape)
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
                    SourceArtwork(image: model.sourceIcon(for: id), name: name, size: 38)
                        .environment(\.colorScheme, .dark)
                } else {
                    PinKey(state: .missingSource, size: 38)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("ui.target")).font(.callout).foregroundStyle(PanelInk.onDeck)
                    Text(model.setupSourceName ?? L10n.text("setup.source-gone"))
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(model.setupSourceName ?? L10n.text("setup.source-gone"))
                        .accessibilityIdentifier("setup-target")
                    if let id = model.setupSourceID, let name = model.setupSourceName,
                       model.duplicateSourceNames.contains(name) {
                        Text(id).font(.callout).foregroundStyle(PanelInk.onDeck)
                            .lineLimit(1).truncationMode(.middle).help(id)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .background { KeyboardDeck() }
            SettingsGroup {
                SettingRow(icon: .pin, title: L10n.text("setup.keep"),
                           caption: L10n.text(model.setupKeepEnabled ? "setup.keep-caption" : "setup.save-caption")) {
                    Toggle(L10n.text("setup.keep"), isOn: $model.setupKeepEnabled)
                        .panelSwitch()
                        .accessibilityIdentifier("setup-keep")
                }
                InsetDivider()
                SettingRow(icon: .login, title: L10n.text("panel.login"), caption: L10n.text("panel.login.caption")) {
                    Toggle(L10n.text("panel.login"), isOn: Binding(
                        get: { model.setupLoginRequested ?? model.loginEnabled },
                        set: { model.setupLoginRequested = $0 }))
                        .panelSwitch()
                        .accessibilityIdentifier("setup-login")
                }
            }
            .disabled(!model.canFinishSetup)
            Label {
                Text(L10n.text("setup.menu-body")).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "menubar.rectangle")
            }
            .secondaryLabel()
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
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach(0..<2) { step in
                        Capsule()
                            .fill(step <= model.setupStep ? PanelInk.gold : Color.primary.opacity(0.15))
                            .frame(width: 23, height: 4)
                    }
                }
                .accessibilityHidden(true)
                Text(L10n.format("setup.progress", model.setupStep + 1))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("setup-progress")
            }
            Spacer(minLength: 2)
            Button(action: advance) {
                HStack(spacing: 7) {
                    Text(actionLabel).fontWeight(.semibold)
                    Image(systemName: model.setupStep == 0 ? "arrow.right" : "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .accessibilityHidden(true)
                }
            }
            .modifier(PanelActionStyle(prominent: true))
            .controlSize(.large)
            .fixedSize()
            .disabled(!canProceed)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(actionLabel)
            .accessibilityIdentifier("setup-next")
        }
        .padding(.horizontal, PanelMetrics.padding + 3)
    }
}
