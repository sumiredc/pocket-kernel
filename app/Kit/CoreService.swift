import Foundation

/// Go のコア（mobile.Core）を画面のロジックから使うための口。
/// 本物はアプリのターゲットが mobile.Core を包んで作り、テストは VM の要らない偽物を使う。
/// どのメソッドも完了まで戻らないので、メインスレッドから呼ばない（docs/design.md 3 章）。
public protocol CoreService: AnyObject, Sendable {
    func listTickets() throws -> [TicketSummary]
    /// 環境を起動せずに、seed で具体化した内容を返す（起動前の画面、PRD UC-2）。どの状態でも呼べる
    func preview(ticket: TicketRef, seed: Int64) throws -> SessionView
    func start(ticket: TicketRef, seed: Int64, rows: Int, cols: Int, events: TerminalEvents) throws -> SessionView
    func session() throws -> SessionView
    func writeInput(_ data: Data) throws
    func resize(rows: Int, cols: Int) throws
    func reset() throws
    func openHint() throws -> SessionView
    /// 選んだ根本原因の id で解決を報告する
    func report(causeIDs: [String]) throws -> ReportResult
    func giveUp() throws -> Review
    /// 終了した対応の結果。終了の状態でしか返らない
    func review() throws -> Review
    func discard() throws

    /// その版で始められるか。どの状態でも呼べる
    func hasTicket(_ ticket: TicketRef) -> Bool

    // 配信の取り込み（docs/design.md 11.7）。対応中でも呼べる。plan → add → apply の順に、1 本の直列のキューから呼ぶ

    /// 配信の一覧を受け取れるか。公開鍵を埋め込んでいないアプリでは受け取れないので、通信もしない
    var acceptsUpdates: Bool { get }
    /// 受け取った一覧を確かめ、取りに行くファイルを返す
    func planUpdate(index: Data) throws -> [NeededFile]
    func addTicket(sha256: String, data: Data) throws
    /// 一覧を切り替える。keep の版は、一覧から外れても残す
    func applyUpdate(keep: [TicketRef]) throws
}

/// ターミナルの出力と出来事。コアの goroutine から呼ばれる。
/// 中から CoreService の操作（start・discard・reset など）を呼んではならない（docs/design.md 3 章）。
public protocol TerminalEvents: AnyObject, Sendable {
    func output(_ data: Data)
    func shellRestarted()
    func machineStopped()
}

/// 対応 1 件のターミナルの表示。SwiftTerm の view が実装する。
@MainActor
public protocol TerminalSink: AnyObject {
    func feed(_ data: Data)
    /// 画面を新しいセッションの状態にする（リセット・始め直しのとき）
    func clear()
}

/// コアが返したエラー。gomobile の NSError の説明をそのまま持つ。
public struct CoreError: Error, Equatable, LocalizedError {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}
