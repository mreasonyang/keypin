import AppKit
import SwiftUI

enum PanelPage: Equatable {
    case main
    case settings
    case about

    var parent: PanelPage? {
        switch self {
        case .main: nil
        case .settings: .main
        case .about: .settings
        }
    }
}

/// Both presentations use the same actions. Keep navigation and the primary
/// controls outside overflow so even long diagnostics cannot hide them.
struct Panel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: UpdateViewModel
    let inWindow: Bool
    let maximumHeight: CGFloat
    let dismiss: () -> Void
    @State private var page: PanelPage
    @State private var search = SourceSearch()
    @State private var setupSearch = SourceSearch()
    @State private var screenHeight: CGFloat?
    @State private var noticeHeight: CGFloat = 0
    // Both ViewThatFits candidates must preserve disclosure state when
    // expanding a section makes the panel start or stop scrolling.
    @State private var expandedNotices: Set<PanelNotice.Kind> = []
    @State private var showsHelp = false

    init(model: AppModel, updates: UpdateViewModel? = nil, inWindow: Bool = false,
         page: PanelPage = .main, maximumHeight: CGFloat = 580, initialQuery: String = "", initiallyExpanded: Bool = false,
         dismiss: @escaping () -> Void = { NSApp.keyWindow?.performClose(nil) }) {
        self.model = model
        self.updates = updates ?? UpdateViewModel(info: AppBuildInfo(bundle: L10n.appBundle), isPreview: true)
        self.inWindow = inWindow
        self.maximumHeight = maximumHeight
        self.dismiss = dismiss
        _page = State(initialValue: page)
        _search = State(initialValue: SourceSearch(query: initialQuery))
        _setupSearch = State(initialValue: SourceSearch(query: initialQuery))
        if initiallyExpanded {
            _expandedNotices = State(initialValue: Set(model.notices.map(\.id)))
            _showsHelp = State(initialValue: true)
        }
    }

    private var width: CGFloat { inWindow ? PanelMetrics.windowWidth : PanelMetrics.popoverWidth }
    private var heightLimit: CGFloat { min(maximumHeight, screenHeight ?? maximumHeight) }
    private var showsMain: Bool { !model.showsOnboarding && page == .main }
    private var modeHeight: CGFloat { showsMain ? 62 : 0 }
    private var footerHeight: CGFloat {
        if model.showsOnboarding { return PanelMetrics.setupFooterHeight }
        return showsMain ? PanelMetrics.footerHeight : 0
    }
    private var available: CGFloat { max(1, heightLimit - PanelMetrics.titleHeight - modeHeight - footerHeight) }
    private var pickerHeight: CGFloat {
        // Leave room for search and padding. Shrink the list first, so a
        // short display does not normally need two nested scrolling regions.
        min(PanelMetrics.viewport, max(100, available - 56 - noticeHeight))
    }
    private var scrollIdentity: String { "\(page)-\(model.showsOnboarding)-\(model.setupStep)" }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            if showsMain {
                KeepingControl(model: model)
                    .frame(height: modeHeight)
                    .padding(.horizontal, PanelMetrics.padding)
            }
            fittedContent
            if model.showsOnboarding {
                SetupActions(model: model, search: $setupSearch) {
                    page = .main
                    search = SourceSearch()
                }
                .frame(height: footerHeight)
            } else if showsMain {
                footer.frame(height: footerHeight)
            }
        }
        .frame(width: width)
        .frame(maxHeight: heightLimit)
        .fixedSize(horizontal: false, vertical: true)
        .background { PanelBackground(inWindow: inWindow) }
        .ignoresSafeArea(.container, edges: .top)
        .background { shortcuts }
        .background {
            PanelScreenHeight { height in
                if screenHeight != height { screenHeight = height }
            }
        }
        .onChange(of: model.showsOnboarding) { _ in setupSearch = SourceSearch() }
        .onChange(of: model.notices) { _ in expandedNotices.removeAll() }
        .onPreferenceChange(NoticeHeight.self) { noticeHeight = $0 }
    }

    @ViewBuilder private var fittedContent: some View {
        // A populated, notice-free picker has a bounded viewport. The only
        // possible extra space is the search bar and padding (56 points).
        // Do not build an outer scrolling copy of the same native editor.
        if showsMain && !model.sources.isEmpty && visibleNotices.isEmpty && available >= 156 {
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                if page == .settings && !model.showsOnboarding {
                    ScrollViewReader { proxy in
                        overflow.task(id: model.logFolder) {
                            // The explanatory label is added below the action
                            // after the directory request completes. Reveal
                            // both on a short screen, after the new layout.
                            guard model.logFolder == .failed else { return }
                            await Task.yield()
                            guard !Task.isCancelled, model.logFolder == .failed else { return }
                            proxy.scrollTo(PreferencesView.logErrorID, anchor: .center)
                        }
                    }
                } else {
                    overflow
                }
            }
            .frame(maxHeight: available)
            // Keep the adjacent fixed controls inside the hosting bounds.
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var overflow: some View {
        PanelScroll(height: available) { content }
            .scrollIndicators(.visible)
            .accessibilityIdentifier("panel-overflow")
            .id(scrollIdentity)
    }

    @ViewBuilder private var shortcuts: some View {
        HiddenShortcut(key: "q") { NSApp.terminate(nil) }
        HiddenShortcut(key: "w", action: dismiss)
        // onExitCommand alone doesn't receive Escape when an accessory
        // window has no focused control. The picker handles its own editor.
        if model.showsOnboarding ? model.setupStep == 1 : page != .main {
            HiddenShortcut(key: .escape, modifiers: [], action: escape)
        }
        if !model.showsOnboarding {
            HiddenShortcut(key: ",", action: showSettings)
        }
        if showsMain {
            HiddenShortcut(key: "p", modifiers: [.command, .shift]) { model.setKeeping(!model.enabled) }
        }
    }

    private func showSettings() {
        model.refreshLogin()
        page = .settings
    }

    private func goBack() {
        if let parent = page.parent { page = parent }
    }

    private func escape() {
        if model.showsOnboarding {
            if model.setupStep == 1 { model.setupStep = 0 }
            else if !setupSearch.cancel() {
                if model.isInitialSetup { dismiss() }
                else { model.skipSetup() }
            }
        } else if page != .main {
            goBack()
        } else if !search.cancel() {
            dismiss()
        }
    }

    private var title: String {
        if model.showsOnboarding || showsMain { return L10n.text("app.name") }
        return L10n.text(page == .settings ? "ui.preferences" : "about.title")
    }

    private var titleBar: some View {
        ZStack {
            Text(title).font(.system(size: 14, weight: .bold, design: .rounded))
                .lineLimit(1).accessibilityAddTraits(.isHeader)
            HStack(spacing: 4) {
                // Leave room for the traffic lights and macOS screen-sharing indicator.
                if inWindow { Color.clear.frame(width: 68, height: 1) }
                if model.showsOnboarding ? model.setupStep == 1 : page != .main {
                    ToolbarButton(symbol: "chevron.left", title: L10n.text("ui.back"),
                                  id: model.showsOnboarding ? "setup-back" : "back", shortcutHint: "⌘←",
                                  action: escape)
                        .keyboardShortcut(.leftArrow, modifiers: .command)
                }
                Spacer(minLength: 0)
                if model.showsOnboarding {
                    Button(L10n.text(model.isInitialSetup ? "setup.skip" : "setup.cancel")) { model.skipSetup() }
                        .buttonStyle(PanelButtonStyle())
                        .disabled(model.loginBusy)
                        .accessibilityIdentifier("setup-skip")
                } else if showsMain {
                    if (1...PanelMetrics.visibleRows).contains(model.sources.count) {
                        let searching = search.showsField(sourceCount: model.sources.count)
                        ToolbarButton(symbol: searching ? "xmark" : "magnifyingglass",
                                      title: L10n.text(searching ? "ui.close-search" : "ui.search"),
                                      id: "toggle-search", shortcutHint: searching ? nil : "⌘F") {
                            if searching { search = SourceSearch() } else { search.focus() }
                        }
                    }
                    if let version = updates.pendingUpdateVersion {
                        ToolbarButton(symbol: "arrow.down.circle.fill", title: L10n.format("about.update.available", version),
                                      id: "review-available-update", action: updates.check)
                            .disabled(!updates.canCheckForUpdates)
                    }
                    ToolbarButton(symbol: "gearshape", title: L10n.text("ui.preferences"),
                                  id: "settings", shortcutHint: "⌘,", action: showSettings)
                }
            }
        }
        .frame(height: PanelMetrics.titleHeight)
        .padding(.horizontal, PanelMetrics.padding - 3)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.showsOnboarding {
                notices
                OnboardingView(model: model, search: $setupSearch, available: available, escape: escape)
            } else {
                switch page {
                case .main:
                    if !visibleNotices.isEmpty {
                        VStack(spacing: 8) { notices }
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: NoticeHeight.self, value: proxy.size.height + 10)
                                }
                            }
                    }
                    SourcePicker(model: model, search: $search, viewport: pickerHeight, escape: escape)
                case .settings:
                    notices
                    PreferencesView(model: model, updates: updates, showsHelp: $showsHelp) { page = .about }
                case .about:
                    AboutView(model: updates)
                }
            }
        }
        .padding(.horizontal, PanelMetrics.padding)
        .padding(.top, 8)
        .padding(.bottom, showsMain || model.showsOnboarding ? 0 : PanelMetrics.padding)
        .frame(width: width, alignment: .topLeading)
    }

    private var visibleNotices: [PanelNotice] {
        model.notices.filter { notice in
            if model.showsOnboarding { return notice.id == .save || notice.id == .configuration }
            // The fixed status already explains why KeyPin is waiting.
            return !(showsMain && notice.id == .secureInput && model.runtimeState == .secureInput)
        }
    }

    @ViewBuilder private var notices: some View {
        ForEach(visibleNotices) { notice in
            switch notice.id {
            case .configuration:
                NoticeView(notice: notice, expanded: $expandedNotices,
                           actionTitle: L10n.text("ui.retry"), action: model.refresh, revealFile: {
                               guard !model.isPreview else { return }
                               NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.file])
                           })
            case .input where model.canRetrySwitch:
                NoticeView(notice: notice, expanded: $expandedNotices, actionTitle: L10n.text("ui.retry"), action: model.retry)
            case .input where model.targetMissing:
                NoticeView(notice: notice, expanded: $expandedNotices,
                           actionTitle: L10n.text("setup.refresh"), action: model.refreshSourceArtwork)
            case .login where showsMain:
                NoticeView(notice: notice, expanded: $expandedNotices, actionTitle: L10n.text("ui.preferences"), action: showSettings)
            default:
                NoticeView(notice: notice, expanded: $expandedNotices)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Button { openKeyboardSettings(isPreview: model.isPreview) } label: {
                Label(L10n.text("ui.keyboard-settings"), systemImage: "keyboard")
            }
            .accessibilityIdentifier("keyboard-settings")
            Spacer(minLength: 4)
            Button { NSApp.terminate(nil) } label: {
                HStack(spacing: 7) {
                    Text(L10n.text("panel.quit"))
                    ShortcutKey(text: "⌘Q").accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("quit")
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.horizontal, PanelMetrics.padding - 2)
    }
}

