import AppKit
import SwiftUI

struct SourcePicker: View {
    @ObservedObject var model: AppModel
    @Binding var search: SourceSearch
    var isSetup = false
    var viewport: CGFloat = PanelMetrics.viewport
    let escape: () -> Void
    @State private var editing = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelContrast) private var contrast

    private var selectedID: String? {
        isSetup ? model.setupSourceID : (model.enabled ? model.pinnedID : nil)
    }

    var body: some View {
        let results = search.results(in: model.sources)
        let cursor = search.highlighted(in: results)
        VStack(spacing: 8) {
            if search.showsField(sourceCount: model.sources.count) {
                searchBar
            }
            SourceList(sources: results, totalCount: model.sources.count, selectedID: selectedID,
                       currentID: model.currentID, cursorID: cursor, isSetup: isSetup, viewport: viewport,
                       terms: search.terms, canSelect: !model.configError,
                       duplicateNames: model.duplicateSourceNames, sourceIcon: model.sourceIcon(for:),
                       refresh: isSetup ? nil : model.refreshSourceArtwork,
                       clear: {
                           search.updateQuery("")
                           focusSearch()
                       }, onSelect: select)
        }
        .background {
            HiddenShortcut(key: "f", action: focusSearch)
            // An active native search field handles its own editing commands,
            // including IME composition, before they reach list navigation.
            if !editing {
                HiddenShortcut(key: .escape, modifiers: [], action: escape)
                HiddenShortcut(key: .upArrow, modifiers: []) { move(-1) }
                HiddenShortcut(key: .downArrow, modifiers: []) { move(1) }
                if !isSetup { HiddenShortcut(key: .return, modifiers: [], action: submit) }
            }
        }
        .onChange(of: model.sources) { sources in
            if !sources.contains(where: { $0.id == search.cursorID }) { search.cursorID = nil }
        }
    }

    private var searchBar: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let identifier = isSetup ? "setup-search" : "source-search"
        return HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(PanelInk.secondary(scheme, contrast))
                .frame(width: 19)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            SourceSearchField(search: $search, identifier: identifier, move: move, submit: submit,
                              escape: escape, editingChanged: { editing = $0 })
                .accessibilityLabel(L10n.text("ui.search"))
                .accessibilityIdentifier(identifier)
                .frame(height: 22)
            if search.query.isEmpty && !editing {
                ShortcutKey(text: "⌘F").accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background {
            shape.fill(scheme == .dark ? Color.rgb(0x24272C) : .white)
                .onTapGesture(perform: focusSearch)
        }
        .overlay {
            shape.strokeBorder(editing ? Color(nsColor: .keyboardFocusIndicatorColor)
                : Color.primary.opacity(contrast == .increased ? 0.6 : 0.15), lineWidth: editing ? 2 : 1)
                .allowsHitTesting(false)
        }
        .onDisappear { editing = false }
    }

    private func focusSearch() {
        guard !model.sources.isEmpty else { return }
        search.focus(reveal: model.sources.count <= PanelMetrics.visibleRows)
    }

    private func move(_ step: Int) {
        guard !model.configError else { return }
        let results = search.results(in: model.sources)
        let previous = search.cursorID
        search.move(by: step, in: results, from: selectedID ?? model.currentID)
        // Keyboard browsing keeps focus in the editor. Announce the result
        // without moving VoiceOver focus away from the user's query.
        guard voiceOver, previous != search.cursorID,
              let choice = results.first(where: { $0.id == search.cursorID }) else { return }
        let label = [model.sourceLabel(choice), choice.id == selectedID ? L10n.text("ui.target") : nil,
                     choice.id == model.currentID ? L10n.text("ui.current-badge") : nil]
            .compactMap { $0 }.joined(separator: ", ")
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func select(_ id: String) {
        guard !model.configError else { return }
        if isSetup {
            model.setupSourceID = id
            search.cursorID = id
        } else if model.choose(id) {
            search = SourceSearch()
        }
    }

    private func submit() {
        if isSetup {
            if let choice = search.setupChoice(in: model.sources, draftID: model.setupSourceID, currentID: model.currentID) {
                model.confirmSetupChoice(choice.id)
            }
        } else if let cursor = search.highlighted(in: search.results(in: model.sources)) {
            select(cursor)
        }
    }
}

