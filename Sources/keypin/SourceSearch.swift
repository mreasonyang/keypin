import Foundation

/// Keyboard navigation previews a choice. Only a click or Return commits it.
/// Each presentation owns its query, independently of the shared setup draft.
struct SourceSearch: Equatable {
    private(set) var query = ""
    private(set) var terms: [String] = []
    private var index: SourceIndex?
    var cursorID: String?
    var requested = false
    var focusRequest = 0

    init(query: String = "") {
        updateQuery(query)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.query == rhs.query && lhs.cursorID == rhs.cursorID &&
            lhs.requested == rhs.requested && lhs.focusRequest == rhs.focusRequest
    }

    var isFiltering: Bool { index != nil }

    func showsField(sourceCount: Int) -> Bool {
        sourceCount > 0 && (sourceCount > PanelMetrics.visibleRows || requested || !query.isEmpty)
    }

    func results(in sources: [InputChoice]) -> [InputChoice] {
        index?.results(terms, in: sources, locale: .current) ?? sources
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
        guard query != text else { return }
        query = text
        // Tokenize on edit only. A paste with repeated words must not
        // multiply the matching and highlight work on every visible row.
        let words = text.split(whereSeparator: \.isWhitespace)
        if words.count < 2 {
            terms = words.map(String.init)
        } else {
            var seen = Set<Substring>()
            terms = words.compactMap { seen.insert($0).inserted ? String($0) : nil }
        }
        if !terms.isEmpty {
            if index == nil { index = SourceIndex() }
        } else {
            index = nil
        }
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

/// One catalog and one result per visible search. Keyboard navigation and
/// layout can request the same matches several times between edits. The key
/// includes the complete catalog and locale, so value copies can safely reuse
/// this memo even if a previous view is still being measured.
final class SourceIndex {
    static let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive, .diacriticInsensitive]
    private var catalog: [InputChoice] = []
    private var labels: [String] = []
    private var locale: Locale?
    private var previous: [String]?
    private var matches: [InputChoice] = []

    func results(_ terms: [String], in sources: [InputChoice], locale: Locale) -> [InputChoice] {
        // Array equality is constant time for a shared buffer. A renamed
        // source, reorder, or catalog replacement invalidates the index.
        if catalog != sources || self.locale != locale {
            catalog = sources
            self.locale = locale
            previous = nil
            labels = sources.map { ($0.name + " " + $0.id).folding(options: Self.options, locale: locale) }
        } else if terms == previous {
            return matches
        }
        let folded = terms.map { $0.folding(options: Self.options, locale: locale) }
        matches = sources.indices.compactMap { i in
            let label = labels[i]
            return folded.allSatisfy { label.range(of: $0, options: .literal) != nil } ? sources[i] : nil
        }
        previous = terms
        return matches
    }
}

/// Locate highlights in the original strings, never by offsets in folded text
/// (a single glyph can become several characters). Only visible rows do this.
struct SourceMatch: Equatable {
    typealias Match = Range<String.Index>
    let name: [Match]
    let identifier: [Match]
    let showsID: Bool

    init(_ source: InputChoice, terms: [String], alwaysShowsID: Bool) {
        guard !terms.isEmpty else {
            name = []
            identifier = []
            showsID = alwaysShowsID
            return
        }
        var names = [Match]()
        var ids = [Match]()
        let locale = Locale.current
        for term in terms {
            if let match = source.name.range(of: term, options: SourceIndex.options, locale: locale) {
                names.append(match)
            } else if let match = source.id.range(of: term, options: SourceIndex.options, locale: locale) {
                ids.append(match)
            }
        }
        name = names
        identifier = ids
        showsID = alwaysShowsID || !ids.isEmpty
    }
}
