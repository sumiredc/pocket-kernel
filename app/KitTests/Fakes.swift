import Foundation
@testable import PocketKernelKit

/// VM の要らない偽物のコア。呼ばれた順を記録し、失敗を起こせる。
final class FakeCore: CoreService, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var tickets: [TicketSummary] = Fixtures.tickets
    var startError: Error?
    var resetError: Error?
    /// start の中で呼ぶ。テストが「起動中に何かが起きた」状況を作るため
    var duringStart: (() -> Void)?
    var lastEvents: TerminalEvents?
    var writes: [Data] = []

    var calls: [String] { lock.withLock { _calls } }

    private func record(_ s: String) { lock.withLock { _calls.append(s) } }

    func listTickets() throws -> [TicketSummary] { tickets }

    func start(ticketID: String, seed: Int64, rows: Int, cols: Int, events: TerminalEvents) throws -> SessionView {
        record("start \(ticketID) \(seed)")
        lastEvents = events
        duringStart?()
        if let startError { throw startError }
        return Fixtures.view(ticketID, seed: seed)
    }

    func session() throws -> SessionView { throw CoreError("not used") }

    func writeInput(_ data: Data) throws {
        lock.withLock { writes.append(data) }
    }

    func resize(rows: Int, cols: Int) throws { record("resize \(rows)x\(cols)") }

    func reset() throws {
        record("reset")
        if let resetError { throw resetError }
    }

    func discard() throws { record("discard") }
}

@MainActor
final class RecordingTerminal: TerminalSink {
    var fed = Data()
    var clears = 0

    func feed(_ data: Data) { fed.append(data) }
    func clear() { clears += 1 }
}

enum Fixtures {
    static let tickets: [TicketSummary] = [
        .init(id: "INC-2041", title: "Web サーバーが起動しない", source: "alert", reporter: "監視",
              host: "web-01", receivedMinutes: 12, difficulty: .easy, genre: "service", targetMinutes: [3, 5]),
        .init(id: "INC-2087", title: "DB に接続できない", source: "inquiry", reporter: "アプリ開発チーム 佐藤",
              host: "app-01", receivedMinutes: 25, difficulty: .medium, genre: "network", targetMinutes: [3, 7]),
        .init(id: "INC-2113", title: "ディスクがいっぱい", source: "request", reporter: "運用チーム",
              host: "log-01", receivedMinutes: 40, difficulty: .hard, genre: "storage", targetMinutes: [10, 20]),
    ]

    static func view(_ id: String, seed: Int64) -> SessionView {
        let t = tickets.first { $0.id == id }!
        let json = """
        {"state":"active","id":"\(t.id)","title":"\(t.title)","source":"\(t.source)","reporter":"\(t.reporter)",
         "host":"\(t.host)","received_minutes":\(t.receivedMinutes),"difficulty":"\(t.difficulty.rawValue)",
         "genre":"\(t.genre)","target_minutes":[\(t.targetMinutes[0]),\(t.targetMinutes[1])],"seed":\(seed),
         "symptom":"症状","causes":[{"id":"a","text":"A"}],"hint_total":3,"hints":[],"reports":0}
        """
        return try! JSONDecoder().decode(SessionView.self, from: Data(json.utf8))
    }
}

/// テストごとの空の置き場所
func tempStateURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("state.json")
}

func readState(_ url: URL) -> SavedState? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(SavedState.self, from: data)
}

func writeState(_ state: SavedState, to url: URL) {
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! JSONEncoder().encode(state).write(to: url)
}
