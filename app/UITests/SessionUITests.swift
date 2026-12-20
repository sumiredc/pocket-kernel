import XCTest

/// PRD UC-1・UC-2・UC-4 の主なフローを、本物の Core と見本のチケットで確かめる。
@MainActor
final class SessionUITests: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    // UC-1: 選ぶと対応画面がチケット側で開く
    func testSelectOpensTicketSide() {
        d.start("INC-2041")
        XCTAssertTrue(d.app.descendants(matching: .any)["symptom"].firstMatch.waitForExistence(timeout: 5))
    }

    // UC-2: 打った文字と別の文字列になる出力で、ターミナルの入出力を確かめる
    func testTerminalRunsCommand() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo pk-$((40+2))")
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"), "出力が出ない: \(d.terminal.value ?? "")")
    }

    // UC-2: 一覧に戻っても環境は残り、対応中の行から同じ対応に戻れる
    func testBackToListKeepsSession() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo pk-$((40+2))")
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"))
        d.backToList()
        XCTAssertEqual(d.status("INC-2041"), "対応中")
        d.app.buttons["resume-active"].tap()
        XCTAssertTrue(d.app.navigationBars["INC-2041"].waitForExistence(timeout: 10))
        d.showTerminal()
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"), "同じ環境のターミナルに戻っていない")
    }

    // UC-2: チケットを開いただけでは起動せず、内容を読んでから「対応を開始」で起動する（issue #77）
    func testPreviewShowsContentAndStartsOnButton() {
        d.openPreview("INC-2041")
        XCTAssertTrue(d.app.descendants(matching: .any)["symptom"].firstMatch.exists, "起動前に内容が出ない")
        XCTAssertFalse(d.app.segmentedControls["session-tabs"].exists, "起動前にターミナルへ切り替えられる")
        XCTAssertFalse(d.app.buttons["reset"].exists)
        XCTAssertFalse(d.app.buttons["hints"].exists)
        let start = d.app.buttons["start-session"]
        XCTAssertEqual(start.label, "対応を開始", "読み上げの名前にアイコンの名前が混ざらない")
        XCTAssertGreaterThanOrEqual(start.frame.height, 44, "押しやすい高さ")
        d.backToList()
        XCTAssertEqual(d.status("INC-2041"), "新規", "開いて戻っただけでは状態が変わらない")
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo started-$((1+1))")
        XCTAssertTrue(d.waitTerminal(contains: "started-2"))
    }

    // UC-2: 対応中に別のチケットを開くのは確認なしで、「対応を開始」で破棄を確認する
    func testOtherTicketAsksBeforeDiscard() {
        d.start("INC-2041")
        d.backToList()
        d.openPreview("INC-2087")
        d.app.buttons["start-session"].tap()
        let discard = d.app.alerts.buttons["破棄して開始"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        d.app.alerts.buttons["キャンセル"].tap()
        XCTAssertTrue(d.app.buttons["start-session"].exists, "キャンセルなら起動前の画面のまま")
        d.backToList()
        XCTAssertEqual(d.status("INC-2041"), "対応中", "キャンセルなら対応中のまま")
        d.openPreview("INC-2087")
        d.app.buttons["start-session"].tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(d.app.buttons["reset"].waitForExistence(timeout: 60))
        XCTAssertTrue(d.app.navigationBars["INC-2087"].exists)
        d.backToList()
        XCTAssertEqual(d.status("INC-2041"), "新規")
        XCTAssertEqual(d.status("INC-2087"), "対応中")
    }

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

    /// 長押しで出る名前。押せない項目として出るので、同じ名前のボタンそのものと区別できる
    private func menuItem(_ name: String) -> XCUIElement {
        d.app.buttons.matching(NSPredicate(format: "label == %@ AND enabled == false", name)).firstMatch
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

    // 中断: 対応中にアプリが終了すると中断になり、同じ内容で始め直せる
    func testTerminateMakesInterruptedAndRestartUsesSameSeed() {
        d.start("INC-2041")
        let before = d.contentFingerprint()
        d.app.terminate()
        d.launch()
        XCTAssertEqual(d.status("INC-2041"), "中断")
        d.app.buttons["restart-interrupted"].tap()
        XCTAssertTrue(d.app.navigationBars["INC-2041"].waitForExistence(timeout: 60))
        XCTAssertEqual(d.contentFingerprint(), before)
    }

    // UC-2: 補助バーの Ctrl はソフトウェアキーボードの次の 1 文字に効き、その後は戻る
    func testCtrlKeyAppliesToNextCharacter() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("sleep 30; echo slept-$((2*3))")
        d.app.buttons["key-Ctrl"].tap()
        d.app.typeText("c")
        d.type("echo after-$((2*4))")
        XCTAssertTrue(d.waitTerminal(contains: "after-8", timeout: 10), "Ctrl+C で sleep が止まっていない")
        XCTAssertFalse((d.terminal.value as? String ?? "").contains("slept-6"))
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オフ", "Ctrl は 1 文字の後に戻る")
    }

    // UC-2: 補助バーの ↑ で前のコマンドが出る
    func testUpArrowRecallsHistory() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo up-$((5+5))")
        XCTAssertTrue(d.waitTerminal(contains: "up-10"))
        d.app.buttons["key-↑"].tap()
        d.app.typeText("\n")
        let p = NSPredicate { obj, _ in
            ((obj as? XCUIElement)?.value as? String ?? "").components(separatedBy: "up-10").count - 1 >= 2
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: d.terminal)], timeout: 10), .completed)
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

    // UC-2: 補助バーのボタンでキーボードを閉じると、ターミナルが下まで広がり、タップでまた出る
    func testHideKeyboardButtonClosesAndTapReopens() {
        d.start("INC-2041")
        d.showTerminal()
        XCTAssertTrue(waitKeyboard(shown: true), "最初にキーボードが出ていない")
        let hints = d.app.buttons["hints"]
        let before = d.terminal.frame
        XCTAssertLessThanOrEqual(before.maxY, hints.frame.minY, "閉じる前からターミナルがヒントのバーに重なっている")
        d.app.buttons["key-hide-keyboard"].tap()
        XCTAssertTrue(waitKeyboard(shown: false), "キーボードが閉じない")
        // キーボードが消えた後もレイアウトの追従が続くことがあるので、高さが増えるのを待つ
        let grew = NSPredicate { obj, _ in ((obj as? XCUIElement)?.frame.height ?? 0) > before.height }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: grew, object: d.terminal)], timeout: 5), .completed,
                       "ターミナルが広がらない")
        let after = d.terminal.frame
        XCTAssertLessThanOrEqual(after.maxY, hints.frame.minY, "閉じた後にターミナルがヒントのバーに重なっている")
        d.terminal.tap()
        XCTAssertTrue(waitKeyboard(shown: true), "タップでキーボードが出ない")
    }

    // UC-2: キーボードを閉じて広がった行数がコアに伝わる
    func testHideKeyboardIncreasesRows() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("clear; echo rows-$(stty size | cut -d' ' -f1)-end")
        // 打ったコマンドの行にも「-end」があるので、出力の行数が読めるまで待つ
        let measured = NSPredicate { obj, _ in self.rows(in: (obj as? XCUIElement)?.value as? String ?? "") != nil }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: measured, object: d.terminal)], timeout: 20), .completed)
        let before = rows(in: d.terminal.value as? String ?? "")
        XCTAssertNotNil(before)
        // 閉じるボタンを押すまでに XCUITest がアプリの落ち着きを待つので、遅い CI でも閉じた後に測れるよう長めに待つ
        d.type("sleep 10; clear; echo rows-$(stty size | cut -d' ' -f1)-end")
        d.app.buttons["key-hide-keyboard"].tap()
        let p = NSPredicate { obj, _ in
            let r = self.rows(in: (obj as? XCUIElement)?.value as? String ?? "")
            return r != nil && r! > before!
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: d.terminal)], timeout: 30), .completed,
                       "行数が増えない（閉じる前 \(before ?? -1)）")
    }

    // UC-2: Ctrl をオンにしたまま閉じると、また開いたときにはオフに戻っている
    func testHideKeyboardResetsCtrl() {
        d.start("INC-2041")
        d.showTerminal()
        XCTAssertTrue(waitKeyboard(shown: true))
        d.app.buttons["key-Ctrl"].tap()
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オン")
        d.app.buttons["key-hide-keyboard"].tap()
        XCTAssertTrue(waitKeyboard(shown: false))
        d.terminal.tap()
        XCTAssertTrue(waitKeyboard(shown: true))
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オフ")
    }

    private func waitKeyboard(shown: Bool, timeout: TimeInterval = 5) -> Bool {
        let p = NSPredicate(format: shown ? "count > 0" : "count == 0")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: d.app.keyboards)], timeout: timeout) == .completed
    }

    nonisolated private func rows(in text: String) -> Int? {
        guard let r = text.range(of: #"rows-(\d+)-end"#, options: .regularExpression) else { return nil }
        return Int(text[r].dropFirst(5).dropLast(4))
    }

    nonisolated private func cols(in text: String) -> Int? {
        guard let r = text.range(of: #"cols-(\d+)-end"#, options: .regularExpression) else { return nil }
        return Int(text[r].dropFirst(5).dropLast(4))
    }
}
