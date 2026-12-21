import XCTest

/// 対応画面の UI テストの共通の準備と道具。テストは持たない。CI でクラスごとに組へ振り分けられるよう（scripts/ui-test-shards.sh）、内容ごとにクラスを分けている。
@MainActor
class SessionTestCase: XCTestCase {
    var d: AppDriver!

    override func setUp() async throws {
        continueAfterFailure = false
        d = AppDriver()
        d.launch()
    }

    /// 長押しで出る名前。押せない項目として出るので、同じ名前のボタンそのものと区別できる
    func menuItem(_ name: String) -> XCUIElement {
        d.app.buttons.matching(NSPredicate(format: "label == %@ AND enabled == false", name)).firstMatch
    }

    func waitKeyboard(shown: Bool, timeout: TimeInterval = 5) -> Bool {
        let p = NSPredicate(format: shown ? "count > 0" : "count == 0")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: d.app.keyboards)], timeout: timeout) == .completed
    }

    nonisolated func rows(in text: String) -> Int? {
        guard let r = text.range(of: #"rows-(\d+)-end"#, options: .regularExpression) else { return nil }
        return Int(text[r].dropFirst(5).dropLast(4))
    }

    nonisolated func cols(in text: String) -> Int? {
        guard let r = text.range(of: #"cols-(\d+)-end"#, options: .regularExpression) else { return nil }
        return Int(text[r].dropFirst(5).dropLast(4))
    }
}
