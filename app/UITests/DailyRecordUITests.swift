import XCTest

/// 記録の画面（PRD UC-9）。解決した後の表示は ResultUITests の解決の流れで確かめる。
@MainActor
final class DailyRecordUITests: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    func testEmptyRecordShowsZero() {
        d.app.buttons["daily-record"].tap()
        XCTAssertTrue(d.app.navigationBars["記録"].waitForExistence(timeout: 10))
        let today = d.app.descendants(matching: .any)["day-today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.label.hasSuffix(" 0 件"), today.label)
        XCTAssertEqual(d.app.descendants(matching: .any)["streak-current"].firstMatch.value as? String, "0")
        XCTAssertEqual(d.app.descendants(matching: .any)["record-total"].firstMatch.value as? String, "0")
    }
}
