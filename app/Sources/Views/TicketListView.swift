import PocketKernelKit
import SwiftUI

/// チケットの一覧（PRD UC-1）。
struct TicketListView: View {
    @Bindable var model: AppModel
    @State private var confirmLowStorage = false

    var body: some View {
        List {
            Section {
                Picker("状態", selection: $model.filter.scope) {
                    ForEach(StatusScope.allCases, id: \.self) { scope in
                        Text("\(scope.name) \(model.scopeCounts[scope] ?? 0)").tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if model.filter.activeConditionCount > 0 {
                    activeConditions
                }
            }
            if let session = model.session {
                Section { activeRow(session) }
            } else if let interrupted = model.interruptedTicket {
                Section { interruptedRow(interrupted.ticket) }
            }
            Section {
                let items = model.visibleTickets
                if items.isEmpty {
                    ContentUnavailableView("該当なし", systemImage: "ticket")
                } else {
                    ForEach(items) { ticket in
                        Button { Task { await open(ticket) } } label: {
                            TicketRow(ticket: ticket, status: model.status(of: ticket.id))
                        }
                        .foregroundStyle(.primary)
                        .accessibilityIdentifier("ticket-\(ticket.id)")
                        // 行の中のアイコンは、行の長押しでまとめて名前を出す（行のボタンが長押しを先に受けるため）
                        .contextMenu { TicketRow.iconNames(ticket, status: model.status(of: ticket.id)) }
                    }
                }
            }
            // 対応の最中には使わない導線なので、ツールバーではなく一覧の最後に小さく置く
            Section {
                NavigationLink { LicenseListView() } label: {
                    Label("ライセンス", systemImage: "doc.text")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("licenses")
                // App Store の審査ガイドライン 5.1.1(i) は、アプリの中にもポリシーへのリンクを求める。
                // ページは site/ にあり、GitHub Pages で出す（docs/app-store.md）
                Link(destination: SupportPages.privacy) {
                    Label("プライバシーポリシー", systemImage: "hand.raised")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("privacy-policy")
                Link(destination: SupportPages.support) {
                    Label("サポート", systemImage: "questionmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("support")
            }
        }
        .lowStorageAlert(isPresented: $confirmLowStorage) { Task { await model.restartInterrupted(allowLowStorage: true) } }
        .listStyle(.insetGrouped)
        .navigationTitle("チケット")
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                progress
                // 右側は絞り込みと並び替えで埋まり、狭い画面ではまとめられて見つけにくくなるので左に置く
                NavigationLink { DailyRecordView(counts: model.saved.daily) } label: {
                    Label("記録", systemImage: "calendar")
                }
                .named("記録")
                .accessibilityIdentifier("daily-record")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                filterMenu
                sortMenu
            }
        }
        .disabled(model.isBusy)
    }

    /// 対応中のチケットなら続きに戻り、それ以外は起動前の画面を開く。破棄の確認は起動前の画面の開始で出す
    private func open(_ ticket: TicketSummary) async {
        await model.select(ticket)
    }

    private var progress: some View {
        let total = model.tickets.count
        let done = model.resolvedCount
        // Gauge の円は縮めても元の大きさの場所を取り、ツールバーが太くなるので、決まった大きさの輪を描く
        return ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle()
                .trim(from: 0, to: Double(done) / Double(max(total, 1)))
                .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(done)/\(total)").font(.system(size: 9, weight: .semibold)).monospacedDigit()
        }
        .frame(width: 30, height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("解決 \(done) / \(total)")
        .accessibilityIdentifier("progress")
    }

    private var filterMenu: some View {
        Menu {
            // 開いたときに名前が見えるよう、見出しにする
            Text("絞り込み")
            Picker("難易度", selection: $model.filter.difficulty) {
                Text("すべて").tag(Difficulty?.none)
                ForEach(Difficulty.allCases, id: \.self) { Text($0.name).tag(Difficulty?.some($0)) }
            }
            Picker("分類", selection: $model.filter.genre) {
                Text("すべて").tag(Genre?.none)
                ForEach(Genre.allCases, id: \.self) { g in
                    Label(g.name, systemImage: g.symbol).tag(Genre?.some(g))
                }
            }
        } label: {
            Image(systemName: model.filter.activeConditionCount > 0
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("絞り込み")
    }

    private var sortMenu: some View {
        Menu {
            Text("並べ替え")
            Picker("並べ替え", selection: $model.filter.sort) {
                Label("受付の新しい順", systemImage: "clock").tag(SortOrder.newest)
                Label("難易度順", systemImage: "chart.bar").tag(SortOrder.difficulty)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .accessibilityLabel("並べ替え")
    }

    private var activeConditions: some View {
        HStack {
            if let d = model.filter.difficulty {
                ConditionChip(label: d.name) { model.filter.difficulty = nil }
            }
            if let g = model.filter.genre {
                ConditionChip(label: g.name, symbol: g.symbol) { model.filter.genre = nil }
            }
        }
        .listRowSeparator(.hidden)
    }

    private func activeRow(_ session: ActiveSession) -> some View {
        Button { model.isSessionPresented = true } label: {
            HStack {
                NamedIcon(symbol: TicketStatus.active.symbol, name: TicketStatus.active.name, tint: .green)
                Text(session.ticket.id).monospaced()
                Text(session.ticket.title).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("resume-active")
    }

    private func interruptedRow(_ ticket: TicketSummary) -> some View {
        HStack {
            NamedIcon(symbol: TicketStatus.interrupted.symbol, name: TicketStatus.interrupted.name, tint: .orange)
            Text("\(ticket.id) 中断").monospaced()
            Spacer()
            Button {
                Task { if await model.restartInterrupted() == .confirmLowStorage { confirmLowStorage = true } }
            } label: {
                Label("再開", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("restart-interrupted")
            Button { model.dismissInterrupted() } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .named("閉じる")
            .accessibilityIdentifier("dismiss-interrupted")
        }
    }
}

extension StatusScope {
    var name: String {
        switch self {
        case .open: "未解決"
        case .resolved: "解決済み"
        case .all: "すべて"
        }
    }
}

/// 適用中の絞り込みの条件。押すと外れる
struct ConditionChip: View {
    let label: String
    var symbol: String?
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol) }
                Text(label)
                Image(systemName: "xmark")
            }
            .font(.caption)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("\(label) の条件を外す")
    }
}

/// 一覧の 1 行
struct TicketRow: View {
    let ticket: TicketSummary
    let status: TicketStatus

    @ViewBuilder
    static func iconNames(_ ticket: TicketSummary, status: TicketStatus) -> some View {
        Text(status.name)
        Text("難易度 \(ticket.difficulty.name)")
        if let g = Genre(rawValue: ticket.genre) { Text(g.name) }
        if let s = Source(rawValue: ticket.source) { Text(s.name) }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let genre = Genre(rawValue: ticket.genre) {
                NamedIcon(symbol: genre.symbol, name: genre.name, tint: .accentColor)
                    .frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(ticket.title).lineLimit(2)
                HStack(spacing: 8) {
                    Text(ticket.id).monospaced()
                    if let source = Source(rawValue: ticket.source) {
                        NamedIcon(symbol: source.symbol, name: source.name)
                    }
                    Label(ticket.host, systemImage: "server.rack").labelStyle(.titleAndIcon)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                NamedIcon(symbol: status.symbol, name: status.name, tint: status.tint)
                    .accessibilityIdentifier("status-\(ticket.id)")
                    .accessibilityValue(status.name)
                HStack(spacing: 6) {
                    DifficultyBars(difficulty: ticket.difficulty)
                    Text(receivedLabel(ticket.receivedMinutes)).font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("受付から \(receivedLabel(ticket.receivedMinutes))")
                }
            }
        }
    }
}
