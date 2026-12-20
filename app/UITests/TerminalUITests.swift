import XCTest

/// PRD UC-2 のターミナルと補助バー・キーボードを、本物の Core で確かめる。
@MainActor
final class TerminalUITests: SessionTestCase {
    // UC-2: 打った文字と別の文字列になる出力で、ターミナルの入出力を確かめる
    func testTerminalRunsCommand() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("echo pk-$((40+2))")
        XCTAssertTrue(d.waitTerminal(contains: "pk-42"), "出力が出ない: \(d.terminal.value ?? "")")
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
}
