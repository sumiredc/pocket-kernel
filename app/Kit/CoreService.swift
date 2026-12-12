import Foundation

/// Go のコア（mobile.Core）を画面のロジックから使うための口。
/// 本物はアプリのターゲットが mobile.Core を包んで作り、テストは VM の要らない偽物を使う。
/// どのメソッドも完了まで戻らないので、メインスレッドから呼ばない（docs/design.md 3 章）。
public protocol CoreService: AnyObject, Sendable {
    func listTickets() throws -> [TicketSummary]
    func start(ticketID: String, seed: Int64, rows: Int, cols: Int, events: TerminalEvents) throws -> SessionView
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
    /// Review のコマンドの履歴に入る、リセットした位置の印（mobile.ResetMark）
    var resetMark: String { get }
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
    /// 画面を初期状態にする（リセット・始め直しで新しいセッションになるとき）
    func clear()
}

/// コアが返したエラー。gomobile の NSError の説明をそのまま持つ。
public struct CoreError: Error, Equatable, LocalizedError {
    public let message: String

    public init(_ message: String) { self.message = message }

    public var errorDescription: String? { message }
}
