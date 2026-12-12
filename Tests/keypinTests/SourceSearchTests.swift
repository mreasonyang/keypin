import AppKit
import SwiftUI
import XCTest
@testable import keypin

final class SourceSearchTests: XCTestCase {
    private let sources = [
        InputChoice(id: "system.abc", name: "ABC"),
        InputChoice(id: "vendor.zh-Hans", name: "鼠须管 · 简体中文"),
        InputChoice(id: "vendor.ca", name: "Français — Canada"),
        InputChoice(id: "other.abc", name: "ABC"),
    ]

    func testFilteringPreservesOrderAndMatchesNamesAndIdentifiers() {
        var search = SourceSearch()
        for (query, indices) in [
            (" ", [0, 1, 2, 3]), (" ABC  ", [0, 3]), ("Ａｂｃ", [0, 3]),
            ("Canada francais", [2]), ("简体 鼠", [1]), ("鼠 ZH-hans", [1]),
            ("other.abc", [3]), ("ABC canAda", []),
        ] {
            search.updateQuery(query)
            XCTAssertEqual(search.results(in: sources), indices.map { sources[$0] }, "query \(query)")
        }
    }

    func testHighlightsUseOriginalScriptAndRevealWhatMatched() {
        let mixed = SourceMatch(sources[1], terms: ["鼠", "ZH-hans"], alwaysShowsID: false)
        XCTAssertTrue(mixed.showsID)
        XCTAssertEqual(mixed.name.map { String(sources[1].name[$0]) }, ["鼠"])
        XCTAssertEqual(mixed.identifier.map { String(sources[1].id[$0]) }, ["zh-Hans"])
        let french = SourceMatch(sources[2], terms: ["francais", "ｃａｎａｄａ"], alwaysShowsID: false)
        XCTAssertFalse(french.showsID)
        XCTAssertEqual(french.name.map { String(sources[2].name[$0]) }, ["Français", "Canada"])
        XCTAssertTrue(SourceMatch(sources[3], terms: ["ＡＢＣ"], alwaysShowsID: true).showsID)
        XCTAssertFalse(SourceMatch(sources[3], terms: ["abc"], alwaysShowsID: false).showsID)
    }

    func testIndexSeesRenamesReordersAndRemovalsEvenWhenCountAndQueryAreUnchanged() {
        let search = SourceSearch(query: "ABC")
        XCTAssertEqual(search.results(in: sources), [sources[0], sources[3]])
        var updated = sources
        updated[1] = InputChoice(id: sources[1].id, name: "AＢＣ · Traditional")
        updated.swapAt(0, 1)
        XCTAssertEqual(search.results(in: updated), [updated[0], updated[1], updated[3]])
        XCTAssertEqual(search.results(in: []), [])
        XCTAssertEqual(search.results(in: sources), [sources[0], sources[3]])
    }

    func testSearchCopiesKeepIndependentQueriesAndDoNotRetainAnOldCursorOnEdits() {
        var original = SourceSearch(query: "abc")
        original.move(by: 1, in: original.results(in: sources), from: nil)
        var current = original
        current.updateQuery("abc")
        XCTAssertEqual(current.cursorID, "other.abc", "Duplicate AppKit notifications must not move the cursor")
        current.updateQuery("Français")
        XCTAssertNil(current.cursorID)
        XCTAssertEqual(current.results(in: sources), [sources[2]])
        XCTAssertEqual(original.results(in: sources), [sources[0], sources[3]])
        current.updateQuery(" \n　 ")
        XCTAssertFalse(current.isFiltering)
        XCTAssertEqual(current.results(in: sources), sources)
    }

    func testLongPasteKeepsTheOriginalQueryAndHighlightsEachTermOnce() {
        let query = String(repeating: " 鼠 ＺＨ-hans　", count: 2_000)
        var search = SourceSearch(query: query)
        XCTAssertEqual(search.query, query)
        XCTAssertEqual(search.terms, ["鼠", "ＺＨ-hans"])
        XCTAssertEqual(search.results(in: sources), [sources[1]])
        let match = SourceMatch(sources[1], terms: search.terms, alwaysShowsID: false)
        XCTAssertEqual(match.name.count, 1)
        XCTAssertEqual(match.identifier.count, 1)
        search.updateQuery("  ")
        XCTAssertTrue(search.terms.isEmpty)
        XCTAssertEqual(search.results(in: sources), sources)
    }

    func testIndexFoldsAgainWhenLocaleChanges() {
        let index = SourceIndex()
        let choices = [InputChoice(id: "en", name: "I"), InputChoice(id: "tr", name: "ı")]
        XCTAssertEqual(index.results(["i"], in: choices, locale: Locale(identifier: "en")), [choices[0]])
        XCTAssertEqual(index.results(["i"], in: choices, locale: Locale(identifier: "tr")), [])
        XCTAssertEqual(index.results(["ı"], in: choices, locale: Locale(identifier: "tr")), choices)
    }

