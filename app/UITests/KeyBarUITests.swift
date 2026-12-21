import XCTest

/// ターミナルの補助バーとキーボード（PRD UC-2）。入出力そのものは Go のテスト（TestShellEchoAndResize）と、ほかの UI テストの echo で確かめる
@MainActor
final class KeyBarUITests: SessionTestCase {
    func testKeyBarAndKeyboard() {
        d.start("INC-2041")
        d.showTerminal()
        XCTAssertTrue(waitKeyboard(shown: true), "最初にキーボードが出ていない")

        // ↑ で前のコマンドが出る
        d.type("echo up-$((5+5))")
        XCTAssertTrue(d.waitTerminal(contains: "up-10"))
        d.app.buttons["key-↑"].tap()
        d.app.typeText("\n")
        let twice = NSPredicate { obj, _ in
            ((obj as? XCUIElement)?.value as? String ?? "").components(separatedBy: "up-10").count - 1 >= 2
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: twice, object: d.terminal)], timeout: 10), .completed,
                       "↑ で前のコマンドが出ない")

        // Ctrl はソフトウェアキーボードの次の 1 文字に効き、その後は戻る
        d.type("sleep 30; echo slept-$((2*3))")
        d.app.buttons["key-Ctrl"].tap()
        d.app.typeText("c")
        d.type("echo after-$((2*4))")
        XCTAssertTrue(d.waitTerminal(contains: "after-8", timeout: 10), "Ctrl+C で sleep が止まっていない")
        XCTAssertFalse((d.terminal.value as? String ?? "").contains("slept-6"))
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オフ", "Ctrl は 1 文字の後に戻る")

        // 閉じるボタンでキーボードを閉じると、ターミナルが下まで広がる。Ctrl をオンにしたまま閉じても、また開いたときはオフ
        d.app.buttons["key-Ctrl"].tap()
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オン")
        let hints = d.app.buttons["hints"]
        let before = d.terminal.frame
        XCTAssertLessThanOrEqual(before.maxY, hints.frame.minY, "閉じる前からターミナルがヒントのバーに重なっている")
        d.app.buttons["key-hide-keyboard"].tap()
        XCTAssertTrue(waitKeyboard(shown: false), "キーボードが閉じない")
        // キーボードが消えた後もレイアウトの追従が続くことがあるので、高さが増えるのを待つ
        let grew = NSPredicate { obj, _ in ((obj as? XCUIElement)?.frame.height ?? 0) > before.height }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: grew, object: d.terminal)], timeout: 5), .completed,
                       "ターミナルが広がらない")
        XCTAssertLessThanOrEqual(d.terminal.frame.maxY, hints.frame.minY, "閉じた後にターミナルがヒントのバーに重なっている")
        // タップでまた出る
        d.terminal.tap()
        XCTAssertTrue(waitKeyboard(shown: true), "タップでキーボードが出ない")
        XCTAssertEqual(d.app.buttons["key-Ctrl"].value as? String, "オフ", "閉じると Ctrl はオフに戻る")
    }
}
