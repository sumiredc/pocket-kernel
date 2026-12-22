import XCTest

/// 一覧と起動前の画面からの流れ（PRD UC-1・UC-2）と、ライセンスの画面（3 章）。本物の Core と見本のチケットで確かめる。
@MainActor
final class ListFlowUITests: SessionTestCase {
    func testPreviewStartBackAndDiscard() {
        // UC-2: チケットを開いただけでは起動せず、内容を読んでから「対応を開始」で起動する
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

        // UC-2: 開始すると対応画面がターミナル側で開く。一覧に戻っても環境は残り、対応中の行から同じ対応に、ターミナル側で戻れる
        d.start("INC-2041")
        d.assertOpenedOnTerminal()
        d.app.typeText("echo started-$((1+1))\n")
        XCTAssertTrue(d.waitTerminal(contains: "started-2"))
        d.backToList()
        XCTAssertTrue(waitKeyboard(shown: false), "一覧に戻ってもキーボードが残っている")
        XCTAssertEqual(d.status("INC-2041"), "対応中")
        let resume = d.app.buttons["resume-active"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        resume.tap()
        XCTAssertTrue(d.app.navigationBars["INC-2041"].waitForExistence(timeout: 10))
        d.assertOpenedOnTerminal()
        XCTAssertTrue(d.waitTerminal(contains: "started-2"), "同じ環境のターミナルに戻っていない")
        // タブでチケット側に移ると内容が出る（アクティビティは CopyUITests と ResolveUITests が見る）
        d.showTicket()
        XCTAssertTrue(d.app.descendants(matching: .any)["symptom"].firstMatch.waitForExistence(timeout: 5), "チケット側に内容が出ない")
        // UC-2: ターミナルのタブに移るたびに、キーボードは出た状態で始まる
        XCTAssertTrue(waitKeyboard(shown: false), "チケット側でキーボードが残っている")
        d.showTerminal()
        XCTAssertTrue(waitKeyboard(shown: true), "ターミナルのタブに移ってもキーボードが出ない")
        d.backToList()

        // 起動前の画面でも、地の文の絶対パスにコピーのボタンが付き、句点を含まない（見本の INC-2087 の内容）。
        // コピーと貼り付けの仕組みは CopyUITests で確かめる
        d.openPreview("INC-2087")
        let path1 = d.app.buttons["copy-symptom-1"]
        XCTAssertTrue(path1.waitForExistence(timeout: 10))
        XCTAssertEqual(d.copied(by: path1), "/var/log/app/app.log")
        XCTAssertEqual(d.copied(by: d.app.buttons["copy-symptom-2"]), "/etc/app/app.conf", "句点を含まない")

        // UC-2 例外フロー: 対応中に別のチケットを開くのは確認なしで、「対応を開始」で破棄を確認する
        d.app.buttons["start-session"].tap()
        let discard = d.app.alerts.buttons["破棄して開始"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        d.app.alerts.buttons["キャンセル"].tap()
        XCTAssertTrue(d.app.buttons["start-session"].waitForExistence(timeout: 5), "キャンセルなら起動前の画面のまま")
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

        checkLowStorage()
        checkLicense()
    }

    /// 端末の空きが少ないと、環境を起動する前に確認を出し、「やめる」なら何も起動しない（PocketKernelKit の StorageCheck）。
    /// VM を起動しないので、このテストの時間はほとんど増えない
    private func checkLowStorage() {
        d.app.terminate()
        d.launch(extra: ["-pk-free-bytes", "0"])
        XCTAssertEqual(d.status("INC-2087"), "中断", "終了した対応は中断になる")
        let alert = d.app.alerts["端末の空きが少なくなっています"]

        // 起動前の画面の「対応を開始」
        d.openPreview("INC-2041")
        d.app.buttons["start-session"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "空きが少ないのに確認が出ない")
        alert.buttons["やめる"].tap()
        let start = d.app.buttons["start-session"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "やめたら起動前の画面に残る")
        // 起動の途中はボタンが押せなくなる（isBusy）。時間に頼らずに、起動していないことを確かめる
        XCTAssertTrue(start.isEnabled, "やめたのに起動した")
        XCTAssertFalse(d.app.buttons["reset"].exists, "やめたのに起動した")
        d.backToList()

        // 中断の行の「再開」
        let restart = d.app.buttons["restart-interrupted"]
        XCTAssertTrue(restart.waitForExistence(timeout: 10))
        restart.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "再開でも確認が出る")
        alert.buttons["やめる"].tap()
        XCTAssertFalse(alert.waitForExistence(timeout: 2))
        XCTAssertTrue(restart.isEnabled, "やめたのに起動した（起動の途中は一覧のボタンが押せない）")
        XCTAssertFalse(d.app.buttons["reset"].exists, "やめたのに起動した")
        XCTAssertEqual(d.status("INC-2087"), "中断")
    }

    /// ライセンスの画面（PRD 3 章）。一覧の最後の行から開き、ツールバーには置かない。CI では licenses.json を同梱してから走る
    private func checkLicense() {
        let app = d.app
        XCTAssertTrue(app.navigationBars.buttons["daily-record"].exists, "ツールバーの項目を探せている")
        XCTAssertFalse(app.navigationBars.buttons["licenses"].exists, "ツールバーには置かない")
        let licenses = app.buttons["licenses"]
        for _ in 0..<5 where !licenses.isHittable { app.swipeUp() }
        XCTAssertTrue(licenses.isHittable, "一覧の最後にライセンスの行が出ない")
        // 審査ガイドライン 5.1.1(i): アプリの中からポリシーを開ける。開くと Safari に移るので、押さずに行と行き先を確かめる
        for id in ["privacy-policy", "support"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.exists, "一覧の最後に \(id) の行が無い")
        }
        licenses.tap()
        XCTAssertTrue(app.navigationBars["ライセンス"].waitForExistence(timeout: 10))
        let row = app.buttons["license-app/pocket-kernel"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.navigationBars["pocket-kernel"].waitForExistence(timeout: 10))
        let text = app.staticTexts.matching(identifier: "license-text").firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        XCTAssertTrue(text.label.contains("GNU GENERAL PUBLIC LICENSE"), "GPLv2 の文が出ない: \(text.label.prefix(80))")
        XCTAssertTrue(text.label.contains("Version 2, June 1991"))
        // ソースは、このアプリの版とビルド番号のリリース（project.yml の MARKETING_VERSION と CURRENT_PROJECT_VERSION）。
        // テストのバンドルも同じプロジェクトの設定で版を持つので、そこから組み立てる（版を上げるたびに直さずに済む）
        let info = Bundle(for: Self.self).infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        // Link は OS の版によって button にも link にもなるので、種類を問わずに探す
        let source = app.descendants(matching: .any)["license-source"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        XCTAssertEqual(source.label, "https://github.com/sumiredc/pocket-kernel/releases/tag/v\(version)-\(build)")
    }
}