private struct NoticeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The switch always describes the saved intent. Security, conflicts and
/// temporary failures describe what is actually happening in the two labels.
struct KeepingControl: View {
    @ObservedObject var model: AppModel
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    private var detail: String {
        if model.configError { return L10n.text("state.paused") }
        switch model.runtimeState {
        case .paused:
            if let choice = model.resumeChoice {
                return L10n.format(model.pinnedID == nil ? "ui.pin-current" : "ui.resume-source", model.sourceLabel(choice))
            }
            return L10n.text(model.targetMissing ? "warn.missing-short" : "ui.follow-system")
        case .secureInput: return L10n.text("ui.secure-resume")
        case .keeping:
            if let name = model.pinnedName { return L10n.format("ui.active-source", name) }
            return L10n.text("ui.keep-caption")
        case .switching, .waiting:
            return L10n.format(model.runtimeState == .switching ? "ui.switching-to" : "ui.waiting-for",
                               model.pinnedName ?? model.menuSourceName)
        default: return L10n.text(model.statusKey)
        }
    }

    var body: some View {
        let state = model.runtimeState
        let tone = PinTone(state)
        let caption = detail
        let hint = L10n.text(model.enabled ? "ui.pause" : "ui.resume")
        HStack(spacing: 12) {
            // As in Settings, the label accepts a click while the switch
            // owns its drag, keyboard and VoiceOver actions.
            HStack(spacing: 12) {
                PinKey(state: state)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("ui.keep")).font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .accessibilityHidden(true)
                    Text(caption).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(contrast == .increased ? Color.primary : tone.palette(scheme).ink)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pin-status")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { model.setKeeping(!model.enabled) }
            .accessibilityElement(children: .contain)
            .help(model.canToggleKeeping ? caption + "\n" + hint + "  ⇧⌘P" : caption)
            Toggle(L10n.text("ui.keep"), isOn: Binding(get: { model.enabled }, set: model.setKeeping))
                .toggleStyle(.switch).labelsHidden().controlSize(.regular).fixedSize()
                .disabled(!model.canToggleKeeping)
                .help(model.canToggleKeeping ? hint + "  ⇧⌘P" : caption)
                .accessibilityLabel(L10n.text("ui.keep"))
                .accessibilityHint(model.canToggleKeeping ? hint : caption)
                .accessibilityIdentifier("keeping-enabled")
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .onHover { hovered = $0 }
        .background { KeyboardDeck(tone: tone, hovered: hovered && model.canToggleKeeping) }
    }
}