/// NSSearchField preserves the native editor, clear button, focus ring, undo,
/// and composition behavior on macOS 13 and later. Never observe global keys.
struct SourceSearchField: NSViewRepresentable {
    @Binding var search: SourceSearch
    let identifier: String
    let move: (Int) -> Void
    let submit: () -> Void
    let escape: () -> Void
    var editingChanged: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// AppKit sends textDidBeginEditing only after the first edit. Reflect
    /// focus as soon as the field editor is ready, including a bare ⌘F.
    private final class Field: NSSearchField {
        override func becomeFirstResponder() -> Bool {
            let focused = super.becomeFirstResponder()
            if focused {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let editor = self.currentEditor(),
                          self.window?.firstResponder === editor else { return }
                    (self.delegate as? Coordinator)?.owner.editingChanged(true)
                }
            }
            return focused
        }
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.delegate = context.coordinator
        field.controlSize = .large
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 13)
        // Borderless search cells draw their magnifier over the placeholder
        // on some systems. The bar owns the glyph, AppKit owns the clear button.
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        field.sendsSearchStringImmediately = true
        field.maximumRecents = 0
        field.setAccessibilityIdentifier(identifier)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.owner = self
        let label = L10n.text("ui.search")
        if field.placeholderAttributedString?.string != label {
            field.placeholderAttributedString = NSAttributedString(
                string: label, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
            field.setAccessibilityLabel(label)
        }
        if field.stringValue != search.query, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = search.query
        }
        if context.coordinator.lastFocusRequest != search.focusRequest {
            context.coordinator.lastFocusRequest = search.focusRequest
            guard search.focusRequest > 0 else { return }
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window, window.isKeyWindow else { return }
                window.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: SourceSearchField
        var lastFocusRequest = 0

        init(_ owner: SourceSearchField) { self.owner = owner }

        func controlTextDidBeginEditing(_ notification: Notification) { owner.editingChanged(true) }
        func controlTextDidEndEditing(_ notification: Notification) { owner.editingChanged(false) }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            owner.search.updateQuery(field.stringValue)
        }

        func searchFieldDidEndSearching(_ sender: NSSearchField) {
            if sender.stringValue.isEmpty, (sender.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                owner.search.updateQuery("")
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): owner.move(-1)
            case #selector(NSResponder.moveDown(_:)): owner.move(1)
            case #selector(NSResponder.insertNewline(_:)): owner.submit()
            case #selector(NSResponder.cancelOperation(_:)): owner.escape()
            default: return false
            }
            return true
        }
    }
}

struct SourceList: View {
    let sources: [InputChoice]
    let totalCount: Int
    let selectedID: String?
    let currentID: String
    var cursorID: String? = nil
    var isSetup = false
    var viewport: CGFloat = PanelMetrics.viewport
    var terms: [String] = []
    var canSelect = true
    var duplicateNames: Set<String> = []
    var sourceIcon: (String) -> NSImage = { _ in MenuBarIcon.image }
    var refresh: (() -> Void)? = nil
    var clear: () -> Void = {}
    let onSelect: (String) -> Void
    @Environment(\.colorScheme) private var scheme
    @Namespace private var listViewport
    @State private var visibleRows = 0..<0

    /// The height belongs to the unfiltered catalog, including zero-result searches.
    private func height(of count: Int) -> CGFloat {
        max(0, CGFloat(count) * (PanelMetrics.rowHeight + PanelMetrics.rowSpacing) - PanelMetrics.rowSpacing)
    }
    private var fullHeight: CGFloat { height(of: totalCount) }
    private var listHeight: CGFloat { min(fullHeight, viewport) }

    private struct ScrollTarget: Equatable {
        let id: String
        let results: [InputChoice]
        let height: CGFloat
    }

    /// Exclude partially clipped rows and the edge fades. Only publish a
    /// new range when a complete row enters or leaves the viewport.
    nonisolated static func visibleRows(content: CGRect, height: CGFloat) -> Range<Int> {
        let step = PanelMetrics.rowHeight + PanelMetrics.rowSpacing
        let top = content.minY < -1 ? PanelMetrics.listFade : 0
        let bottom = content.maxY > height + 1 ? height - PanelMetrics.listFade : height
        guard !content.isEmpty,
              let first = Int(exactly: ceil((top - content.minY) / step)),
              let end = Int(exactly: floor((bottom - content.minY + PanelMetrics.rowSpacing) / step)),
              end > max(0, first) else { return 0..<0 }
        return max(0, first)..<end
    }

