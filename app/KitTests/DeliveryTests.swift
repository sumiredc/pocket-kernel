import XCTest
@testable import PocketKernelKit

/// 通信しない偽物の配信サーバー。
final class FakeServer: TicketFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [String] = []
    var files: [String: Data] = ["index.json": Data("index".utf8)]
    /// 返す前に待つ。取り込みの途中の操作を作るため
    var before: (@Sendable (String) async -> Void)?
    /// はじめのこの回数だけ、通信が切れたことにする
    var failures = 0

    var requests: [String] { lock.withLock { _requests } }

    func fetch(_ path: String, limit: Int) async throws -> Data {
        lock.withLock { _requests.append(path) }
        await before?(path)
        let fails = lock.withLock { () -> Bool in
            defer { failures = max(0, failures - 1) }
            return failures > 0
        }
        guard !fails, let data = files[path], data.count <= limit else { throw URLError(.notConnectedToInternet) }
        return data
    }
}

/// 配信からの取り込み（docs/design.md 11.2・11.3）。
@MainActor
final class DeliveryTests: XCTestCase {
    var core: FakeCore!
    var server: FakeServer!
    var url: URL!
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var build = 20

    let a = Fixtures.tickets[0]
    let b = Fixtures.tickets[1]

    func ticket(_ t: TicketSummary, revision: Int) -> TicketSummary {
        .init(id: t.id, title: t.title, source: t.source, reporter: t.reporter, host: t.host,
              receivedMinutes: t.receivedMinutes, difficulty: t.difficulty, genre: t.genre,
              targetMinutes: t.targetMinutes, revision: revision)
    }

    func makeModel(saved: SavedState? = nil, configure: (FakeCore) -> Void = { _ in }) async -> AppModel {
        core = FakeCore()
        core.tickets = [a]
        server = FakeServer()
        url = tempStateURL()
        if let saved { writeState(saved, to: url) }
        configure(core)
        return await launch()
    }

    /// 同じ保存ファイルとコアで、アプリを起動し直す
    func launch() async -> AppModel {
        let log = DeliveryLog(url: url.deletingLastPathComponent().appendingPathComponent("Delivered/last-update.json"),
                              build: build, now: { [unowned self] in time })
        let model = AppModel(store: StateStore(url: url), makeTerminal: { RecordingTerminal() }, randomSeed: { 100 },
                             delivery: TicketDelivery(fetcher: server, log: log))
        await model.attach(core: core)
        return model
    }

    /// 1 件増える配信を用意する
    func publishB() {
        core.plan = [.init(sha256: "bb", size: 10)]
        server.files["tickets/bb.json"] = Data("ticket b".utf8)
        core.ticketsAfterApply = [a, b]
    }

    func testAddsTickets() async {
        let model = await makeModel()
        publishB()
        await model.updateTickets()
        XCTAssertEqual(server.requests, ["index.json", "tickets/bb.json"])
        XCTAssertEqual(core.plannedIndexes, [Data("index".utf8)])
        XCTAssertEqual(core.added, ["bb": Data("ticket b".utf8)])
        XCTAssertEqual(model.tickets.map(\.id), [a.id, b.id])
    }

    func testNoRequestWithoutPublicKey() async {
        let model = await makeModel { $0.acceptsUpdates = false }
        await model.updateTickets()
        XCTAssertEqual(server.requests, [], "公開鍵の無いアプリは通信しない")
    }

    func testNoRequestBeforeListIsLoaded() async {
        server = FakeServer()
        url = tempStateURL()
        let model = AppModel(store: StateStore(url: url), makeTerminal: { RecordingTerminal() },
                             delivery: TicketDelivery(fetcher: server, log: DeliveryLog(url: url, build: 20)))
        await model.updateTickets()
        XCTAssertEqual(server.requests, [])
    }

    func testOfflineKeepsTicketsAndRetries() async {
        let model = await makeModel()
        publishB()
        server.files["index.json"] = nil
        await model.updateTickets()
        XCTAssertEqual(model.tickets.map(\.id), [a.id])
        XCTAssertNil(model.notice, "失敗を知らせない")
        XCTAssertEqual(core.applied, [])
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .started, "圏外でも遊べる")

