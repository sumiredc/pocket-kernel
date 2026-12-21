import XCTest
@testable import PocketKernelKit

/// 草の並びと連続日数（PRD UC-9）。
final class DailyRecordTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        c.firstWeekday = 1 // 日曜
        return c
    }()

    /// 2026-12-20（日）12:00（東京）
    private func day(_ d: Int) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 12))!
    }

    // UC-9 代替フロー: 記録が無ければ連続・最長・合計は 0 で、どのマスも色が付かない
    func testEmptyRecordIsZero() {
        let r = DailyRecord(counts: [:], today: day(20), calendar: cal)
        XCTAssertEqual(r.currentStreak, 0)
        XCTAssertEqual(r.longestStreak, 0)
        XCTAssertEqual(r.total, 0)
        XCTAssertEqual(r.weeks.flatMap { $0 }.map(\.level).max(), 0)
    }

    func testStreakIncludesToday() {
        let r = DailyRecord(counts: ["2026-12-18": 1, "2026-12-19": 2, "2026-12-20": 1], today: day(20), calendar: cal)
        XCTAssertEqual(r.currentStreak, 3)
    }

    func testStreakNotBrokenWhenOnlyTodayIsMissing() {
        let r = DailyRecord(counts: ["2026-12-18": 1, "2026-12-19": 1], today: day(20), calendar: cal)
        XCTAssertEqual(r.currentStreak, 2, "今日の分はまだ間に合う")
    }

    func testStreakBrokenWhenYesterdayIsMissing() {
        let r = DailyRecord(counts: ["2026-12-17": 1, "2026-12-18": 1], today: day(20), calendar: cal)
        XCTAssertEqual(r.currentStreak, 0)
        XCTAssertEqual(r.longestStreak, 2)
    }

    func testLongestStreakAcrossMonthAndTotal() {
        let counts = ["2026-11-29": 1, "2026-11-30": 1, "2026-12-01": 3, "2026-12-02": 1, "2026-12-10": 1, "2026-12-20": 1]
        let r = DailyRecord(counts: counts, today: day(20), calendar: cal)
        XCTAssertEqual(r.longestStreak, 4, "月をまたいでも続く")
        XCTAssertEqual(r.currentStreak, 1)
        XCTAssertEqual(r.total, 8, "解決した回数は件数の合計")
    }

    func testStreakAcrossDaylightSavingChange() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let today = ny.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12))!
        let r = DailyRecord(counts: ["2026-03-07": 1, "2026-03-08": 1, "2026-03-09": 1], today: today, calendar: ny)
        XCTAssertEqual(r.currentStreak, 3, "夏時間の切り替え（3 月 8 日）をまたいでも続く")
        XCTAssertEqual(r.longestStreak, 3)
    }

    func testWeeksEndWithThisWeekAndFollowFirstWeekday() {
        let r = DailyRecord(counts: ["2026-12-20": 4], today: day(22), calendar: cal, weekCount: 2)
        XCTAssertEqual(r.weeks.count, 2)
        let thisWeek = r.weeks[1]
        XCTAssertEqual(thisWeek.first?.key, "2026-12-20", "日曜始まり")
        XCTAssertEqual(thisWeek[0].level, 3, "3 件以上は同じ濃さ")
        XCTAssertEqual(thisWeek.filter(\.future).map(\.key), ["2026-12-23", "2026-12-24", "2026-12-25", "2026-12-26"])

        var monday = cal
        monday.firstWeekday = 2
        XCTAssertEqual(DailyRecord(counts: [:], today: day(22), calendar: monday, weekCount: 1).weeks[0].first?.key, "2026-12-21")
    }
}
