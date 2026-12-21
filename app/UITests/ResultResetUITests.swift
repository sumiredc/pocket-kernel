import XCTest

/// リセットで記録が消え、その後に解決できる（PRD UC-4 → UC-5 → UC-6）。時間のかかる 1 件なので、CI の組（scripts/ui-test-shards.sh）に別に振り分けられるようクラスを分けている。
@MainActor
final class ResultResetUITests: ResultTestCase {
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
}
