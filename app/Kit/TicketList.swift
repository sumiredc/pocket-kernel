import Foundation

/// 一覧に出すチケットの状態（PRD 5.5）。
public enum TicketStatus: Equatable, Sendable {
    case active, interrupted, resolved, new

    /// 「未解決」は解決済み以外
    public var isOpen: Bool { self != .resolved }
}

/// PRD 5.5 の表の上から順に、最初に当てはまる状態を返す。
public func ticketStatus(_ id: String, activeTicket: String?, saved: SavedState) -> TicketStatus {
    if activeTicket == id { return .active }
    if saved.interrupted?.ticket == id { return .interrupted }
    if saved.resolved.contains(id) { return .resolved }
    return .new
}

/// 一覧の状態の切り替え。
public enum StatusScope: CaseIterable, Sendable {
    case open, resolved, all
}

public enum SortOrder: CaseIterable, Sendable {
    /// 受付の新しい順
    case newest
    /// 難易度順（易しい順）
    case difficulty
}

/// 一覧の絞り込みの条件。保存せず、起動のたびに初期値（未解決・条件なし・新しい順）で始まる（PRD 4 章）。
public struct ListFilter: Equatable, Sendable {
    public var scope: StatusScope = .open
    public var difficulty: Difficulty?
    public var genre: Genre?
    public var query = ""
    public var sort: SortOrder = .newest

    public init() {}

    /// 適用中の絞り込みの数（状態の切り替えと検索は数えない）
    public var activeConditionCount: Int { (difficulty == nil ? 0 : 1) + (genre == nil ? 0 : 1) }

    /// 条件に合うものを並べて返す。
    public func apply(_ tickets: [TicketSummary], status: (String) -> TicketStatus) -> [TicketSummary] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let items = tickets.filter { t in
            guard Self.matches(scope, status(t.id)) else { return false }
            if let difficulty, t.difficulty != difficulty { return false }
            if let genre, t.genre != genre.rawValue { return false }
            if !q.isEmpty {
                let text = "\(t.id) \(t.title) \(t.host) \(t.reporter)".lowercased()
                if !text.contains(q) { return false }
            }
            return true
        }
        return items.sorted { a, b in
            if sort == .difficulty, a.difficulty != b.difficulty { return a.difficulty < b.difficulty }
            if a.receivedMinutes != b.receivedMinutes { return a.receivedMinutes < b.receivedMinutes }
            // 同じ順位は番号の順。起動のたびに並びが変わらないようにする
            return a.id < b.id
        }
    }

    /// 状態の切り替えごとの件数。ほかの条件にはよらない
    public static func counts(_ tickets: [TicketSummary], status: (String) -> TicketStatus) -> [StatusScope: Int] {
        var out: [StatusScope: Int] = [.open: 0, .resolved: 0, .all: tickets.count]
        for t in tickets {
            out[status(t.id).isOpen ? .open : .resolved, default: 0] += 1
        }
        return out
    }

    static func matches(_ scope: StatusScope, _ status: TicketStatus) -> Bool {
        switch scope {
        case .open: status.isOpen
        case .resolved: !status.isOpen
        case .all: true
        }
    }
}
