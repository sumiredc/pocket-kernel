import XCTest

/// PRD UC-4 のリセット、停止からの復帰、アイコンの名前、回転でのターミナルの幅を、本物の Core で確かめる。
@MainActor
final class SessionResetUITests: SessionTestCase {
    // UC-4: リセットで開始直後に戻り、ターミナルは新しいセッションになる
    func testResetRestoresInitialState() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("touch /root/pkmark; echo made-$((1+1))")
        XCTAssertTrue(d.waitTerminal(contains: "made-2"))
        d.app.buttons["reset"].tap()
        d.app.alerts.buttons["リセット"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse((d.terminal.value as? String ?? "").contains("made-2"), "ターミナルの画面が新しいセッションになっていない")
        d.type("test -e /root/pkmark; echo rc-$?")
        XCTAssertTrue(d.waitTerminal(contains: "rc-1"), "リセット前に作ったファイルが残っている")
    }

    // UC-4: 確認でキャンセルすると何も変わらない
    func testResetCancelChangesNothing() {
        d.start("INC-2041")
        d.app.buttons["reset"].tap()
        d.app.alerts.buttons["キャンセル"].tap()
        // 誤って Reset を呼んでいれば、数十 ms でトーストが出る。出ないことを待って確かめる
        XCTAssertFalse(d.app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 3))
    }

    // 停止: poweroff -f で止まったことを知らせ、リセットで戻れる
    func testPoweroffShowsStoppedAndResetRecovers() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("poweroff -f")
        XCTAssertTrue(d.app.descendants(matching: .any)["machine-stopped"].firstMatch.waitForExistence(timeout: 30))
        d.app.buttons["reset"].tap()
        d.app.alerts.buttons["リセット"].tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["toast"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(d.app.descendants(matching: .any)["machine-stopped"].firstMatch.exists)
        d.type("echo back-$((3+4))")
        XCTAssertTrue(d.waitTerminal(contains: "back-7"))
    }

    // PRD 3 章「アイコンの名前」: アイコンだけのボタンと表示は、長押しで名前が出る
    func testLongPressShowsIconNames() {
        d.ticket("INC-2041").press(forDuration: 1.2)
        XCTAssertTrue(menuItem("新規").waitForExistence(timeout: 5), "一覧の行のアイコン（状態）")
        XCTAssertTrue(menuItem("監視アラート").exists, "一覧の行のアイコン（起票の経路）")
        d.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        d.start("INC-2041")
        d.app.buttons["reset"].press(forDuration: 1.2)
        XCTAssertTrue(menuItem("リセット").waitForExistence(timeout: 5), "リセットのボタン")
        d.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        d.app.buttons["giveup"].press(forDuration: 1.2)
        XCTAssertTrue(menuItem("ギブアップ").waitForExistence(timeout: 5), "ギブアップのボタン")
    }

    // UC-2: 端末の回転に合わせてターミナルの幅が変わる
    func testRotationResizesTerminal() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo cols-$(stty size | cut -d' ' -f2)-end")
        XCTAssertTrue(d.waitTerminal(contains: "-end"))
        let before = cols(in: d.terminal.value as? String ?? "")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(1)
        d.type("clear; echo cols-$(stty size | cut -d' ' -f2)-end")
        let p = NSPredicate { obj, _ in
            let c = self.cols(in: (obj as? XCUIElement)?.value as? String ?? "")
            return c != nil && c != before
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: d.terminal)], timeout: 10), .completed,
                       "幅が変わらない（回転前 \(before ?? -1)）")
    }
}
