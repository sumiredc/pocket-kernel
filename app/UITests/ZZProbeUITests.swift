import XCTest

/// 一時: CI のやり直しの確認用（マージしない）
@MainActor
final class ZZProbeUITests: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    private func firstTime(_ name: String) -> Bool {
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSHomeDirectory()
        let mark = home + "/.pk-probe-" + name
        if FileManager.default.fileExists(atPath: mark) { return false }
        FileManager.default.createFile(atPath: mark, contents: nil)
        return true
    }

    func testFailsOnce() {
        if firstTime("assert") { XCTAssertTrue(d.app.staticTexts["no-such-element"].waitForExistence(timeout: 2), "1 回目だけ失敗する") }
    }
    func testCrashesOnce() {
        if firstTime("crash") { fatalError("1 回目だけ落とす") }
    }
}
