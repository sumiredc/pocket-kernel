import Foundation

/// 端末に保存するもの（docs/design.md 7 章）。
public struct SavedState: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let ticket: String
        public let seed: Int64
        /// 始めたときのチケットの版。版を持つ前に保存した記録には無い
        public let revision: Int?

        public init(ticket: String, seed: Int64, revision: Int? = nil) {
            self.ticket = ticket
            self.seed = seed
            self.revision = revision
        }

        var ref: TicketRef? { revision.map { TicketRef(id: ticket, revision: $0) } }
    }

    public var version = 1
    public var resolved: [String] = []
    public var active: Entry?
    public var interrupted: Entry?
    /// 暦日（`yyyy-MM-dd`）ごとの解決の回数（PRD UC-9）。解き直しも数える。時刻は残さない
    public var daily: [String: Int] = [:]

    public init(resolved: [String] = [], active: Entry? = nil, interrupted: Entry? = nil, daily: [String: Int] = [:]) {
        self.resolved = resolved
        self.active = active
        self.interrupted = interrupted
        self.daily = daily
    }

    private enum CodingKeys: String, CodingKey { case version, resolved, active, interrupted, daily }

    // 自動の Decodable はキーが欠けると読めず、StateStore が空から始め直して解決済みの記録まで消える。
    // daily を足す前のファイルも読めるように、daily だけは無ければ空にする
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        resolved = try c.decode([String].self, forKey: .resolved)
        active = try c.decodeIfPresent(Entry.self, forKey: .active)
        interrupted = try c.decodeIfPresent(Entry.self, forKey: .interrupted)
        daily = try c.decodeIfPresent([String: Int].self, forKey: .daily) ?? [:]
    }
}

/// 保存ファイルを読み書きする。書き込みは docs/design.md 7 章の表の時点だけで行う。
@MainActor
public final class StateStore {
    public private(set) var state: SavedState
    private let url: URL
    private let now: () -> Date
    private let calendar: Calendar

    /// url のファイルを読む。無い・読めないときは空から始める。
    /// now と calendar は、解決した日を決めるのに使う（テストで日付を固定するため外から渡せる）。
    /// 既定の autoupdatingCurrent は、起動した後に端末のタイムゾーンが変わっても追従する（.current は作った時点のまま）。
    public init(url: URL, now: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent) {
        self.url = url
        self.now = now
        self.calendar = calendar
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
        } else {
            state = SavedState()
        }
    }

    /// アプリが起動した: 残っている active は、前回の対応中にアプリが終了したということなので中断にする。
    public func launched() {
        guard let active = state.active else { return }
        state.interrupted = active
        state.active = nil
        save()
    }

    /// Start が成功した。中断していたチケットを始めたなら、中断の記録を消す（PRD UC-2）。
    public func started(ticket: TicketRef, seed: Int64) {
        state.active = .init(ticket: ticket.id, seed: seed, revision: ticket.revision)
        if state.interrupted?.ticket == ticket.id { state.interrupted = nil }
        save()
    }

    /// Discard した。
    public func discarded() {
        guard state.active != nil else { return }
        state.active = nil
        save()
    }

    /// 解決した、またはギブアップした。解決済みは取り消されない（PRD 5.5）。
    /// 解決したときは、その日の解決の回数を 1 増やす。解決済みのチケットの解き直しも数える（PRD UC-9）。
    public func finished(ticket: String, resolved: Bool) {
        state.active = nil
        if resolved {
            if !state.resolved.contains(ticket) { state.resolved.append(ticket) }
            state.daily[DayKey(now(), calendar: calendar).text, default: 0] += 1
        }
        save()
    }

    /// 中断の表示を閉じた。または、中断したチケットが配信からも同梱からも無くなった。
    public func dismissedInterrupted() {
        guard state.interrupted != nil else { return }
        state.interrupted = nil
        save()
    }

    // 一時ファイルに書いてから置き換える（.atomic）。途中で終了しても壊れた JSON を残さない
    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
        } catch {
            // 保存に失敗しても対応は続けられる。次の書き込みで取り戻す
            NSLog("保存ファイルを書けない: \(error)")
        }
    }
}