    var body: some View {
        Group {
            if totalCount == 0 {
                VStack(spacing: 7) {
                    emptyKey("keyboard")
                    Text(L10n.text("panel.empty")).font(.headline)
                    Text(L10n.text("ui.add-source")).secondaryLabel()
                    if let refresh {
                        Button(action: refresh) {
                            Label(L10n.text("setup.refresh"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(PanelButtonStyle(.inline))
                        .accessibilityIdentifier("source-refresh")
                    }
                }
                .multilineTextAlignment(.center)
                .padding(14)
                .frame(maxWidth: .infinity)
            } else if sources.isEmpty {
                let layout = listHeight >= 72 ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if listHeight >= 110 {
                        emptyKey("magnifyingglass")
                    }
                    Text(L10n.text("ui.no-results")).font(.headline).multilineTextAlignment(.center)
                    Button(action: clear) {
                        Label(L10n.text("ui.clear"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(PanelButtonStyle(.inline))
                    .fixedSize()
                    .accessibilityIdentifier("clear-no-results")
                }
                .frame(maxWidth: .infinity).frame(height: listHeight)
            } else if sources.count == 1, let source = sources.first, listHeight >= 212 {
                // A single match can show its full identity, even with a long
                // label. Leave the bottom strip for the same clear action.
                row(source, featured: true)
                    .frame(height: listHeight - 44)
                    .padding(.bottom, 44)
            } else if height(of: sources.count) > viewport {
                ScrollViewReader { proxy in
                    let space = listViewport
                    let height = listHeight
                    PanelScroll(height: height, inGroup: true) {
                        rows.onGeometryChange(for: Range<Int>.self) { geometry in
                            Self.visibleRows(content: geometry.frame(in: .named(space)), height: height)
                        } action: { visibleRows = $0 }
                    }
                    .coordinateSpace(name: space)
                    // Allow the lazy stack to lay out new results first.
                    // Rapid key repeats supersede unfinished scroll requests.
                    .task(id: ScrollTarget(id: cursorID ?? selectedID ?? currentID,
                                           results: sources, height: height)) {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reveal(using: proxy)
                    }
                }
            } else {
                rows.frame(height: listHeight, alignment: .top)
            }
        }
        .overlay(alignment: .bottom) {
            // Use spare room after filtering without covering results or
            // changing the height under the pointer. Clearing stays available
            // even when a configuration error temporarily disables selection.
            if !sources.isEmpty, sources.count < totalCount, listHeight - height(of: sources.count) >= 40 {
                filterSummary
            }
        }
        .padding(4)
        .groupSurface()
    }

    private var filterSummary: some View {
        VStack(spacing: 5) {
            Divider()
            HStack {
                Text(L10n.format("ui.matches", sources.count, totalCount))
                    .monospacedDigit().secondaryLabel()
                    .accessibilityIdentifier("filter-count")
                Spacer(minLength: 4)
                Button(action: clear) {
                    HStack(spacing: 6) {
                        Text(L10n.text("ui.clear"))
                        ShortcutKey(text: "esc").accessibilityHidden(true)
                    }
                }
                .buttonStyle(PanelButtonStyle())
                .accessibilityIdentifier("clear-source-filter")
            }
        }
        .padding(.leading, 10).padding(.trailing, 3).padding(.bottom, 3)
    }

    private func emptyKey(_ symbol: String) -> some View {
        Keycap(finish: scheme == .dark ? .graphite : .ivory, size: 36) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
        }
    }

    private func reveal(using proxy: ScrollViewProxy) {
        let id = cursorID ?? selectedID ?? currentID
        if let index = sources.firstIndex(where: { $0.id == id }) {
            if !visibleRows.contains(index) { proxy.scrollTo(id, anchor: .center) }
        } else if let first = sources.first {
            proxy.scrollTo(first.id, anchor: .top)
        }
    }

    private var rows: some View {
        LazyVStack(spacing: PanelMetrics.rowSpacing) {
            ForEach(sources) { source in row(source) }
        }
    }

    private func row(_ source: InputChoice, featured: Bool = false) -> some View {
        SourceRow(source: source, icon: sourceIcon(source.id), selected: source.id == selectedID,
                  current: source.id == currentID, highlighted: source.id == cursorID,
                  terms: terms, duplicate: duplicateNames.contains(source.name),
                  featured: featured, isSetup: isSetup) { onSelect(source.id) }
            .disabled(!canSelect)
    }
}

private struct SourceRow: View {
    let source: InputChoice
    let icon: NSImage
    let selected: Bool
    let current: Bool
    let highlighted: Bool
    let terms: [String]
    let duplicate: Bool
    let featured: Bool
    let isSetup: Bool
    let action: () -> Void
    @Environment(\.panelContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    private var featuredTitle: String {
        if isSetup { return L10n.text(selected ? "ui.target" : "ui.select-source") }
        if current { return L10n.text(selected ? "ui.pinned" : "ui.pin-this") }
        return L10n.text("ui.switch-and-keep")
    }

    var body: some View {
        let match = SourceMatch(source, terms: terms, alwaysShowsID: duplicate || featured)
        let label = match.showsID ? source.name + ", " + source.id : source.name
        let currentText = current ? L10n.text("ui.current-badge") : nil
        let states = [selected ? L10n.text("ui.target") : nil, currentText]
        let hint = isSetup ? nil : (current ? featuredTitle : L10n.text("ui.choose-hint"))
        Button(action: action) {
            SourceRowLabel(source: source, icon: icon, selected: selected, highlighted: highlighted,
                           currentText: currentText, featuredTitle: featured ? featuredTitle : nil,
                           match: match, isSetup: isSetup, contrast: contrast, scheme: scheme, enabled: enabled)
                .equatable()
        }
        .buttonStyle(PanelButtonStyle(.row))
        .help([source.name, source.id, hint].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel(label)
        .accessibilityValue(states.compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(hint ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("source-" + source.id)
    }
}

/// Moving the cursor only changes the appearance of two rows. Keep button
/// actions live and compare the complete visual inputs before recreating
/// attributed text or keycaps for the other visible rows.
private struct SourceRowLabel: View, Equatable {
    let source: InputChoice
    let icon: NSImage
    let selected: Bool
    let highlighted: Bool
    let currentText: String?
    let featuredTitle: String?
    let match: SourceMatch
    let isSetup: Bool
    let contrast: ColorSchemeContrast
    let scheme: ColorScheme
    let enabled: Bool

    var body: some View {
        Group {
            if let featuredTitle { spotlight(featuredTitle) }
            else { compactRow }
        }
        .background { background }
        .overlay {
            if highlighted && enabled {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
    }

    private var compactRow: some View {
        HStack(spacing: 9) {
            SourceArtwork(image: icon, name: source.name)
            VStack(alignment: .leading, spacing: 1) {
                marked(source.name, match.name)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(match.showsID ? 1 : 2)
                    .truncationMode(.middle)
                if match.showsID {
                    identifier(match)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let currentText { currentBadge(currentText) }
            SourceIndicator(selected: selected, highlighted: highlighted && enabled, isSetup: isSetup)
        }
        .padding(.horizontal, 10)
        .frame(height: PanelMetrics.rowHeight)
    }

    private func spotlight(_ title: String) -> some View {
        VStack(spacing: 7) {
            SourceArtwork(image: icon, name: source.name, size: 46)
            VStack(spacing: 3) {
                marked(source.name, match.name)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2).truncationMode(.middle)
                identifier(match)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 6) {
                if let currentText { currentBadge(currentText) }
                if selected { SourceIndicator(selected: true, highlighted: false, isSetup: isSetup) }
                if enabled {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                    if !isSetup { ShortcutKey(text: "↩") }
                }
            }
            .padding(.top, 3)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func identifier(_ match: SourceMatch) -> some View {
        marked(source.id, match.identifier)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(PanelInk.secondary(scheme, contrast))
            .lineLimit(1).truncationMode(.middle)
    }

    private func marked(_ text: String, _ matches: [SourceMatch.Match]) -> Text {
        guard !matches.isEmpty else { return Text(text) }
        var value = AttributedString(text)
        let paint = PanelInk.match(scheme)
        for match in matches {
            guard let range = Range(match, in: value) else { continue }
            value[range].foregroundColor = contrast == .increased ? PanelInk.onGold : paint.ink
            value[range].backgroundColor = contrast == .increased ? PanelInk.gold : paint.background
        }
        return Text(value)
    }

    private func currentBadge(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(contrast == .increased ? Color.primary : (scheme == .dark ? .rgb(0xDCE1E9) : .rgb(0x454D59)))
            .padding(.horizontal, 7).frame(height: 19)
            .background(Capsule().fill(Color.primary.opacity(0.065)))
            .fixedSize()
            .accessibilityHidden(true)
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if selected {
            shape.fill(PanelInk.selection(scheme))
                .overlay(shape.strokeBorder(PanelInk.gold.opacity(contrast == .increased ? 1 : 0.32)))
        } else if highlighted && enabled {
            shape.fill(Color.accentColor.opacity(featuredTitle != nil ? 0.045 : 0.08))
        }
    }
}

private struct SourceIndicator: View {
    let selected: Bool
    let highlighted: Bool
    let isSetup: Bool
    @Environment(\.keyHovered) private var hovered
    @Environment(\.panelContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if selected {
                Image(systemName: isSetup ? "checkmark" : "pin.fill")
                    .font(.system(size: 11, weight: isSetup ? .bold : .medium))
                    .rotationEffect(.degrees(isSetup ? 0 : 30))
                    .foregroundStyle(PanelInk.onGold)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(PanelInk.gold))
            } else if highlighted || (hovered && !isSetup) {
                Image(systemName: highlighted ? "return" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PanelInk.secondary(scheme, contrast))
            } else {
                Color.clear
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}
