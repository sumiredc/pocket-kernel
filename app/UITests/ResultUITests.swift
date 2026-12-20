import XCTest

/// ヒント・リセット・解決の報告・ギブアップ・結果（PRD UC-3〜UC-6・UC-8）。本物の Core で動かす。
@MainActor
final class ResultUITests: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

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

    // UC-4 → UC-5 → UC-6、続けて UC-1 の事後条件。リセットでヒント・報告・アクティビティ・履歴が消える
    func testResetClearsRecordsThenFixAndResolve() {
        d.start("INC-2113")
        let before = d.contentFingerprint()
        let hints = d.app.buttons["hints"]
        hints.tap()
        d.app.buttons["open-hint"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["hint-1"].waitForExistence(timeout: 10))
        d.app.swipeDown(velocity: .fast)
        XCTAssertTrue(hints.waitForExistence(timeout: 5))
        XCTAssertTrue(hints.label.hasPrefix("ヒント 1/"), hints.label)
        // 修復の前に報告して差し戻しにする
        d.app.buttons["report"].tap()
        XCTAssertTrue(d.app.buttons["submit-report"].waitForExistence(timeout: 5))
        select(causes().firstMatch)
        d.app.buttons["submit-report"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["judge-rejected"].waitForExistence(timeout: 60))
        d.app.buttons["調査に戻る"].tap()
        // リセットの前は、ヒントと差し戻しのアクティビティがある（後で「無い」を確かめる意味を持たせる）
        d.showTicket()
        // アクティビティは内容の下にあり、行が画面の外だと要素が無いので、送りながら探す
        XCTAssertTrue(scrollTo(d.app.descendants(matching: .any)["activity-hint"].firstMatch), "ヒントのアクティビティが無い")
        XCTAssertTrue(scrollTo(d.app.descendants(matching: .any)["activity-rejected"].firstMatch), "差し戻しのアクティビティが無い")
        d.showTerminal()
        d.type("echo before-$((1+1))")
        XCTAssertTrue(d.waitTerminal(contains: "before-2"))

        // ナビゲーションバーにはリセットとギブアップのボタンがあり、三点リーダーのメニューは無い
        XCTAssertTrue(d.app.navigationBars.buttons["reset"].exists)
        XCTAssertTrue(d.app.navigationBars.buttons["giveup"].exists)
        XCTAssertFalse(d.app.buttons["menu"].exists)
        d.app.buttons["reset"].tap()
        let confirm = d.app.alerts.buttons["リセット"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse((d.terminal.value as? String ?? "").contains("before-2"), "ターミナルの前の出力が残っている")
        let cleared = NSPredicate(format: "label BEGINSWITH 'ヒント 0/'")
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: hints)], timeout: 10),
                       .completed, hints.label)
        XCTAssertTrue(d.app.navigationBars["INC-2113"].exists)
        d.showTicket()
        XCTAssertEqual(d.contentFingerprint(), before, "同じ内容に戻る")
        XCTAssertTrue(d.app.descendants(matching: .any)["activity-started"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(d.app.descendants(matching: .any)["activity-hint"].firstMatch.exists, "ヒントのアクティビティが残っている")
        XCTAssertFalse(d.app.descendants(matching: .any)["activity-rejected"].firstMatch.exists, "差し戻しのアクティビティが残っている")
        d.app.buttons["report"].tap()
        XCTAssertTrue(d.app.buttons["submit-report"].waitForExistence(timeout: 5))
        XCTAssertFalse(d.app.descendants(matching: .any)["judge-rejected"].firstMatch.exists, "報告の画面に前の判定が出ている")
        d.app.swipeDown(velocity: .fast)
        XCTAssertTrue(hints.waitForExistence(timeout: 5))

        // 正解の原因は故障の種類で決まる（tickets-sample/INC-2113/ticket.yaml の variants）
        d.showTerminal()
        d.type(#"[ -d /var/log/app/.cache ] && echo kind-$((1+1))dump || echo kind-$((1+1))only"#)
        XCTAssertTrue(d.waitTerminal(contains: "kind-2"))
        let correct = d.waitTerminal(contains: "kind-2dump", timeout: 2) ? ["deleted-open", "hidden-dump"] : ["deleted-open"]
        // tickets-sample/INC-2113/fix.sh と同じ修復
        d.type(#"for fd in /proc/[0-9]*/fd/*; do case "$(readlink "$fd" 2>/dev/null)" in "/var/log/app/app.log (deleted)") : > "$fd" ;; esac; done; rm -rf /var/log/app/.cache; echo fixed-$((1+1))"#)
        XCTAssertTrue(d.waitTerminal(contains: "fixed-2", timeout: 30))

        d.app.buttons["report"].tap()
        XCTAssertTrue(d.app.buttons["submit-report"].waitForExistence(timeout: 5))
        for id in correct { select(d.app.buttons["cause-\(id)"]) }
        d.app.buttons["submit-report"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["result-resolved"].waitForExistence(timeout: 60))
        d.app.buttons["result-back-to-list"].tap()
        XCTAssertTrue(d.app.navigationBars["チケット"].waitForExistence(timeout: 10))
        d.app.buttons["解決済み 1"].tap()
        XCTAssertEqual(d.status("INC-2113"), "解決済み")

        d.app.terminate()
        d.launch()
        d.app.buttons["解決済み 1"].tap()
        XCTAssertEqual(d.status("INC-2113"), "解決済み")

        // 草（PRD UC-9）: 解決した日のマスが 1 件になり、連続日数が 1 になる。保存ファイルは空から始まる。
        // テストが日付をまたいで走ると落ちうる
        d.app.buttons["daily-record"].tap()
        XCTAssertTrue(d.app.navigationBars["記録"].waitForExistence(timeout: 10))
        let today = d.app.descendants(matching: .any)["day-today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.label.hasSuffix(" 1 件"), today.label)
        XCTAssertEqual(d.app.descendants(matching: .any)["streak-current"].firstMatch.value as? String, "1")
    }

    /// List を下に送りながら探す
    private func scrollTo(_ e: XCUIElement) -> Bool {
        for _ in 0..<6 {
            if e.exists && e.isHittable { return true }
            d.app.swipeUp()
        }
        return e.exists
    }

    /// tap は選択を切り替えるので、反映を待たずに押し直すと選択を外す。遅いマシンでは値の反映に数秒かかるので十分に待ち、
    /// 値が「未選択」のまま（tap を取りこぼした。キーボードが閉じる途中に出ると起きる）のときだけ 1 回押し直す
    private func select(_ cause: XCUIElement) {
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

    private func causes() -> XCUIElementQuery {
        d.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cause-'"))
    }

    private func correctIDs() -> [String] {
        let query = d.app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'correct-'"))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 10))
        return d.app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'correct-'"))
            .allElementsBoundByIndex
            .map { String($0.identifier.dropFirst("correct-".count)) }
    }

    private func giveUp() {
        let item = d.app.buttons["giveup"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "ギブアップのボタンが無い")
        item.tap()
        let confirm = d.app.alerts.buttons["ギブアップ"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "確認が出ない")
        confirm.tap()
    }
}
