import XCTest

/// ターミナルの大きさ（PRD UC-2）: キーボードを閉じると行が増え、回転すると桁が変わり、それがゲストに伝わる。
/// ゲストで大きさを 1 秒ごとに同じ行へ書き直し、変わるまで待つ（閉じた後や回転の後に打ち直さずに測れる）。
/// ループはテストが終わるまで回る（アプリごと止まる）ので、テストの側に見えない締め切りを作らない
@MainActor
final class TerminalSizeUITests: SessionTestCase {
    func testHideKeyboardAndRotationResizeTerminal() {
        d.start("INC-2041")
        d.showTerminal()
        d.type(#"clear; while :; do printf '\rrows-%s-end cols-%s-end ' $(stty size); sleep 1; done"#)
        let measured = NSPredicate { obj, _ in
            let v = (obj as? XCUIElement)?.value as? String ?? ""
            return self.rows(in: v) != nil && self.cols(in: v) != nil
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: measured, object: d.terminal)], timeout: 20), .completed,
                       "大きさが出ない")
        let value = d.terminal.value as? String ?? ""
        let rowsBefore = rows(in: value)!
        let colsBefore = cols(in: value)!

        d.app.buttons["key-hide-keyboard"].tap()
        let moreRows = NSPredicate { obj, _ in (self.rows(in: (obj as? XCUIElement)?.value as? String ?? "") ?? 0) > rowsBefore }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: moreRows, object: d.terminal)], timeout: 20), .completed,
                       "キーボードを閉じても行数が増えない（閉じる前 \(rowsBefore)）")

        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let otherCols = NSPredicate { obj, _ in
            let c = self.cols(in: (obj as? XCUIElement)?.value as? String ?? "")
            return c != nil && c != colsBefore
        }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: otherCols, object: d.terminal)], timeout: 20), .completed,
                       "回転しても桁数が変わらない（回転前 \(colsBefore)）")
    }
}
