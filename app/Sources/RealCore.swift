import Core
import Foundation
import PocketKernelKit

/// mobile.Core を CoreService として包む。
/// gomobile は文字列を返すメソッドを throws にしないので、NSError を受けて投げ直す。
final class RealCore: CoreService, @unchecked Sendable {
    private let core: MobileCore
    private let decoder = JSONDecoder()

    /// 同梱イメージとチケットを読む。時間がかかるのでメインスレッドから呼ばない。
    init() throws {
        let bundle = Bundle.main
        guard let image = bundle.path(forResource: "base", ofType: "img"),
              let tickets = bundle.resourceURL?.appendingPathComponent("Tickets").path
        else { throw CoreError("base.img か Tickets/ が同梱されていない") }
        var err: NSError?
        // 配信の取り込みはまだつないでいない（docs/design.md 11 章）。保存先を渡さなければ、同梱のチケットだけを使う
        guard let core = MobileNewCore(image, tickets, "", 0, &err) else {
            throw CoreError(err?.localizedDescription ?? "Core を作れない")
        }
        self.core = core
    }

    func listTickets() throws -> [TicketSummary] {
        try decode(call { core.listTicketsJSON($0) })
    }

    func preview(ticketID: String, seed: Int64) throws -> SessionView {
        try decode(call { core.previewJSON(ticketID, seed: seed, revision: 0, error: $0) })
    }

    func start(ticketID: String, seed: Int64, rows: Int, cols: Int, events: TerminalEvents) throws -> SessionView {
        try decode(call { core.start(ticketID, seed: seed, revision: 0, rows: rows, cols: cols, out_: OutputAdapter(events), error: $0) })
    }

    func session() throws -> SessionView {
        try decode(call { core.sessionJSON($0) })
    }

    func writeInput(_ data: Data) throws { try wrap { try core.writeInput(data) } }
    func resize(rows: Int, cols: Int) throws { try wrap { try core.resize(rows, cols: cols) } }
    func reset() throws { try wrap { try core.reset() } }
    func discard() throws { try wrap { try core.discard() } }

    func openHint() throws -> SessionView {
        try decode(call { core.openHint($0) })
    }

    func report(causeIDs: [String]) throws -> ReportResult {
        let ids = String(decoding: try JSONEncoder().encode(causeIDs), as: UTF8.self)
        return try decode(call { core.report(ids, error: $0) })
    }

    func giveUp() throws -> Review {
        try decode(call { core.giveUp($0) })
    }

    func review() throws -> Review {
        try decode(call { core.review($0) })
    }

    private func call(_ f: (NSErrorPointer) -> String) throws -> String {
        var err: NSError?
        let s = f(&err)
        if let err { throw CoreError(err.localizedDescription) }
        return s
    }

    private func wrap(_ f: () throws -> Void) throws {
        do { try f() } catch { throw CoreError(error.localizedDescription) }
    }

    private func decode<T: Decodable>(_ s: String) throws -> T {
        try decoder.decode(T.self, from: Data(s.utf8))
    }
}

/// gomobile の TerminalOutput を TerminalEvents に渡す。コアの goroutine から呼ばれる。
private final class OutputAdapter: NSObject, MobileTerminalOutputProtocol, @unchecked Sendable {
    private let events: TerminalEvents

    init(_ events: TerminalEvents) { self.events = events }

    func onOutput(_ data: Data?) { if let data { events.output(data) } }
    func onShellRestart() { events.shellRestarted() }
    func onMachineStopped() { events.machineStopped() }
}
