import XCTest

/// 本物の Core で動かすアプリ。テストごとに空の保存ファイルで始める。
@MainActor
final class AppDriver {
    let app = XCUIApplication()
    let stateDir = "uitest-\(UUID().uuidString)"

    /// 同じテストの中で終了と起動をまたぐときは、同じ置き場所を使う
    func launch() {
        // 回転のテストの後も縦で始める（向きはテストをまたいで残る）
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-pk-state-dir", stateDir]
        app.launch()
        XCTAssertTrue(app.navigationBars["チケット"].waitForExistence(timeout: 30), "一覧が出ない")
    }

    func ticket(_ id: String) -> XCUIElement { app.buttons["ticket-\(id)"] }

    /// 一覧からチケットを選び、対応画面が出るまで待つ
    /// 一覧でチケットを開き、起動前の画面で「対応を開始」を押して、起動が終わるまで待つ（PRD UC-2）
    func start(_ id: String) {
        openPreview(id)
        app.buttons["start-session"].tap()
        XCTAssertTrue(app.buttons["reset"].waitForExistence(timeout: 60), "起動が終わらない（対応画面のリセットが出ない）")
    }

    /// 一覧でチケットを開き、起動前の画面が出るまで待つ
    func openPreview(_ id: String) {
        let row = ticket(id)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["start-session"].waitForExistence(timeout: 10), "起動前の画面が出ない")
        XCTAssertTrue(app.navigationBars[id].exists)
    }

    var terminal: XCUIElement { app.textViews["terminal-view"] }

    func showTerminal() {
        app.segmentedControls["session-tabs"].buttons.element(boundBy: 1).tap()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
    }

    func showTicket() {
        app.segmentedControls["session-tabs"].buttons.element(boundBy: 0).tap()
    }

    /// ターミナルに 1 行打つ
    func type(_ line: String) {
        terminal.tap()
        app.typeText(line + "\n")
    }

    /// ターミナルの画面に text が出るまで待つ
    @discardableResult
    func waitTerminal(contains text: String, timeout: TimeInterval = 20) -> Bool {
        let p = NSPredicate(format: "value CONTAINS %@", text)
        let e = XCTNSPredicateExpectation(predicate: p, object: terminal)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }

    func backToList() {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["チケット"].waitForExistence(timeout: 10))
    }

    /// seed で決まる内容の指紋。症状の文と、報告の選択肢の並び順。
    /// 症状だけだと別の seed でも一致しうる（INC-2041 はポートが 4 通り）ので、並び順も合わせて比べる
    func contentFingerprint() -> String {
        showTicket()
        let symptom = app.descendants(matching: .any)["symptom"].firstMatch
        XCTAssertTrue(symptom.waitForExistence(timeout: 10))
        let text = symptom.label
        app.buttons["report"].tap()
        XCTAssertTrue(app.buttons["submit-report"].waitForExistence(timeout: 5))
        let order = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cause-'"))
            .allElementsBoundByIndex.map(\.identifier)
        app.swipeDown(velocity: .fast)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["submit-report"])
        XCTAssertEqual(XCTWaiter().wait(for: [closed], timeout: 5), .completed, "報告のシートが閉じない")
        return text + "|" + order.joined(separator: ",")
    }

    func status(_ id: String) -> String? {
        app.descendants(matching: .any)["status-\(id)"].firstMatch.value as? String
    }
}
