import XCTest
@testable import PocketKernelKit

/// 一覧の状態（PRD 5.5）と、保存ファイルの書き込み（docs/design.md 7 章）。
@MainActor
final class StateTests: XCTestCase {
    func testStatusOrderFollowsPRDTable() {
        let saved = SavedState(resolved: ["A", "B", "C"], interrupted: .init(ticket: "B", seed: 1))
        XCTAssertEqual(ticketStatus("A", activeTicket: "A", saved: saved), .active, "対応中は中断・解決済みより先")
        XCTAssertEqual(ticketStatus("B", activeTicket: nil, saved: saved), .interrupted, "中断は解決済みより先")
        XCTAssertEqual(ticketStatus("C", activeTicket: nil, saved: saved), .resolved)
        XCTAssertEqual(ticketStatus("D", activeTicket: nil, saved: saved), .new)
    }

    func testLaunchMovesActiveToInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(active: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.launched()
        XCTAssertEqual(readState(url), SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)))
    }

    func testStartedWritesActiveAndClearsSameInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.started(ticket: .init(id: "INC-2041", revision: 1), seed: 7)
        XCTAssertEqual(readState(url), SavedState(active: .init(ticket: "INC-2041", seed: 7, revision: 1)))
    }

    func testStartedKeepsOtherInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.started(ticket: .init(id: "INC-2087", revision: 1), seed: 9)
        XCTAssertEqual(readState(url)?.interrupted, .init(ticket: "INC-2041", seed: 7))
    }

    func testDiscardedAndDismissed() {
        let url = tempStateURL()
        writeState(SavedState(active: .init(ticket: "A", seed: 1), interrupted: .init(ticket: "B", seed: 2)), to: url)
        let store = StateStore(url: url)
        store.discarded()
        XCTAssertNil(readState(url)?.active)
        store.dismissedInterrupted()
        XCTAssertNil(readState(url)?.interrupted)
    }

    // MARK: 日ごとの解決の回数（PRD UC-9）

    private func tokyo() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }

    /// 2026-12-20 10:00（東京）
    private let day1 = Date(timeIntervalSince1970: 1_797_728_400)

    func testResolvedCountsTodayAndGiveUpDoesNot() {
        let url = tempStateURL()
        let store = StateStore(url: url, now: { self.day1 }, calendar: tokyo())
        store.finished(ticket: "A", resolved: true)
        store.finished(ticket: "B", resolved: false)
        XCTAssertEqual(readState(url)?.daily, ["2026-12-20": 1], "ギブアップは数えない")
    }

    func testResolvingAgainCountsAgain() {
        let url = tempStateURL()
        let store = StateStore(url: url, now: { self.day1 }, calendar: tokyo())
        store.finished(ticket: "A", resolved: true)
        store.finished(ticket: "A", resolved: true)
        XCTAssertEqual(readState(url)?.daily, ["2026-12-20": 2], "解き直しも数える")
        XCTAssertEqual(readState(url)?.resolved, ["A"], "解決済みの一覧は重ならない")
    }

    func testDayFollowsCalendarTimeZone() {
        // 2026-12-21 07:00（東京）は UTC ではまだ 12-20。日は端末のタイムゾーンで決める
        let earlyMorning = Date(timeIntervalSince1970: 1_797_804_000)
        let url = tempStateURL()
        StateStore(url: url, now: { earlyMorning }, calendar: tokyo()).finished(ticket: "A", resolved: true)
        XCTAssertEqual(readState(url)?.daily, ["2026-12-21": 1])
        // テストを走らせる機械のタイムゾーンによらず、渡したカレンダーで決まる
        var honolulu = Calendar(identifier: .gregorian)
        honolulu.timeZone = TimeZone(identifier: "Pacific/Honolulu")!
        XCTAssertEqual(DayKey(earlyMorning, calendar: honolulu).text, "2026-12-20")
        // 和暦のカレンダーでも、保存する文字列は西暦
        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(DayKey(earlyMorning, calendar: japanese).text, "2026-12-21")
    }

    func testOldFileWithoutDailyKeepsRecords() {
        let url = tempStateURL()
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = #"{"version":1,"resolved":["INC-2041"],"active":{"ticket":"INC-2033","seed":5},"interrupted":{"ticket":"INC-2087","seed":9}}"#
        try! Data(old.utf8).write(to: url)
        let state = StateStore(url: url).state
        XCTAssertEqual(state.resolved, ["INC-2041"])
        XCTAssertEqual(state.active, .init(ticket: "INC-2033", seed: 5))
        XCTAssertEqual(state.interrupted, .init(ticket: "INC-2087", seed: 9))
        XCTAssertEqual(state.daily, [:])
    }

    func testBrokenFileStartsEmpty() {
        let url = tempStateURL()
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("{".utf8).write(to: url)
        XCTAssertEqual(StateStore(url: url).state, SavedState())
    }
}
