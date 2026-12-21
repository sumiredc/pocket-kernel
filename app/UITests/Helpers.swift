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

    /// リセットを確認して押し、終わるまで待つ（PRD UC-4）。「リセットしました」の知らせは 1.5 秒で消えるので待たない。
    /// リセットはコアを呼ぶ前にターミナルを消し、終わるとリセットのボタンが押せるように戻るので、その 2 つを順に待つ。
    /// mark はリセットの前にターミナルに出ていた文字列
    func resetAndWait(clearing mark: String) {
        app.buttons["reset"].tap()
        let confirm = app.alerts.buttons["リセット"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "リセットの確認が出ない")
        confirm.tap()
        let cleared = NSPredicate { obj, _ in !(((obj as? XCUIElement)?.value as? String ?? "").contains(mark)) }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: terminal)], timeout: 10), .completed,
                       "ターミナルの前の出力が消えない")
        // 失敗するとボタンは押せないまま失敗の確認が出るので、どちらかを待つ
        let failed = app.alerts["リセットできませんでした"]
        let done = NSPredicate { [app] _, _ in app.buttons["reset"].isEnabled || failed.exists }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: done, object: nil)], timeout: 60), .completed, "リセットが終わらない")
        XCTAssertFalse(failed.exists, "リセットに失敗した")
    }

    /// 解決の報告の判定を待つ。解決・差し戻し・確かめられない（採点の時間切れなど）のどれかが出るまで待ち、
    /// 期待と違えばその名前で落とす（どれも出ないまま待ち続けると、何が起きたか分からない）。
    /// 報告のシートは前の判定を、次の採点が始まるまで出したままにする。前の判定があるときは stale に渡し、
    /// それが消えて採点が始まってから数える（消える前に見ると、前の判定を今回のものと取り違える）
    func waitJudge(_ expected: String, stale: String? = nil, timeout: TimeInterval = 90) {
        let ids = ["result-resolved", "judge-rejected", "judge-unverified"]
        if let stale {
            let old = app.descendants(matching: .any)[stale].firstMatch
            let started = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: old)
            XCTAssertEqual(XCTWaiter().wait(for: [started], timeout: 30), .completed, "前の判定が消えない（採点が始まらない）")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let shown = ids.first(where: { app.descendants(matching: .any)[$0].firstMatch.exists }) {
                XCTAssertEqual(shown, expected, "判定が期待と違う")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("判定が出ない（\(ids.joined(separator: "・")) のどれも出ない）")
    }

    /// ターミナルを長押しして貼り、貼っただけでは実行されないことを確かめる。
    /// 貼った後に「 ; echo pasted-2 を出すコマンド」と改行を打つ。貼った行が実行されずに残っていれば 1 つのコマンドになって pasted-2 が出る。
    /// 貼った時点で実行されていれば、行頭の ; で構文の誤りになり出ない（時間で「起きないこと」を待たない）
    func pasteAndCheckNotRun(expect text: String) {
        terminal.press(forDuration: 1.0)
        let paste = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["ペースト", "Paste"])).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "ターミナルの長押しにペーストが無い")
        paste.tap()
        XCTAssertTrue(waitTerminal(contains: text), "貼った文字列が出ない: \(text)")
        app.typeText(" ; echo pasted-$((1+1))\n")
        XCTAssertTrue(waitTerminal(contains: "pasted-2"), "貼った時点で実行されている（続けて打ったコマンドと 1 つにならない）")
    }

    /// 「<コマンド> をコピー」のラベルからコマンドを取り出す
    func copied(by button: XCUIElement) -> String {
        let label = button.label
        XCTAssertTrue(label.hasSuffix(" をコピー"), "ラベルの形が違う: \(label)")
        return String(label.dropLast(" をコピー".count))
    }

    func status(_ id: String) -> String? {
        app.descendants(matching: .any)["status-\(id)"].firstMatch.value as? String
    }
}
