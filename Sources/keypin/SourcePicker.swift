import AppKit
import SwiftUI

/// Keyboard navigation previews a choice. Only a click or Return commits it.
/// Each presentation owns its query, independently of the shared setup draft.
struct SourceSearch: Equatable {
    var query = ""
    var cursorID: String?
    var requested = false
    var focusRequest = 0

    var isFiltering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func results(in sources: [InputChoice]) -> [InputChoice] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return sources }
        return sources.filter { source in
            let text = source.name + " " + source.id
            return terms.allSatisfy { term in
                text.range(of: String(term), options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                           locale: .current) != nil
            }
        }
    }

    func highlighted(in results: [InputChoice]) -> String? {
        if let cursorID, results.contains(where: { $0.id == cursorID }) { return cursorID }
        return isFiltering ? results.first?.id : nil
    }

    func setupChoice(in sources: [InputChoice], draftID: String?, currentID: String) -> InputChoice? {
        let matches = results(in: sources)
        let id = highlighted(in: matches) ?? draftID ?? currentID
        return matches.first { !$0.id.isEmpty && $0.id == id }
    }

    mutating func move(by step: Int, in results: [InputChoice], from selection: String?) {
        guard let first = results.first, let last = results.last else { cursorID = nil; return }
        let start = highlighted(in: results) ?? selection
        if let index = results.firstIndex(where: { $0.id == start }) {
            cursorID = results[min(max(0, index + step), results.count - 1)].id
        } else {
            cursorID = step < 0 ? last.id : first.id
        }
    }

    mutating func focus(reveal: Bool = true) {
        requested = reveal
        focusRequest += 1
    }

    mutating func updateQuery(_ text: String) {
        query = text
        cursorID = nil
    }

    /// The first Escape dismisses a filter or keyboard highlight. A second
    /// Escape can navigate back or dismiss the presentation.
    mutating func cancel() -> Bool {
        if !query.isEmpty { updateQuery(""); return true }
        guard requested || cursorID != nil else { return false }
        self = SourceSearch()
        return true
    }
}

struct SourcePicker: View {
    @ObservedObject var model: AppModel
    @Binding var search: SourceSearch
    var isSetup = false
    var viewport: CGFloat = PanelMetrics.viewport
    let escape: () -> Void
    @State private var editing = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var selectedID: String? {
        isSetup ? model.setupSourceID : (model.enabled ? model.pinnedID : nil)
    }

