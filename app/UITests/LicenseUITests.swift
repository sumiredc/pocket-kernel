import XCTest

/// ライセンスの画面（PRD 3 章「ライセンスの表示」）。CI では licenses.json を同梱してから走る。
@MainActor
final class LicenseUITests: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    func testAppLicenseShowsTextAndReleaseSource() {
        let app = d.app
        XCTAssertTrue(app.navigationBars.buttons["daily-record"].exists, "ツールバーの項目を探せている")
        XCTAssertFalse(app.navigationBars.buttons["licenses"].exists, "ツールバーには置かない")
        // 一覧の最後にあるので、出るまで下へ送る
        let licenses = app.buttons["licenses"]
        for _ in 0..<5 where !licenses.isHittable { app.swipeUp() }
        XCTAssertTrue(licenses.isHittable, "一覧の最後にライセンスの行が出ない")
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
