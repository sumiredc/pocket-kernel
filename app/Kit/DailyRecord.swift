import Foundation

/// 暦日の文字列（`yyyy-MM-dd`）。端末の暦が和暦などでも、保存する文字列は西暦にそろえる。
/// 日の区切りは、渡したカレンダーのタイムゾーンで決める。
public struct DayKey: Hashable, Sendable {
    public let text: String

    public init(_ date: Date, calendar: Calendar) {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone
        let c = greg.dateComponents([.year, .month, .day], from: date)
        text = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}

/// 日ごとの解決の回数から、草の並びと連続日数を出す（PRD UC-9）。
public struct DailyRecord: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        public let date: Date
        public let key: String
        public let count: Int
        /// 今日より後の日（今週の残り）。マスを描かない
        public let future: Bool
        public var id: String { key }

        /// 色の濃さ。0 件・1 件・2 件・3 件以上の 4 段階
        public var level: Int { min(count, 3) }
    }

    /// 週ごとの列。各列は週の始まり（カレンダーの firstWeekday）から 7 日。最後の列が今週
    public let weeks: [[Day]]
    /// 今の連続日数。今日まだ解決していなくても、昨日まで続いていれば途切れていないと数える
    public let currentStreak: Int
    /// これまでの最長の連続日数
    public let longestStreak: Int
    /// 解決した回数の合計（解き直しも数える）
    public let total: Int

    /// counts は SavedState.daily。weekCount 週ぶんを、today を含む週まで並べる
    public init(counts: [String: Int], today: Date, calendar: Calendar, weekCount: Int = 53) {
        let todayStart = calendar.startOfDay(for: today)
        let weekday = calendar.component(.weekday, from: todayStart)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        let thisWeek = calendar.date(byAdding: .day, value: -offset, to: todayStart)!
        let first = calendar.date(byAdding: .day, value: -7 * (weekCount - 1), to: thisWeek)!
        weeks = (0..<weekCount).map { w in
            (0..<7).map { d in
                let date = calendar.date(byAdding: .day, value: w * 7 + d, to: first)!
                let key = DayKey(date, calendar: calendar).text
                return Day(date: date, key: key, count: counts[key] ?? 0, future: date > todayStart)
            }
        }
        total = counts.values.reduce(0, +)

        func has(_ date: Date) -> Bool { (counts[DayKey(date, calendar: calendar).text] ?? 0) > 0 }
        var day = has(todayStart) ? todayStart : calendar.date(byAdding: .day, value: -1, to: todayStart)!
        var current = 0
        while has(day) {
            current += 1
            day = calendar.date(byAdding: .day, value: -1, to: day)!
        }
        currentStreak = current

        // 最長は、記録のある日を古い順に並べ、暦の上で隣り合う日の続きを数える
        let dates = counts.filter { $0.value > 0 }.keys.sorted().compactMap { Self.date(from: $0, calendar: calendar) }
        var longest = 0, run = 0
        var prev: Date?
        for d in dates {
            if let p = prev, calendar.date(byAdding: .day, value: 1, to: p) == d { run += 1 } else { run = 1 }
            longest = max(longest, run)
            prev = d
        }
        longestStreak = max(longest, current)
    }

    private static func date(from key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = calendar.timeZone
        guard let d = greg.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        return calendar.startOfDay(for: d)
    }
}
