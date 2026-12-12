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
