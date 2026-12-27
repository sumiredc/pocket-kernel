import Foundation
@testable import PocketKernelKit

/// VM の要らない偽物のコア。呼ばれた順を記録し、失敗を起こせる。
final class FakeCore: CoreService, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var tickets: [TicketSummary] = Fixtures.tickets
    var startError: Error?
    var resetError: Error?
    /// start・reset の中で呼ぶ。テストが「起動中・復元中に何かが起きた」状況を作るため
    var duringStart: ((TerminalEvents) -> Void)?
    var duringReset: (() -> Void)?
    private var _lastEvents: TerminalEvents?
    private var _writes: [Data] = []

    var calls: [String] { lock.withLock { _calls } }
    var lastEvents: TerminalEvents? { lock.withLock { _lastEvents } }
    var writes: [Data] { lock.withLock { _writes } }

    private func record(_ s: String) { lock.withLock { _calls.append(s) } }

    func listTickets() throws -> [TicketSummary] { tickets }

    var previewError: Error?

    /// preview は VM を使わないので calls には入れず、別に記録する（calls は環境の操作の順を見るため）
    private var _previews: [String] = []
    var previews: [String] { lock.withLock { _previews } }

    /// 版は 1 でないときだけ記録に出す
    private func text(_ t: TicketRef, _ seed: Int64) -> String {
        "\(t.id) \(seed)" + (t.revision == 1 ? "" : " r\(t.revision)")
    }

    func preview(ticket: TicketRef, seed: Int64) throws -> SessionView {
        lock.withLock { _previews.append(text(ticket, seed)) }
        if let previewError { throw previewError }
        try requireTicket(ticket)
        duringPreview?()
        return Fixtures.view(ticket.id, seed: seed)
    }

    // 配信の取り込み。plan が返すファイルと、反映した後の一覧を、テストが決める
    var duringPreview: (() -> Void)?
    var acceptsUpdates = true
    /// 一覧に無くても始められる版
    var kept: Set<TicketRef> = []
    var plan: [NeededFile] = []
    var planError: Error?
    var badFiles: Set<String> = []
    var applyError: Error?
    var ticketsAfterApply: [TicketSummary]?
    var duringApply: (() -> Void)?
    private(set) var plannedIndexes: [Data] = []
    private(set) var added: [String: Data] = [:]
    private(set) var applied: [Set<TicketRef>] = []

    func hasTicket(_ ticket: TicketRef) -> Bool { kept.contains(ticket) || tickets.contains { $0.ref == ticket } }

    func planUpdate(index: Data) throws -> [NeededFile] {
        plannedIndexes.append(index)
        if let planError { throw planError }
        return plan
    }

    func addTicket(sha256: String, data: Data) throws {
        if badFiles.contains(sha256) { throw CoreError("SHA-256 が違う") }
        added[sha256] = data
    }

    func applyUpdate(keep: [TicketRef]) throws {
        applied.append(Set(keep))
        duringApply?()
        if let applyError { throw applyError }
        // 本物と同じく、keep に無い古い版は消える
        kept = Set(keep.filter(hasTicket))
        if let ticketsAfterApply { tickets = ticketsAfterApply }
    }

    private func requireTicket(_ t: TicketRef) throws {
        guard hasTicket(t) else { throw CoreError("チケット \(t.id)（版 \(t.revision)）が無い") }
    }

    func start(ticket: TicketRef, seed: Int64, rows: Int, cols: Int, events: TerminalEvents) throws -> SessionView {
        let ticketID = ticket.id
        record("start \(text(ticket, seed))")
        lock.withLock {
            currentTicket = ticketID
            currentSeed = seed
            hintsOpened = 0
            reports = 0
            finished = nil
        }
        lock.withLock { _lastEvents = events }
        duringStart?(events)
        if let startError { throw startError }
        try requireTicket(ticket)
        return Fixtures.view(ticketID, seed: seed)
    }

    /// 開いたヒントの数・報告回数（SessionView に出す）
    var hintsOpened = 0
    var reports = 0
    var nextReport: ReportResult = Fixtures.result("rejected", env: false, cause: true)
    var reportError: Error?
    /// reportError を返す前に、コアの側では解決で終えている
    var reportResolvesBeforeError = false
    var duringReport: (() -> Void)?
    var giveUpError: Error?
    /// giveUpError を返す前に、コアの側ではギブアップを終えている（Swift でのデコードの失敗にあたる）
    var giveUpFinishesBeforeError = false
    var reviewError: Error?
    var duringOpenHint: (() -> Void)?
    /// コアの状態が終了なら、その結果（"resolved" / "gave_up"）
    var finished: String?
    var currentTicket = "INC-2041"
    var currentSeed: Int64 = 0
    var lastReportIDs: [String] = []

    func session() throws -> SessionView {
        record("session")
        return Fixtures.view(currentTicket, seed: currentSeed, hints: hintsOpened, reports: reports)
    }

    func openHint() throws -> SessionView {
        record("openHint")
        duringOpenHint?()
        guard hintsOpened < 3 else { throw CoreError("すべて開いた") }
        hintsOpened += 1
        return Fixtures.view(currentTicket, seed: currentSeed, hints: hintsOpened, reports: reports)
    }

    func report(causeIDs: [String]) throws -> ReportResult {
        record("report \(causeIDs.joined(separator: ","))")
        lastReportIDs = causeIDs
        duringReport?()
        if let reportError {
            if reportResolvesBeforeError { finished = "resolved" }
            throw reportError
        }
        if nextReport.outcome != "unverified" { reports += 1 }
        if nextReport.outcome == "resolved" { finished = "resolved" }
        return nextReport
    }

    func giveUp() throws -> Review {
        record("giveUp")
        if let giveUpError {
            if giveUpFinishesBeforeError { finished = "gave_up" }
            throw giveUpError
        }
        finished = "gave_up"
        return Fixtures.review("gave_up", seed: currentSeed, hints: hintsOpened, reports: reports)
    }

    func review() throws -> Review {
        record("review")
        if let reviewError { throw reviewError }
        guard let finished else { throw CoreError("終了していない") }
        return Fixtures.review(finished, seed: currentSeed, hints: hintsOpened, reports: reports)
    }

    func writeInput(_ data: Data) throws {
        lock.withLock { _writes.append(data) }
    }

    func resize(rows: Int, cols: Int) throws { record("resize \(rows)x\(cols)") }

    func reset() throws {
        record("reset")
        duringReset?()
        if let resetError { throw resetError }
        hintsOpened = 0
        reports = 0
    }

    var duringDiscard: (() -> Void)?

    func discard() throws {
        record("discard")
        duringDiscard?()
    }
}