    var body: some View {
        let results = search.results(in: model.sources)
        let cursor = search.highlighted(in: results)
        let showsSearch = model.sources.count > PanelMetrics.visibleRows || search.requested || !search.query.isEmpty
        VStack(spacing: 8) {
            if showsSearch {
                SourceSearchField(search: $search, identifier: isSetup ? "setup-search" : "source-search",
                                  move: move, submit: submit, escape: escape,
                                  editingChanged: { editing = $0 })
                    .accessibilityLabel(L10n.text("ui.search"))
                    .accessibilityIdentifier(isSetup ? "setup-search" : "source-search")
                    .frame(height: 30)
                    .onDisappear { editing = false }
            }
            SourceList(sources: results, totalCount: model.sources.count, selectedID: selectedID,
                       currentID: model.currentID, cursorID: cursor, isSetup: isSetup, viewport: viewport,
                       duplicateNames: model.duplicateSourceNames, sourceIcon: model.sourceIcon(for:),
                       clear: {
                           search.updateQuery("")
                           focusSearch()
                       }, onSelect: select)
                .disabled(model.configError)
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

    private func focusSearch() {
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

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.controlSize = .large
        field.bezelStyle = .roundedBezel
        field.sendsSearchStringImmediately = true
        field.maximumRecents = 0
        field.setAccessibilityIdentifier(identifier)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.owner = self
        field.placeholderString = L10n.text("ui.search")
        field.setAccessibilityLabel(L10n.text("ui.search"))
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
            owner.search.updateQuery(field.stringValue)
        }

        func searchFieldDidEndSearching(_ sender: NSSearchField) {
            if sender.stringValue.isEmpty { owner.search.updateQuery("") }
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
    var duplicateNames: Set<String> = []
    var sourceIcon: (String) -> NSImage = { _ in MenuBarIcon.image }
    var clear: () -> Void = {}
    let onSelect: (String) -> Void

    /// The height belongs to the unfiltered catalog, including zero-result searches.
    private var fullHeight: CGFloat {
        CGFloat(totalCount) * (PanelMetrics.rowHeight + PanelMetrics.rowSpacing) - PanelMetrics.rowSpacing
    }
    private var listHeight: CGFloat { min(fullHeight, viewport) }

    var body: some View {
        Group {
            if totalCount == 0 {
                VStack(spacing: 6) {
                    Image(systemName: "keyboard").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(L10n.text("panel.empty")).font(.headline)
                    Text(L10n.text("ui.add-source")).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
            } else if sources.isEmpty {
                let layout = listHeight >= 72 ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if listHeight >= 110 {
                        Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(L10n.text("ui.no-results")).font(.headline)
                    Button(L10n.text("ui.clear"), action: clear)
                        .buttonStyle(.link)
                        .accessibilityIdentifier("clear-no-results")
                }
                .frame(maxWidth: .infinity).frame(height: listHeight)
            } else if fullHeight > viewport {
                ScrollViewReader { proxy in
                    ScrollView { rows }
                        .frame(height: listHeight)
                        // SwiftUI attaches a newly hosted lazy scroll view after
                        // onAppear. Wait for layout before locating a distant pin.
                        .task {
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            reveal(using: proxy, initial: true)
                        }
                        .onChange(of: cursorID) { _ in reveal(using: proxy) }
                        .onChange(of: selectedID) { _ in reveal(using: proxy) }
                        .onChange(of: sources) { _ in reveal(using: proxy) }
                }
            } else {
                rows.frame(height: listHeight, alignment: .top)
            }
        }
        .padding(4)
        .groupSurface()
    }

    private func reveal(using proxy: ScrollViewProxy, initial: Bool = false) {
        let id = cursorID ?? selectedID ?? currentID
        if sources.contains(where: { $0.id == id }) { proxy.scrollTo(id, anchor: initial ? .center : nil) }
        else if let first = sources.first { proxy.scrollTo(first.id, anchor: .top) }
    }

    private var rows: some View {
        LazyVStack(spacing: PanelMetrics.rowSpacing) {
            ForEach(sources) { source in
                SourceRow(source: source, icon: sourceIcon(source.id), selected: source.id == selectedID,
                          current: source.id == currentID, highlighted: source.id == cursorID,
                          showsID: duplicateNames.contains(source.name), isSetup: isSetup) { onSelect(source.id) }
                    .id(source.id)
            }
        }
    }
}

private struct SourceRow: View {
    let source: InputChoice
    let icon: NSImage
    let selected: Bool
    let current: Bool
    let highlighted: Bool
    let showsID: Bool
    let isSetup: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                SourceArtwork(image: icon, name: source.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.name)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if showsID {
                        Text(source.id).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if current {
                    Text(L10n.text("ui.current-badge"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                Image(systemName: selected ? "checkmark" : (highlighted ? "return" : "pin"))
                    .font(.system(size: 12, weight: selected ? .bold : .medium))
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 15)
                    .opacity(selected || highlighted || (enabled && hovered && !isSetup) ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: PanelMetrics.rowHeight)
            .background {
                if selected { shape.fill(Color.accentColor.opacity(contrast == .increased ? 0.23 : 0.12)) }
            }
            .overlay {
                if highlighted {
                    shape.strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PanelButtonStyle(isRow: true))
        .onHover { hovered = $0 }
        .help([source.name, source.id, isSetup ? nil : L10n.text("ui.choose-hint")].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel(showsID ? source.name + ", " + source.id : source.name)
        .accessibilityValue([selected ? L10n.text("ui.target") : nil, current ? L10n.text("ui.current-badge") : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(isSetup ? "" : L10n.text("ui.choose-hint"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("source-" + source.id)
    }
}
