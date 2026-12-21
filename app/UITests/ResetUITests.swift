import XCTest

/// リセット（PRD UC-4）と停止からの復帰。リセットで記録が消えることは単体テスト（ReportTests）が確かめる
@MainActor
final class ResetUITests: SessionTestCase {
    func testPoweroffThenResetRestoresInitialState() {
        d.start("INC-2041")
        d.showTerminal()
        d.type("touch /root/pkmark; echo made-$((1+1))")
        XCTAssertTrue(d.waitTerminal(contains: "made-2"))
        // 停止: poweroff -f で止まったことを知らせる
        d.type("poweroff -f")
        XCTAssertTrue(d.app.descendants(matching: .any)["machine-stopped"].firstMatch.waitForExistence(timeout: 30))
        // UC-4: リセットで開始直後に戻る。ターミナルは新しいセッションになり、前に作ったファイルは無い
        d.resetAndWait(clearing: "made-2")
        XCTAssertFalse(d.app.descendants(matching: .any)["machine-stopped"].firstMatch.exists)
        d.type("test -e /root/pkmark; echo rc-$?")
        XCTAssertTrue(d.waitTerminal(contains: "rc-1"), "リセット前に作ったファイルが残っている")
    }
}

let brokenOnPurpose: Int = "x"
