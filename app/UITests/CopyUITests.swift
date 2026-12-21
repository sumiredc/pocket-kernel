import XCTest

/// チケットのコマンドとパスのコピー（issue #62・#75、PRD UC-2・UC-3）。見本の INC-2041 は、ヒント 1 にコマンドが無く、ヒント 2 に 1 つある
@MainActor
final class CopyUITests: XCTestCase {
    var d: AppDriver!
    /// INC-2041 のヒント 2 のコマンド（出題で変わる）
    let hint2Commands = ["nginx -t", "ss -ltnp"]

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    func testHintCommandsCopyAndPasteWithoutRunning() {
        d.start("INC-2041")
        d.app.buttons["hints"].tap()
        let open = d.app.buttons["open-hint"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["hint-1"].waitForExistence(timeout: 10))
        XCTAssertEqual(copyButtons("copy-hint-1-").count, 0, "コマンドの無いヒント 1 にボタンがある")
        open.tap()
        let sheetButton = d.app.buttons["copy-hint-2-1"]
        XCTAssertTrue(sheetButton.waitForExistence(timeout: 10))
        let cmd = command(of: sheetButton)
        XCTAssertTrue(hint2Commands.contains(cmd), "ヒント 2 のボタンのラベルが違う: \(sheetButton.label)")
        XCTAssertFalse(d.app.descendants(matching: .any)["hint-2"].label.contains("`"), "ヒントにバッククォートが出ている")
        sheetButton.tap()
        XCTAssertTrue(toastShown(), "シートで「コピーしました」が出ない")

        d.app.swipeDown(velocity: .fast)
        let activityButton = d.app.buttons["copy-activity-hint-2-1"]
        XCTAssertTrue(activityButton.waitForExistence(timeout: 10))
        XCTAssertEqual(command(of: activityButton), cmd)
        for e in d.app.descendants(matching: .any).matching(identifier: "activity-hint").allElementsBoundByIndex {
            XCTAssertFalse(e.label.contains("`"), "アクティビティのヒントにバッククォートが出ている: \(e.label)")
        }
        // シートの「コピーしました」が消えるのを待ってから、チケット側でも出ることを見る
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: toast)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed)
        activityButton.tap()
        XCTAssertTrue(toastShown(), "チケット側で「コピーしました」が出ない")

        // 貼るのはアプリ自身なので、iOS の貼り付けの許可は出ない
        d.showTerminal()
        d.terminal.press(forDuration: 1.0)
        let paste = pasteItem()
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "ターミナルの長押しにペーストが無い")
        paste.tap()
        XCTAssertTrue(d.waitTerminal(contains: cmd, timeout: 5), "貼ったコマンドが出ない")
        sleep(3)
        let screen = (d.terminal.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(screen.hasSuffix(cmd), "貼った後に実行されている（最後の行がコマンドで終わらない）: \(screen.suffix(200))")
    }

    /// 囲んでいないパスもコピーできる（issue #75）。見本の INC-2087 の内容は、地の文に /var/log/app/app.log と /etc/app/app.conf がある
    func testPlainPathInSymptomCopiesAndPastes() {
        XCTFail("一時: CI のやり直しと成果物を確かめるため、わざと失敗させる（マージしない）")
        d.start("INC-2087")
        let button = d.app.buttons["copy-symptom-1"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        let path = command(of: button)
        XCTAssertEqual(path, "/var/log/app/app.log")
        XCTAssertEqual(command(of: d.app.buttons["copy-symptom-2"]), "/etc/app/app.conf", "句点を含まない")
        button.tap()
        XCTAssertTrue(toastShown(), "「コピーしました」が出ない")
        d.showTerminal()
        d.terminal.press(forDuration: 1.0)
        let paste = pasteItem()
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "ターミナルの長押しにペーストが無い")
        paste.tap()
        XCTAssertTrue(d.waitTerminal(contains: path, timeout: 5), "貼ったパスが出ない")
    }

    // 識別子 toast はリセットの知らせと同じなので、文でも見分ける
    private var toast: XCUIElement {
        d.app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'toast' AND label == 'コピーしました'")).firstMatch
    }

    /// 「コピーしました」は短い間しか出ない。waitForExistence は最初の確認まで約 1 秒空くので、まず今あるかを見る
    private func toastShown() -> Bool {
        toast.exists || toast.waitForExistence(timeout: 2)
    }

    private func copyButtons(_ prefix: String) -> [XCUIElement] {
        d.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
    }

    /// 「<コマンド> をコピー」のラベルからコマンドを取り出す
    private func command(of button: XCUIElement) -> String {
        let label = button.label
        XCTAssertTrue(label.hasSuffix(" をコピー"), "ラベルの形が違う: \(label)")
        return String(label.dropLast(" をコピー".count))
    }

    /// シミュレータの言語で名前が変わるので、両方で探す
    private func pasteItem() -> XCUIElement {
        let p = NSPredicate(format: "label IN %@", ["ペースト", "Paste"])
        return d.app.descendants(matching: .any).matching(p).firstMatch
    }
}
