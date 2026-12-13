import XCTest

final class ZZProbeUITests: XCTestCase {
    func testFailsOnce() throws {
        let home = ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"] ?? NSTemporaryDirectory()
        let marker = URL(fileURLWithPath: home).appendingPathComponent(".pk-probe-failed-once")
        if FileManager.default.fileExists(atPath: marker.path) { return }
        try Data().write(to: marker)
        XCTFail("1 回目だけ失敗する（確認用）")
    }
}
