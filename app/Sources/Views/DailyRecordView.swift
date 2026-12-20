import PocketKernelKit
import SwiftUI

/// 日ごとに解決した回数の草と、連続日数（PRD UC-9）。
struct DailyRecordView: View {
    let counts: [String: Int]

    var body: some View {
        // 画面を開いた時点の日付で並べる。開いたまま日付をまたいでも並びは変えない
        let today = Date()
        let record = DailyRecord(counts: counts, today: today, calendar: .autoupdatingCurrent)
        List {
            Section {
                HStack(spacing: 0) {
                    stat("\(record.currentStreak)", "連続日数", symbol: "flame", id: "streak-current")
                    stat("\(record.longestStreak)", "最長", symbol: "trophy", id: "streak-longest")
                    stat("\(record.total)", "解決した回数", symbol: "checkmark.seal", id: "record-total")
                }
            }
            Section {
                Grass(record: record, today: today)
                    .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } footer: {
                legend
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("記録")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func stat(_ value: String, _ name: String, symbol: String, id: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(.green)
            Text(value).font(.title2.monospacedDigit().bold())
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Spacer()
            Text("少")
            ForEach(0..<4, id: \.self) { GrassCell.square(level: $0) }
            Text("多")
        }
        .font(.caption2)
        .accessibilityHidden(true)
    }
}

/// 週ごとの列を横に並べた草。開いたときは今週（右端）が見える
private struct Grass: View {
    let record: DailyRecord
    let today: Date

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 3) {
                    ForEach(Array(record.weeks.enumerated()), id: \.offset) { i, week in
                        VStack(spacing: 3) {
                            ForEach(week) { day in GrassCell(day: day, today: today) }
                        }
                        .id(i)
                    }
                }
            }
            .onAppear { proxy.scrollTo(record.weeks.count - 1, anchor: .trailing) }
        }
    }
}

private struct GrassCell: View {
    let day: DailyRecord.Day
    let today: Date

    static func square(level: Int) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(level == 0 ? Color(.systemGray5) : Color.green.opacity([0, 0.4, 0.7, 1.0][level]))
            .frame(width: 14, height: 14)
    }

    var body: some View {
        if day.future {
            Color.clear.frame(width: 14, height: 14).accessibilityHidden(true)
        } else {
            let name = "\(day.date.formatted(.dateTime.month().day())) \(day.count) 件"
            Self.square(level: day.level)
                .named(name)
                .accessibilityIdentifier(Calendar.autoupdatingCurrent.isDate(day.date, inSameDayAs: today) ? "day-today" : "day-\(day.key)")
        }
    }
}