/// コアのキューの中から、メインスレッドで f を動かし始め、少し待つ。
/// 「コアの呼び出しの最中に利用者が操作した」状況を作るため
func onMainDuringCoreCall(_ f: @escaping @MainActor () async -> Void) {
    DispatchQueue.main.sync {
        MainActor.assumeIsolated { _ = Task { await f() } }
    }
    Thread.sleep(forTimeInterval: 0.05)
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

    static func view(_ id: String, seed: Int64, hints: Int = 0, reports: Int = 0) -> SessionView {
        let t = tickets.first { $0.id == id }!
        let json = """
        {"state":"active","id":"\(t.id)","title":"\(t.title)","source":"\(t.source)","reporter":"\(t.reporter)",
         "host":"\(t.host)","received_minutes":\(t.receivedMinutes),"difficulty":"\(t.difficulty.rawValue)",
         "genre":"\(t.genre)","target_minutes":[\(t.targetMinutes[0]),\(t.targetMinutes[1])],"seed":\(seed),
         "symptom":"症状","causes":[{"id":"c","text":"C"},{"id":"a","text":"A"},{"id":"b","text":"B"}],
         "hint_total":3,"hints":[\((1...max(hints, 1)).prefix(hints).map { "\"ヒント\($0)\"" }.joined(separator: ","))],
         "reports":\(reports)}
        """
        return try! JSONDecoder().decode(SessionView.self, from: Data(json.utf8))
    }

    static func result(_ outcome: String, env: Bool? = nil, cause: Bool? = nil) -> ReportResult {
        var obj: [String: Any] = ["outcome": outcome, "reports": 0]
        if let env { obj["env_ok"] = env }
        if let cause { obj["cause_ok"] = cause }
        return try! JSONDecoder().decode(ReportResult.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    static func review(_ outcome: String, seed: Int64, hints: Int, reports: Int) -> Review {
        let json = """
        {"outcome":"\(outcome)","id":"INC-2041","seed":\(seed),"hints_opened":\(hints),"reports":\(reports),
         "correct":[{"id":"a","text":"A"}],"explanation":"解説","steps":"手順",
         "history":["ls","cat x"]}
        """
        return try! JSONDecoder().decode(Review.self, from: Data(json.utf8))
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

extension AppModel {
    /// 一覧で選び、起動前の画面で「対応を開始」を押す（PRD UC-2）。対応中のチケットなら続きに戻るだけ
    @discardableResult
    func open(_ ticket: TicketSummary) async -> SelectOutcome {
        let outcome = await select(ticket)
        guard outcome == .preview else { return outcome }
        return await startPreview()
    }
}