    func testNavigationClampsToVisibleMatchesAndDoesNotRetainAFilteredOutCursor() {
        var search = SourceSearch()
        XCTAssertNil(search.highlighted(in: sources))
        search.move(by: 1, in: sources, from: sources[0].id)
        XCTAssertEqual(search.cursorID, sources[1].id)
        search.updateQuery("abc")
        let two = search.results(in: sources)
        XCTAssertNil(search.cursorID)
        XCTAssertEqual(search.highlighted(in: two), sources[0].id)
        for _ in 0..<3 { search.move(by: 1, in: two, from: nil) }
        XCTAssertEqual(search.highlighted(in: two), sources[3].id)
        XCTAssertEqual(search.highlighted(in: [sources[0]]), sources[0].id)
        for _ in 0..<3 { search.move(by: -1, in: two, from: nil) }
        XCTAssertEqual(search.cursorID, sources[0].id)
        search.move(by: -1, in: [], from: nil)
        XCTAssertNil(search.cursorID)
        XCTAssertNil(search.highlighted(in: []))
    }

    func testEscapeClearsTheQueryBeforeDismissingSearchOrLeavingThePanel() {
        var search = SourceSearch()
        search.focus()
        search.updateQuery("French")
        XCTAssertTrue(search.cancel())
        XCTAssertEqual(search.query, "")
        XCTAssertTrue(search.requested)
        XCTAssertTrue(search.cancel())
        XCTAssertEqual(search, SourceSearch())
        XCTAssertFalse(search.cancel())
        search.focus(reveal: false)
        search.updateQuery("ABC")
        XCTAssertTrue(search.cancel())
        XCTAssertFalse(search.cancel(), "An always-visible search needs no dismissal step")
    }

    func testShortCatalogSharesSearchVisibilityBetweenHeaderAndField() {
        var search = SourceSearch()
        XCTAssertFalse(search.showsField(sourceCount: PanelMetrics.visibleRows))
        XCTAssertTrue(search.showsField(sourceCount: PanelMetrics.visibleRows + 1))
        search.focus()
        XCTAssertTrue(search.showsField(sourceCount: 1))
        XCTAssertFalse(search.showsField(sourceCount: 0))
        search.updateQuery("ABC")
        XCTAssertTrue(search.cancel())
        XCTAssertTrue(search.showsField(sourceCount: 2))
        XCTAssertTrue(search.cancel())
        XCTAssertFalse(search.showsField(sourceCount: 2))
        XCTAssertTrue(SourceSearch(query: "ABC").showsField(sourceCount: 2))
    }

    func testSetupNeverConfirmsAHiddenOrUnavailableSource() {
        var search = SourceSearch()
        let current = sources[0].id
        XCTAssertEqual(search.setupChoice(in: sources, draftID: nil, currentID: current), sources[0])
        XCTAssertEqual(search.setupChoice(in: sources, draftID: sources[1].id, currentID: current), sources[1])
        XCTAssertNil(search.setupChoice(in: sources, draftID: "gone", currentID: current))
        XCTAssertNil(search.setupChoice(in: sources, draftID: nil, currentID: "external"))
        search.updateQuery("abc")
        search.move(by: 1, in: search.results(in: sources), from: current)
        XCTAssertEqual(search.setupChoice(in: sources, draftID: sources[1].id, currentID: current), sources[3])
        search.updateQuery("no matches")
        XCTAssertNil(search.setupChoice(in: sources, draftID: current, currentID: current))
        XCTAssertNil(search.setupChoice(in: [], draftID: nil, currentID: current))
    }

    @MainActor
    func testSearchEditorRoutesOnlyNavigationCommandsAndDefersToMarkedText() async {
        var search = SourceSearch()
        var actions: [String] = []
        var editing = false
        let owner = SourceSearchField(search: Binding(get: { search }, set: { search = $0 }), identifier: "test",
                                     move: { actions.append("move \($0)") }, submit: { actions.append("choose") },
                                     escape: { actions.append("cancel") }, editingChanged: { editing = $0 })
        let coordinator = owner.makeCoordinator()
        let field = NSSearchField()
        let editor = NSTextView()
        coordinator.controlTextDidBeginEditing(Notification(name: NSControl.textDidBeginEditingNotification, object: field))
        XCTAssertTrue(editing)
        let commands = [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
                        #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))]
        editor.setMarkedText("shuru", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        for command in commands { XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: command)) }
        XCTAssertTrue(actions.isEmpty, "The IME owns navigation, confirmation and cancellation during composition")
        XCTAssertEqual(editor.string, "shuru")
        editor.insertText("输入", replacementRange: editor.markedRange())
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "输入")
        for command in commands { XCTAssertTrue(coordinator.control(field, textView: editor, doCommandBy: command)) }
        XCTAssertEqual(actions, ["move -1", "move 1", "choose", "cancel"])
        XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
        field.stringValue = "ABC"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(search.query, "ABC")
        field.stringValue = ""
        coordinator.searchFieldDidEndSearching(field)
        XCTAssertEqual(search.query, "")
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        XCTAssertFalse(editing)
    }
}
