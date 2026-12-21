import XCTest

/// アイコンの名前（PRD 3 章）、リセットとギブアップの確認のキャンセル（UC-4・UC-8 の代替フロー）、ギブアップから結果（UC-8 → UC-6）。
@MainActor
final class GiveUpUITests: ResultTestCase {
    func testCancelThenGiveUpShowsAnswer() {
        // 一覧の行のアイコンは、長押しで名前が出る
        d.ticket("INC-2041").press(forDuration: 1.2)
        XCTAssertTrue(menuItem("新規").waitForExistence(timeout: 5), "一覧の行のアイコン（状態）")
        XCTAssertTrue(menuItem("監視アラート").exists, "一覧の行のアイコン（起票の経路）")
        d.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        d.start("INC-2041")
        // ナビゲーションバーにはリセットとギブアップのボタンがあり、三点リーダーのメニューは無い。長押しで名前が出る
        XCTAssertTrue(d.app.navigationBars.buttons["reset"].exists)
        XCTAssertTrue(d.app.navigationBars.buttons["giveup"].exists)
        XCTAssertFalse(d.app.buttons["menu"].exists)
        for (id, name) in [("reset", "リセット"), ("giveup", "ギブアップ")] {
            d.app.buttons[id].press(forDuration: 1.2)
            XCTAssertTrue(menuItem(name).waitForExistence(timeout: 5), "\(name)のボタン")
            d.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        }

        // 確認でキャンセルすると何も変わらない。リセットはコアを呼ぶ前にターミナルを消すので、出力が残っていればリセットは起きていない。
        // ギブアップが起きていれば、続く giveUp() でボタンか確認が出ずに落ちる
        d.showTerminal()
        d.type("echo pk-$((40+2))")
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"))
        for id in ["reset", "giveup"] {
            let button = d.app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            let cancel = d.app.alerts.buttons["キャンセル"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "確認が閉じない")
        }
        XCTAssertTrue(d.app.navigationBars["INC-2041"].exists, "キャンセルしたのにギブアップした")
        XCTAssertTrue((d.terminal.value as? String ?? "").contains("pk-42"), "キャンセルしたのにリセットした")

        // UC-8 → UC-6: 正解・解説・模範手順・入力したコマンドが出て、ギブアップしても解決済みにならない
        giveUp()
        XCTAssertTrue(d.app.descendants(matching: .any)["result-giveup"].waitForExistence(timeout: 30))
        XCTAssertGreaterThan(correctIDs().count, 0)
        // 解説と模範手順は、バッククォートを出さずにコマンドを等幅にし、コピーのボタンを付ける
        for id in ["explanation", "step-1"] {
            let text = d.app.staticTexts[id]
            XCTAssertTrue(scrollTo(text, toTap: false), "\(id) が出ない")
            XCTAssertFalse(text.label.isEmpty, "\(id) が空")
            XCTAssertFalse(text.label.contains("`"), "\(id) にバッククォートが出ている: \(text.label)")
        }
        // INC-2041 の手順 1 のコマンドは出題で変わる。コピーと貼り付けの仕組みは CopyUITests で確かめる
        let copyStep = d.app.buttons["copy-step-1-1"]
        XCTAssertTrue(scrollTo(copyStep, toTap: false), "手順 1 のコピーのボタンが無い")
        XCTAssertTrue(["ps aux | grep nginx", "nginx -t"].contains(d.copied(by: copyStep)), copyStep.label)
        XCTAssertTrue(scrollTo(d.app.staticTexts["echo pk-$((40+2))"], toTap: false), "入力したコマンドが出る")
        d.app.buttons["result-back-to-list"].tap()
        XCTAssertTrue(d.app.navigationBars["チケット"].waitForExistence(timeout: 10))
        XCTAssertEqual(d.status("INC-2041"), "新規", "ギブアップでは解決済みにならない")
    }

    /// 長押しで出る名前。押せない項目として出るので、同じ名前のボタンそのものと区別できる
    private func menuItem(_ name: String) -> XCUIElement {
        d.app.buttons.matching(NSPredicate(format: "label == %@ AND enabled == false", name)).firstMatch
    }
}
