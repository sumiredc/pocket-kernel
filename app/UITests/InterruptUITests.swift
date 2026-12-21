import XCTest

/// 中断（PRD UC-1 代替フロー・4 章）: 対応中にアプリが終了すると中断になり、一覧の上部から始め直せる（ターミナル側で開く）。
/// 同じ出題で始め直すことは、単体テスト（AppModelTests の testLaunchWithActiveShowsInterruptedAndRestartUsesSameSeed）と
/// Go のテスト（TestInstantiateIsDeterministic）が確かめる
@MainActor
final class InterruptUITests: SessionTestCase {
    func testTerminateMakesInterruptedAndRestarts() {
        d.start("INC-2041")
        d.app.terminate()
        d.launch()
        XCTAssertEqual(d.status("INC-2041"), "中断")
        let restart = d.app.buttons["restart-interrupted"]
        XCTAssertTrue(restart.waitForExistence(timeout: 10))
        restart.tap()
        XCTAssertTrue(d.app.navigationBars["INC-2041"].waitForExistence(timeout: 60))
        XCTAssertTrue(d.app.buttons["reset"].waitForExistence(timeout: 60), "起動が終わらない")
        d.assertOpenedOnTerminal()
    }
}