        server.files["index.json"] = Data("index".utf8)
        await model.updateTickets()
        XCTAssertEqual(model.tickets.map(\.id), [a.id, b.id], "次の時点にやり直す")
    }

    func testRejectedIndexIsNotApplied() async {
        let model = await makeModel()
        publishB()
        core.planError = CoreError("署名が合わない")
        await model.updateTickets()
        XCTAssertEqual(server.requests, ["index.json"], "断った一覧のファイルは取らない")
        XCTAssertEqual(core.applied, [])
        XCTAssertEqual(model.tickets.map(\.id), [a.id])
    }

    func testOneBadFileDoesNotStopTheRest() async {
        let model = await makeModel()
        publishB()
        core.plan = [.init(sha256: "gone", size: 10), .init(sha256: "bad", size: 10)] + core.plan
        server.files["tickets/bad.json"] = Data("bad".utf8)
        core.badFiles = ["bad"]
        await model.updateTickets()
        XCTAssertEqual(Array(core.added.keys), ["bb"])
        XCTAssertEqual(model.tickets.map(\.id), [a.id, b.id])
        await model.updateTickets()
        XCTAssertEqual(server.requests.filter { $0 == "index.json" }.count, 2, "揃っていないので、間隔を待たない")
    }

    func testWaitsAnHourAfterSuccess() async {
        var model = await makeModel()
        await model.updateTickets()
        time += 3599
        await model.updateTickets()
        model = await launch()
        await model.updateTickets()
        XCTAssertEqual(server.requests.count, 1, "起動し直しても、1 時間は取りに行かない")
        time += 1
        await model.updateTickets()
        XCTAssertEqual(server.requests.count, 2)
    }

    func testNewBuildAndClockSetBackDoNotWait() async {
        var model = await makeModel()
        await model.updateTickets()
        build = 21
        model = await launch()
        await model.updateTickets()
        XCTAssertEqual(server.requests.count, 2, "ビルドが変わったら待たない")
        time -= 86400
        await model.updateTickets()
        XCTAssertEqual(server.requests.count, 3, "時計が戻ったら待たない")
    }

    func testFailedApplyIsNotSuccess() async {
        let model = await makeModel()
        publishB()
        core.applyError = CoreError("書けない")
        await model.updateTickets()
        XCTAssertEqual(model.tickets.map(\.id), [a.id])
        core.applyError = nil
        await model.updateTickets()
        XCTAssertEqual(model.tickets.map(\.id), [a.id, b.id])
    }

    func testConcurrentUpdatesFetchOnce() async {
        let model = await makeModel()
        server.before = { _ in try? await Task.sleep(for: .milliseconds(50)) }
        async let x: Void = model.updateTickets()
        async let y: Void = model.updateTickets()
        _ = await (x, y)
        XCTAssertEqual(server.requests, ["index.json"])
    }

    // MARK: - 使っている版を残す

    func testKeepsActiveInterruptedAndPreviewedRevisions() async {
        let model = await makeModel(saved: SavedState(interrupted: .init(ticket: Fixtures.tickets[2].id, seed: 5, revision: 4))) {
            $0.tickets = [self.ticket(self.a, revision: 2), self.ticket(self.b, revision: 3)]
        }
        await model.open(model.tickets[0])
        await model.select(model.tickets[1])
        await model.updateTickets()
        XCTAssertEqual(core.applied, [[
            .init(id: a.id, revision: 2), .init(id: b.id, revision: 3), .init(id: Fixtures.tickets[2].id, revision: 4),
        ]])
    }

    func testKeepsBootingRevision() async {
        let model = await makeModel()
        core.duringStart = { _ in
            onMainDuringCoreCall { await model.updateTickets() }
            Thread.sleep(forTimeInterval: 0.3)
        }
        await model.open(a)
        XCTAssertEqual(core.applied, [[a.ref]])
    }

    func testKeepsRevisionBeingOpened() async {
        let model = await makeModel()
        core.duringPreview = {
            onMainDuringCoreCall { await model.updateTickets() }
            Thread.sleep(forTimeInterval: 0.3)
        }
        await model.select(a)
        XCTAssertEqual(core.applied, [[a.ref]])
    }

    func testPreviewedRevisionStartsAfterReplacement() async {
        let model = await makeModel()
        await model.select(a)
        core.ticketsAfterApply = [ticket(a, revision: 2)]
        await model.updateTickets()
        let outcome = await model.startPreview()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100"], "読んでいた版で始まる")
    }

    func testClosingPreviewWhileDiscardingKeepsRevision() async {
        let model = await makeModel { $0.tickets = [self.a, self.b] }
        await model.open(a)
        await model.select(b)
        core.ticketsAfterApply = [a, ticket(b, revision: 2)]
        core.duringDiscard = { [core] in
            core?.duringDiscard = nil
            onMainDuringCoreCall {
                model.isSessionPresented = false
                await model.updateTickets()
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        let outcome = await model.discardAndStartPreview()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls.last, "start INC-2087 100")
    }

    func testInterruptedRevisionSurvivesReplacementAndRelaunch() async {
        var model = await makeModel()
        await model.open(a)
        core.ticketsAfterApply = [ticket(a, revision: 2)]
        await model.updateTickets()
        model = await launch() // 強制終了の後の起動
        XCTAssertEqual(model.tickets.map(\.revision), [2])
        let outcome = await model.restartInterrupted()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100", "start INC-2041 100"], "始めたときの版で再開する")
    }

    func testRetriesWhenCalledDuringFailedUpdate() async {
        let model = await makeModel()
        publishB()
        // 裏に回って通信が切れ、前面に戻った
        server.failures = 1
        server.before = { [server] _ in
            server?.before = nil
            await model.updateTickets()
        }
        await model.updateTickets()
        XCTAssertEqual(server.requests, ["index.json", "index.json", "tickets/bb.json"])
        XCTAssertEqual(model.tickets.map(\.id), [a.id, b.id])
    }

    func testSelectDuringApplyOpensNewRevision() async {
        let model = await makeModel()
        let a2 = ticket(a, revision: 2)
        core.ticketsAfterApply = [a2]
        var selecting: Task<SelectOutcome, Never>?
        core.duringApply = { [a] in
            onMainDuringCoreCall { selecting = Task { await model.select(a) } }
        }
        await model.updateTickets()
        let outcome = await selecting?.value
        XCTAssertEqual(outcome, .preview)
        XCTAssertEqual(core.previews, ["INC-2041 100 r2"], "切り替えを待ち、消えた版を開かない")
    }

    func testActiveTicketContinuesAfterWithdrawal() async {
        let model = await makeModel()
        await model.open(a)
        core.ticketsAfterApply = [b]
        await model.updateTickets()
        XCTAssertEqual(model.tickets.map(\.id), [b.id])
        XCTAssertEqual(model.session?.ticket.id, a.id)
        core.nextReport = Fixtures.result("resolved")
        let outcome = await model.report(causeIDs: ["a"])
        XCTAssertEqual(outcome, .resolved)
        XCTAssertEqual(readState(url)?.resolved, [a.id])
        XCTAssertEqual(model.resolvedCount, 0, "取り下げたチケットは解決数に数えない")
    }

    // MARK: - 中断

    func testInterruptedRestartsWithSameRevision() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7, revision: 1))) {
            $0.tickets = [self.ticket(self.a, revision: 2)]
            $0.kept = [.init(id: self.a.id, revision: 1)]
        }
        XCTAssertEqual(model.interruptedTicket?.ticket.revision, 1)
        await model.restartInterrupted()
        XCTAssertEqual(core.calls, ["start INC-2041 7"])
        XCTAssertEqual(readState(url)?.active, .init(ticket: a.id, seed: 7, revision: 1))
    }

    func testInterruptedWithdrawnTicketIsShownOnlyInItsRow() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7, revision: 1))) {
            $0.tickets = [self.b]
            $0.kept = [.init(id: self.a.id, revision: 1)]
        }
        XCTAssertEqual(model.interruptedTicket?.ticket, a, "一覧に無いので、件名などは具体化した内容から取る")
        XCTAssertEqual(model.tickets.map(\.id), [b.id])
        await model.updateTickets()
        XCTAssertEqual(model.interruptedTicket?.ticket.id, a.id, "取り込みが成功しても、始められるうちは残す")
    }

    func testInterruptedFallsBackToCurrentRevision() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7, revision: 1))) {
            $0.tickets = [self.ticket(self.a, revision: 2)]
        }
        await model.restartInterrupted()
        XCTAssertEqual(core.calls, ["start INC-2041 7 r2"])
    }

    func testInterruptedWithoutTicketIsForgottenOnlyAfterSuccess() async {
        let entry = SavedState.Entry(ticket: a.id, seed: 7, revision: 1)
        let model = await makeModel(saved: SavedState(active: entry)) { $0.tickets = [self.b] }
        XCTAssertNil(model.interruptedTicket)
        server.files["index.json"] = nil
        await model.updateTickets()
        XCTAssertEqual(readState(url)?.interrupted, entry, "取り直せるかもしれない間は残す")
        server.files["index.json"] = Data("index".utf8)
        await model.updateTickets()
        XCTAssertNil(readState(url)?.interrupted)
    }

    func testInterruptedComesBackWithUpdate() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: b.id, seed: 7, revision: 1)))
        XCTAssertNil(model.interruptedTicket)
        publishB()
        await model.updateTickets()
        XCTAssertEqual(model.interruptedTicket?.ticket, b)
    }

    func testReadsEntryWithoutRevision() async throws {
        url = tempStateURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"resolved":["INC-2087"],"active":{"ticket":"INC-2041","seed":7},"interrupted":null}"#.utf8).write(to: url)
        core = FakeCore()
        core.tickets = [ticket(a, revision: 3)]
        server = FakeServer()
        let model = await launch()
        XCTAssertEqual(model.saved.resolved, ["INC-2087"])
        await model.restartInterrupted()
        XCTAssertEqual(core.calls, ["start INC-2041 7 r3"], "版の無い記録は、今の版で始め直す")
    }
}

