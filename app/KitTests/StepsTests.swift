import XCTest
@testable import PocketKernelKit

/// 模範手順の分け方（issue #76、PRD UC-6）
final class StepsTests: XCTestCase {
    func testNumberedLines() {
        XCTAssertEqual(Step.parse("1. `df -h` で見る\n2. `du -sh` と比べる\n"), [
            Step(number: "1", text: "`df -h` で見る"),
            Step(number: "2", text: "`du -sh` と比べる"),
        ])
    }

    func testUnnumberedLineContinuesPrevious() {
        XCTAssertEqual(Step.parse("1. 見る\n   続きの行\n10. 最後"), [
            Step(number: "1", text: "見る\n続きの行"),
            Step(number: "10", text: "最後"),
        ])
    }

    func testLeadingUnnumberedAndBlankLines() {
        XCTAssertEqual(Step.parse("まず確認する\n\n1. 見る\n\n2. 直す"), [
            Step(number: nil, text: "まず確認する"),
            Step(number: "1", text: "見る"),
            Step(number: "2", text: "直す"),
        ])
    }

    func testDecimalIsNotNumber() {
        XCTAssertEqual(Step.parse("1.5 秒待つ"), [Step(number: nil, text: "1.5 秒待つ")])
    }

    func testEmptyIsNoSteps() {
        XCTAssertEqual(Step.parse(""), [])
    }
}
