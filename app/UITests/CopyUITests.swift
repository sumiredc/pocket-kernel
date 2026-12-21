import UIKit
import XCTest

/// ヒントのコマンドのコピー（PRD UC-2・UC-3）。見本の INC-2041 は、ヒント 1 にコマンドが無く、ヒント 2 に 1 つある
@MainActor
final class CopyUITests: XCTestCase {
    var d: AppDriver!
    /// INC-2041 のヒント 2 のコマンド（出題で変わる）
    let hint2Commands = ["nginx -t", "ss -ltnp"]

    override func setUp() async throws {
        continueAfterFailure = false
        // シミュレータのクリップボードに前のテストの文字列が残っていると、コピーが効かなくても貼れてしまう
        UIPasteboard.general.string = ""
        d = AppDriver()
        d.launch()
    }

    // UC-3: ヒントを開くと開いた数が増えてアクティビティに残り、コマンドをコピーして貼れる。貼っただけでは実行されない
    func testHintCommandsCopyAndPasteWithoutRunning() {
        d.start("INC-2041")
        let hints = d.app.buttons["hints"]
        XCTAssertTrue(hints.label.hasPrefix("ヒント 0/"), hints.label)
        hints.tap()
        let open = d.app.buttons["open-hint"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(d.app.descendants(matching: .any)["hint-1"].waitForExistence(timeout: 10))
        XCTAssertEqual(d.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'copy-hint-1-'")).count, 0,
                       "コマンドの無いヒント 1 にボタンがある")
        XCTAssertTrue(open.isHittable)
        open.tap()
        let sheetButton = d.app.buttons["copy-hint-2-1"]
        XCTAssertTrue(sheetButton.waitForExistence(timeout: 10))
        let cmd = d.copied(by: sheetButton)
        XCTAssertTrue(hint2Commands.contains(cmd), "ヒント 2 のボタンのラベルが違う: \(sheetButton.label)")
        XCTAssertFalse(d.app.descendants(matching: .any)["hint-2"].label.contains("`"), "ヒントにバッククォートが出ている")
        sheetButton.tap()

        d.app.swipeDown(velocity: .fast)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: open)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "ヒントのシートが閉じない")
        XCTAssertTrue(hints.label.hasPrefix("ヒント 2/"), hints.label)
        // アクティビティにも同じコマンドのボタンが出る（同じ部品なので、コピーと貼り付けはシートのボタンで確かめる）。
        // アクティビティはチケット側にあるので、タブで移る
        d.showTicket()
        let activityButton = d.app.buttons["copy-activity-hint-2-1"]
        XCTAssertTrue(activityButton.waitForExistence(timeout: 10))
        XCTAssertEqual(d.copied(by: activityButton), cmd)
        for e in d.app.descendants(matching: .any).matching(identifier: "activity-hint").allElementsBoundByIndex {
            XCTAssertFalse(e.label.contains("`"), "アクティビティのヒントにバッククォートが出ている: \(e.label)")
        }

        // 貼るのはアプリ自身なので、iOS の貼り付けの許可は出ない
        d.showTerminal()
        d.pasteAndCheckNotRun(expect: cmd)
    }
}
