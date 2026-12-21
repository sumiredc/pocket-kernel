import XCTest

/// 解決までの通し（PRD UC-5 → UC-6 → UC-1 の事後条件 → UC-9）。本物の採点で確かめる。
/// リセットで記録が消えること・同じ内容に戻ることは単体テスト（ReportTests）と Go のテストが、
/// 起動し直しても解決済みが残ることは単体テスト（ReportTests.testResolvedSurvivesRelaunch）が確かめる
@MainActor
final class ResolveUITests: ResultTestCase {
    func testRejectThenFixAndResolve() {
        d.start("INC-2113")
        // UC-5 例外フロー: 1 つも選ばなければ報告できない。修復の前に報告すると差し戻しで、対応中のまま
        d.app.buttons["report"].tap()
        let submit = d.app.buttons["submit-report"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled, "1 つも選んでいなければ報告できない")
        select(causes().firstMatch)
        submit.tap()
        d.waitJudge("judge-rejected")
        XCTAssertEqual(d.app.descendants(matching: .any)["judge-環境の復旧"].firstMatch.value as? String, "ng")
        d.app.buttons["調査に戻る"].tap()
        XCTAssertTrue(d.app.navigationBars["INC-2113"].waitForExistence(timeout: 5))
        d.showTicket()
        // アクティビティは内容の下にあり、行が画面の外だと要素が無いので、送りながら探す
        XCTAssertTrue(scrollTo(d.app.descendants(matching: .any)["activity-rejected"].firstMatch, toTap: false), "差し戻しのアクティビティが無い")

        // 正解の原因は故障の種類で決まる（tickets-sample/INC-2113/ticket.yaml の variants）
        d.showTerminal()
        d.type(#"[ -d /var/log/app/.cache ] && echo kind-$((1+1))dump || echo kind-$((1+1))only"#)
        // 出力が分かれて届くことがあるので、どちらかの語が揃うまで待ってから読む
        let kind = NSPredicate { obj, _ in
            let v = (obj as? XCUIElement)?.value as? String ?? ""
            return v.contains("kind-2dump") || v.contains("kind-2only")
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: kind, object: d.terminal)], timeout: 20), .completed)
        let correct = (d.terminal.value as? String ?? "").contains("kind-2dump") ? ["deleted-open", "hidden-dump"] : ["deleted-open"]
        // tickets-sample/INC-2113/fix.sh と同じ修復。/proc の fd を全部回すので、遅い CI では時間がかかる
        d.type(#"for fd in /proc/[0-9]*/fd/*; do case "$(readlink "$fd" 2>/dev/null)" in "/var/log/app/app.log (deleted)") : > "$fd" ;; esac; done; rm -rf /var/log/app/.cache; echo fixed-$((1+1))"#)
        XCTAssertTrue(d.waitTerminal(contains: "fixed-2", timeout: 60))

        // UC-5 → UC-6: 直してから正しく報告すると解決になり、一覧で解決済みになる
        d.app.buttons["report"].tap()
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        for id in correct { select(d.app.buttons["cause-\(id)"]) }
        submit.tap()
        // 前の差し戻しは、リセットするまでシートに出たまま
        d.waitJudge("result-resolved", stale: "judge-rejected")
        d.app.buttons["result-back-to-list"].tap()
        XCTAssertTrue(d.app.navigationBars["チケット"].waitForExistence(timeout: 10))
        let resolvedFilter = d.app.buttons["解決済み 1"]
        XCTAssertTrue(resolvedFilter.waitForExistence(timeout: 10))
        resolvedFilter.tap()
        XCTAssertEqual(d.status("INC-2113"), "解決済み")

        // UC-9: 解決した日のマスが 1 件、連続 1、合計 1。保存ファイルは空から始まる。テストが日付をまたいで走ると落ちうる
        d.app.buttons["daily-record"].tap()
        XCTAssertTrue(d.app.navigationBars["記録"].waitForExistence(timeout: 10))
        let today = d.app.descendants(matching: .any)["day-today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(today.label.hasSuffix(" 1 件"), today.label)
        XCTAssertEqual(d.app.descendants(matching: .any)["streak-current"].firstMatch.value as? String, "1")
        XCTAssertEqual(d.app.descendants(matching: .any)["record-total"].firstMatch.value as? String, "1")
    }
}
