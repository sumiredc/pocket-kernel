import XCTest
@testable import PocketKernelKit

/// 一覧の切り替え・絞り込み・検索・並べ替え（PRD UC-1、4 章）。
final class ListFilterTests: XCTestCase {
    let tickets = Fixtures.tickets
    let status: (String) -> TicketStatus = { $0 == "INC-2087" ? .resolved : .new }

    func ids(_ f: ListFilter) -> [String] { f.apply(tickets, status: status).map(\.id) }

    func testDefaultIsOpenNoConditionsNewest() {
        let f = ListFilter()
        XCTAssertEqual(f.scope, .open)
        XCTAssertNil(f.difficulty)
        XCTAssertNil(f.genre)
        XCTAssertEqual(f.query, "")
        XCTAssertEqual(f.sort, .newest)
    }

    func testScopeAndCounts() {
        var f = ListFilter()
        XCTAssertEqual(ids(f), ["INC-2041", "INC-2113"])
        f.scope = .resolved
        XCTAssertEqual(ids(f), ["INC-2087"])
        f.scope = .all
        XCTAssertEqual(ids(f).count, 3)
        XCTAssertEqual(ListFilter.counts(tickets, status: status), [.open: 2, .resolved: 1, .all: 3])
    }

    func testDifficultyAndGenre() {
        var f = ListFilter()
        f.scope = .all
        f.difficulty = .hard
        XCTAssertEqual(ids(f), ["INC-2113"])
        XCTAssertEqual(f.activeConditionCount, 1)
        f.difficulty = nil
        f.genre = .network
        XCTAssertEqual(ids(f), ["INC-2087"])
    }

    func testSearchMatchesIdTitleHostReporter() {
        var f = ListFilter()
        f.scope = .all
        for (q, want) in [("2041", "INC-2041"), ("ディスク", "INC-2113"), ("APP-01", "INC-2087"), ("佐藤", "INC-2087")] {
            f.query = q
            XCTAssertEqual(ids(f), [want], q)
        }
        f.query = "存在しない"
        XCTAssertEqual(ids(f), [])
    }

    func testSortNewestThenDifficultyWithIdTieBreak() {
        var t = tickets
        t.append(.init(id: "INC-2000", title: "x", source: "alert", reporter: "r", host: "h",
                       receivedMinutes: 12, difficulty: .hard, genre: "log", targetMinutes: [1, 2]))
        // 番号は小さいが受付が古い。難易度順では、同じ難易度の中は受付の新しい順、その次に番号の順（モックと同じ）
        t.append(.init(id: "INC-1000", title: "y", source: "alert", reporter: "r", host: "h",
                       receivedMinutes: 90, difficulty: .hard, genre: "log", targetMinutes: [1, 2]))
        var f = ListFilter()
        f.scope = .all
        XCTAssertEqual(f.apply(t) { _ in .new }.map(\.id), ["INC-2000", "INC-2041", "INC-2087", "INC-2113", "INC-1000"])
        f.sort = .difficulty
        XCTAssertEqual(f.apply(t) { _ in .new }.map(\.id), ["INC-2041", "INC-2087", "INC-2000", "INC-2113", "INC-1000"])
    }

    func testKeyBarBytes() {
        XCTAssertEqual(BarKey.esc.bytes, [0x1b])
        XCTAssertEqual(BarKey.tab.bytes, [0x09])
        XCTAssertEqual(BarKey.ctrlC.bytes, [0x03])
        XCTAssertEqual(BarKey.pipe.bytes, [0x7c])
        XCTAssertEqual(BarKey.slash.bytes, [0x2f])
        XCTAssertEqual(BarKey.tilde.bytes, [0x7e])
        XCTAssertEqual(BarKey.dash.bytes, [0x2d])
        XCTAssertEqual(BarKey.greater.bytes, [0x3e])
        XCTAssertEqual(BarKey.star.bytes, [0x2a])
        XCTAssertNil(BarKey.ctrl.bytes, "Ctrl は SwiftTerm で次の 1 文字に効かせる")
        XCTAssertNil(BarKey.up.bytes, "矢印は端末のカーソルキーのモードで列が変わるので SwiftTerm に任せる")
    }
}
