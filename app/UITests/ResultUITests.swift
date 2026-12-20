import XCTest

/// ヒント・解決の報告・ギブアップ・結果（PRD UC-3・UC-5・UC-6・UC-8）。本物の Core で動かす。
@MainActor
final class ResultUITests: ResultTestCase {
    // UC-3
    func testOpeningHintCountsUpAndAddsActivity() {
        d.start("INC-2041")
        let hints = d.app.buttons["hints"]
        XCTAssertTrue(hints.label.hasPrefix("ヒント 0/"))
        hints.tap()
        d.app.buttons["open-hint"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["hint-1"].waitForExistence(timeout: 10))
        d.app.swipeDown(velocity: .fast)
        XCTAssertTrue(hints.waitForExistence(timeout: 5))
        XCTAssertTrue(hints.label.hasPrefix("ヒント 1/"), hints.label)
        d.showTicket()
        XCTAssertTrue(d.app.descendants(matching: .any)["activity-hint"].waitForExistence(timeout: 5))
    }

    // UC-5: 修復の前に報告すると差し戻し
    func testReportBeforeFixIsRejectedAndStays() {
        d.start("INC-2041")
        d.app.buttons["report"].tap()
        let submit = d.app.buttons["submit-report"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled, "1 つも選んでいなければ報告できない")
        select(causes().firstMatch)
        submit.tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["judge-rejected"].waitForExistence(timeout: 60))
        XCTAssertEqual(d.app.descendants(matching: .any)["judge-環境の復旧"].firstMatch.value as? String, "ng")
        d.app.buttons["調査に戻る"].tap()
        XCTAssertTrue(d.app.navigationBars["INC-2041"].waitForExistence(timeout: 5))
        d.showTicket()
        XCTAssertTrue(d.app.descendants(matching: .any)["activity-rejected"].waitForExistence(timeout: 5))
    }

    // UC-4・UC-8: リセットとギブアップの確認でキャンセルすると、何も変わらない
    func testCancelChangesNothing() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo mark-$((1+1))")
        XCTAssertTrue(d.waitTerminal(contains: "mark-2"))
        for item in ["reset", "giveup"] {
            let button = d.app.buttons[item]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            let cancel = d.app.alerts.buttons["キャンセル"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
        }
        XCTAssertFalse(d.app.descendants(matching: .any)["result-giveup"].waitForExistence(timeout: 3))
        XCTAssertTrue(d.app.navigationBars["INC-2041"].exists)
        // リセットするとターミナルは新しいセッションの画面になる
        XCTAssertTrue(d.waitTerminal(contains: "mark-2", timeout: 2), "キャンセルしたのにリセットした")
    }

    // UC-8 → UC-6
    func testGiveUpShowsAnswer() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo pk-$((40+2))")
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"))
        giveUp()
        XCTAssertTrue(d.app.descendants(matching: .any)["result-giveup"].waitForExistence(timeout: 30))
        XCTAssertGreaterThan(correctIDs().count, 0)
        // 解説と模範手順は、バッククォートを出さずにコマンドを等幅にし、コピーのボタンを付ける（issue #76）
        for id in ["explanation", "step-1"] {
            let text = d.app.staticTexts[id]
            XCTAssertTrue(scrollTo(text), "\(id) が出ない")
            XCTAssertFalse(text.label.isEmpty, "\(id) が空")
            XCTAssertFalse(text.label.contains("`"), "\(id) にバッククォートが出ている: \(text.label)")
        }
        // INC-2041 の手順 1 のコマンドは出題で変わる
        let copyStep = d.app.buttons["copy-step-1-1"]
        XCTAssertTrue(scrollTo(copyStep), "手順 1 のコピーのボタンが無い")
        XCTAssertTrue(["ps aux | grep nginx をコピー", "nginx -t をコピー"].contains(copyStep.label), copyStep.label)
        copyStep.tap()
        let toast = d.app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'toast' AND label == 'コピーしました'")).firstMatch
        XCTAssertTrue(toast.exists || toast.waitForExistence(timeout: 2), "「コピーしました」が出ない")
        XCTAssertTrue(scrollTo(d.app.staticTexts["echo pk-$((40+2))"]), "入力したコマンドが出る")
        // 下の大きなボタンで一覧に戻る
        d.app.buttons["result-back-to-list"].tap()
        XCTAssertTrue(d.app.navigationBars["チケット"].waitForExistence(timeout: 10))
        XCTAssertEqual(d.status("INC-2041"), "新規", "ギブアップでは解決済みにならない")
    }
}
