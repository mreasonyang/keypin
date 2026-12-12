import Foundation
import XCTest
@testable import keypin

final class LanguageResourcesTests: XCTestCase {
    func testOnlySystemLanguageConsultsPreferencesAndOnlyOncePerChange() {
        var reads = 0
        let cache = LanguageResources(bundle: .main) {
            reads += 1
            return ["en"]
        }
        cache.language = "ja"
        for _ in 0..<100 { _ = cache.text("ui.search") }
        cache.resetSystemLanguage()
        _ = cache.text("ui.search")
        XCTAssertEqual(reads, 0)

        cache.language = nil
        for _ in 0..<100 {
            cache.language = nil
            _ = cache.text("ui.search")
        }
        XCTAssertEqual(reads, 1)
        cache.resetSystemLanguage()
        _ = cache.text("ui.search")
        XCTAssertEqual(reads, 2)
    }

    func testSwitchingLanguagesDoesNotLeakThePreviousTable() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("packaging")
        var system = "en"
        let cache = LanguageResources(bundle: try XCTUnwrap(Bundle(url: folder))) { [system] }
        func label() -> String { cache.text("ui.search") }
        XCTAssertEqual(label(), "Search input sources")
        cache.language = "zh-Hans"
        XCTAssertEqual(label(), "搜索输入法")
        cache.language = "ja"
        XCTAssertNotEqual(label(), "搜索输入法")
        cache.language = nil
        XCTAssertEqual(label(), "Search input sources")
        system = "zh-Hans"
        cache.resetSystemLanguage()
        XCTAssertEqual(label(), "搜索输入法")
    }
}
