import XCTest

/// PRD UC-1・UC-2 の、チケットを開く・選ぶ・破棄・中断のフローを、本物の Core と見本のチケットで確かめる。
@MainActor
final class SessionUITests: SessionTestCase {
    // UC-1: 選ぶと対応画面がチケット側で開く
    func testSelectOpensTicketSide() {
        d.start("INC-2041")
        XCTAssertTrue(d.app.descendants(matching: .any)["symptom"].firstMatch.waitForExistence(timeout: 5))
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
}
