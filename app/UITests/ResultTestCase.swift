import XCTest

/// 報告・結果まわりの UI テストの共通の準備と道具。テストは持たない。
@MainActor
class ResultTestCase: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    /// List を下に送りながら探す。押す要素は押せるところまで送る（在っても画面の外や重なりでは押せない）。
    /// 読むだけの要素は、在れば足りる（下のバーに重なる行は押せないと判定されるため）
    func scrollTo(_ e: XCUIElement, toTap: Bool = true) -> Bool {
        let found = { e.exists && (!toTap || e.isHittable) }
        for _ in 0..<6 {
            if found() { return true }
            d.app.swipeUp()
        }
        return found()
    }

    /// tap は選択を切り替えるので、反映を待たずに押し直すと選択を外す。遅いマシンでは値の反映に数秒かかるので十分に待ち、
    /// 値が「未選択」のまま（tap を取りこぼした。キーボードが閉じる途中に出ると起きる）のときだけ 1 回押し直す
    func select(_ cause: XCUIElement) {
        let selected = NSPredicate(format: "value == '選択'")
        for attempt in 0..<2 {
            cause.tap()
            if XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: selected, object: cause)], timeout: 10) == .completed { return }
            let value = cause.value as? String
            if value == "選択" { return }
            guard attempt == 0, value == "未選択" else {
                XCTFail("\(cause.identifier) が選ばれない（値: \(value ?? "読めない")）")
                return
            }
        }
    }

    func causes() -> XCUIElementQuery {
        d.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cause-'"))
    }

    func correctIDs() -> [String] {
        let query = d.app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'correct-'"))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 10))
        return d.app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'correct-'"))
            .allElementsBoundByIndex
            .map { String($0.identifier.dropFirst("correct-".count)) }
    }

    func giveUp() {
        let item = d.app.buttons["giveup"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "ギブアップのボタンが無い")
        item.tap()
        let confirm = d.app.alerts.buttons["ギブアップ"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "確認が出ない")
        confirm.tap()
    }
}