/// HTTPS での取得。通信は URLProtocol で差し替える。
final class URLSessionFetcherTests: XCTestCase {
    override func tearDown() { StubProtocol.handler = nil }

    func fetcher(_ c: URLSessionConfiguration = .ephemeral) -> URLSessionFetcher {
        c.protocolClasses = [StubProtocol.self]
        return URLSessionFetcher(base: URL(string: "https://example.invalid/v1/")!, configuration: c)
    }

    // 差し替えた通信では Cookie の送受信が起きないので、設定で確かめる
    func testKeepsNoCookiesOrCache() {
        let c = URLSessionConfiguration.ephemeral
        _ = fetcher(c)
        XCTAssertNil(c.httpCookieStorage)
        XCTAssertFalse(c.httpShouldSetCookies)
        XCTAssertNil(c.urlCache)
    }

    func testFetchesRelativeToBase() async throws {
        nonisolated(unsafe) var seen: URLRequest?
        StubProtocol.handler = { seen = $0; return (200, [:], Data("abc".utf8)) }
        let data = try await fetcher().fetch("tickets/aa.json", limit: 3)
        XCTAssertEqual(data, Data("abc".utf8), "上限ちょうどは受け取る")
        XCTAssertEqual(seen?.url?.absoluteString, "https://example.invalid/v1/tickets/aa.json")
        XCTAssertEqual(seen?.allowsConstrainedNetworkAccess, false)
    }

    func testRejectsTooLargeWithAndWithoutLength() async {
        for headers in [["Content-Length": "4"], [:]] {
            StubProtocol.handler = { _ in (200, headers, Data("abcd".utf8)) }
            await assertFails("上限を超えたのに受け取った: \(headers)")
        }
    }

    func testRejectsErrorStatus() async {
        StubProtocol.handler = { _ in (404, [:], Data("no".utf8)) }
        await assertFails("404 の中身を受け取った")
    }

    private func assertFails(_ message: String) async {
        do {
            _ = try await fetcher().fetch("index.json", limit: 3)
            XCTFail(message)
        } catch {}
    }
}

final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let (status, headers, body) = Self.handler?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
