import XCTest
@testable import PocketKernelKit

/// ヒント・解決の報告・ギブアップ・結果・始め直し（PRD UC-3・UC-5〜UC-8）。
@MainActor
final class ReportTests: XCTestCase {
    var core: FakeCore!
    var url: URL!
    var nextSeed: Int64 = 100
    let a = Fixtures.tickets[0]

    func makeStartedModel(saved: SavedState? = nil) async -> AppModel {
        core = FakeCore()
        url = tempStateURL()
        if let saved { writeState(saved, to: url) }
        let model = AppModel(store: StateStore(url: url), makeTerminal: { RecordingTerminal() },
                             randomSeed: { [unowned self] in nextSeed })
        await model.attach(core: core)
        await model.select(a)
        return model
    }

    // UC-3
    func testHintsOpenInOrderUntilAllOpened() async {
        let model = await makeStartedModel()
        for level in 1...3 {
            await model.openHint()
            XCTAssertEqual(model.session?.view?.hints.count, level)
            XCTAssertEqual(model.session?.activity.last, .hint(level: level, text: "ヒント\(level)"))
        }
        await model.openHint()
        XCTAssertEqual(core.calls.filter { $0 == "openHint" }.count, 3, "すべて開いた後は開かない")
        XCTAssertEqual(model.session?.view?.hintTotal, 3)
    }

    func testHintsOpenWhileStopped() async {
        let model = await makeStartedModel()
        core.lastEvents?.machineStopped()
        await drainMain()
        await model.openHint()
        XCTAssertEqual(model.session?.view?.hints.count, 1)
    }

    // UC-5
    func testEmptyReportIsRefused() async {
        let model = await makeStartedModel()
        let outcome = await model.report(causeIDs: [])
        XCTAssertEqual(outcome, .failed)
        XCTAssertFalse(core.calls.contains { $0.hasPrefix("report") })
    }

    func testReportSendsIdsInScreenOrder() async {
        let model = await makeStartedModel()
        await model.report(causeIDs: ["b", "c"])
        XCTAssertEqual(core.lastReportIDs, ["c", "b"], "画面の並び順（c, a, b）どおり")
    }

    func testSecondReportWhileReportingIsRefused() async {
        let model = await makeStartedModel()
        var during: [ReportOutcome] = []
        var busy = false
        core.duringReport = {
            onMainDuringCoreCall {
                busy = model.isBusy
                during.append(await model.report(causeIDs: ["a"]))
                await model.reset()
                await model.giveUp()
            }
        }
        await model.report(causeIDs: ["a"])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(busy)
        XCTAssertEqual(during, [.failed])
        XCTAssertEqual(core.calls.filter { $0.hasPrefix("report") || $0 == "reset" || $0 == "giveUp" }, ["report a"],
                       "採点中は 2 回目の報告も、リセットもギブアップも呼ばない")
    }

    func testRejectedShowsOnlyFlagsAndStays() async {
        let model = await makeStartedModel()
        core.nextReport = Fixtures.result("rejected", env: true, cause: false)
        let outcome = await model.report(causeIDs: ["a", "b"])
        XCTAssertEqual(outcome, .rejected(envOK: true, causeOK: false))
        XCTAssertEqual(model.session?.phase, .ready)
        XCTAssertNil(model.result)
        XCTAssertEqual(model.session?.activity.last, .rejected(causes: ["A", "B"], envOK: true, causeOK: false))
        XCTAssertEqual(model.session?.view?.reports, 1)
    }

    func testUnverifiedChangesNothing() async {
        let model = await makeStartedModel()
        let before = model.session?.activity
        core.nextReport = Fixtures.result("unverified")
        let outcome = await model.report(causeIDs: ["a"])
        XCTAssertEqual(outcome, .unverified)
        XCTAssertEqual(model.session?.activity, before)
        XCTAssertEqual(model.session?.view?.reports, 0)
        XCTAssertEqual(model.session?.phase, .ready)
    }

    func testReportErrorChangesNothingAndStoppedBlocksReport() async {
        let model = await makeStartedModel()
        let before = model.session?.activity
        core.reportError = CoreError("stopped")
        core.duringReport = { [unowned self] in core.lastEvents?.machineStopped() }
        let outcome = await model.report(causeIDs: ["a"])
        await drainMain()
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(model.session?.activity, before)
        XCTAssertEqual(model.session?.view?.reports, 0)
        XCTAssertEqual(model.session?.phase, .stopped)
        core.reportError = nil
        let again = await model.report(causeIDs: ["a"])
        XCTAssertEqual(again, .failed, "停止の間は報告できない")
        XCTAssertEqual(core.calls.filter { $0.hasPrefix("report") }.count, 1)
    }

    func testResolvedGoesToResultAndDiscards() async {
        let model = await makeStartedModel()
        core.nextReport = Fixtures.result("resolved")
        let outcome = await model.report(causeIDs: ["a"])
        XCTAssertEqual(outcome, .resolved)
        XCTAssertEqual(Array(core.calls.suffix(3)), ["report a", "review", "discard"])
        XCTAssertNil(model.session)
        XCTAssertTrue(model.isSessionPresented, "結果の画面は同じページで差し替える")
        XCTAssertEqual(model.result?.resolved, true)
        XCTAssertEqual(model.result?.hintTotal, 3)
        XCTAssertEqual(readState(url)?.active, nil)
        XCTAssertEqual(readState(url)?.resolved, [a.id])
        XCTAssertEqual(model.status(of: a.id), .resolved)
    }

    func testResolvedIsRecordedEvenIfReviewFails() async {
        let model = await makeStartedModel()
        core.nextReport = Fixtures.result("resolved")
        core.reviewError = CoreError("decode")
        let outcome = await model.report(causeIDs: ["a"])
        XCTAssertEqual(outcome, .resolved)
        XCTAssertEqual(readState(url)?.resolved, [a.id])
        XCTAssertNil(readState(url)?.active)
        XCTAssertEqual(core.calls.last, "discard")
        XCTAssertNil(model.session)
        XCTAssertNil(model.result)
        XCTAssertFalse(model.isSessionPresented)
        XCTAssertEqual(model.notice, .resultUnavailable(resolved: true))
    }

    func testResolvedInCoreButFailedInSwiftStillRecords() async {
        let model = await makeStartedModel()
        core.reportError = CoreError("decode")
        core.reportResolvesBeforeError = true
        let outcome = await model.report(causeIDs: ["a"])
        XCTAssertEqual(outcome, .resolved)
        XCTAssertEqual(readState(url)?.resolved, [a.id])
        XCTAssertEqual(model.result?.resolved, true)
        XCTAssertEqual(core.calls.last, "discard")
    }

    // UC-3: 開いている間の 2 回目は受け付けない
    func testHintNotOpenedTwiceWhileOpening() async {
        let model = await makeStartedModel()
        core.duringOpenHint = { onMainDuringCoreCall { await model.openHint() } }
        await model.openHint()
        core.duringOpenHint = nil
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.calls.filter { $0 == "openHint" }.count, 1)
        XCTAssertEqual(model.session?.view?.hints.count, 1)
    }

    // UC-8
    func testGiveUpFinishedButFailedInSwiftStillShowsResult() async {
        let model = await makeStartedModel()
        core.giveUpError = CoreError("decode")
        core.giveUpFinishesBeforeError = true
        await model.giveUp()
        XCTAssertNil(model.session)
        XCTAssertEqual(model.result?.resolved, false)
        XCTAssertNil(readState(url)?.active)
        XCTAssertEqual(core.calls.last, "discard")
    }

    func testGiveUpRefusedKeepsSession() async {
        let model = await makeStartedModel()
        core.giveUpError = CoreError("refused")
        await model.giveUp()
        XCTAssertNotNil(model.session)
        XCTAssertNil(model.result)
        XCTAssertEqual(readState(url)?.active?.ticket, a.id)
        XCTAssertFalse(core.calls.contains("discard"))
    }

    func testStartingAgainClearsOldResult() async {
        let model = await makeStartedModel()
        await model.giveUp()
        XCTAssertNotNil(model.result)
        // 結果の画面を経ずに一覧から始めても、前の結果が対応画面のページに出ない
        await model.select(Fixtures.tickets[1])
        XCTAssertNil(model.result)
        XCTAssertNotNil(model.session)
    }

    func testGiveUpKeepsResolvedState() async {
        let model = await makeStartedModel()
        await model.giveUp()
        XCTAssertEqual(Array(core.calls.suffix(2)), ["giveUp", "discard"])
        XCTAssertEqual(model.result?.resolved, false)
        XCTAssertEqual(model.result?.wasResolvedBefore, false)
        XCTAssertNil(readState(url)?.active)
        XCTAssertEqual(readState(url)?.resolved, [])
        XCTAssertEqual(model.status(of: a.id), .new)
    }

    func testGiveUpOnResolvedTicketStaysResolved() async {
        let model = await makeStartedModel(saved: SavedState(resolved: [a.id]))
        await model.giveUp()
        XCTAssertEqual(model.result?.wasResolvedBefore, true)
        XCTAssertEqual(readState(url)?.resolved, [a.id])
        XCTAssertEqual(model.status(of: a.id), .resolved)
    }

    func testGiveUpWhileStopped() async {
        let model = await makeStartedModel()
        core.lastEvents?.machineStopped()
        await drainMain()
        await model.giveUp()
        XCTAssertNotNil(model.result)
    }

    // UC-6
    func testHistoryShowsResetMarkAsSeparator() async {
        let model = await makeStartedModel()
        await model.giveUp()
        XCTAssertEqual(model.result?.historyLines, [.command("ls"), .reset, .command("cat x")])
    }

    // UC-7
    func testRestartFromResultStartsSameSeedOnly() async {
        let model = await makeStartedModel()
        await model.openHint()
        await model.giveUp()
        nextSeed = 999
        let outcome = await model.restartFromResult()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(Array(core.calls.suffix(3)), ["giveUp", "discard", "start INC-2041 100"],
                       "結果の画面に入った時点で Discard 済み。始め直しは Start だけ")
        XCTAssertNil(model.result)
        XCTAssertEqual(model.session?.view?.hints.count, 0)
        XCTAssertEqual(model.session?.activity, [.filed(reporter: a.reporter, source: a.source, receivedMinutes: a.receivedMinutes), .started])
    }

    func testRestartFromSessionDiscardsThenStartsSameSeed() async {
        let model = await makeStartedModel()
        await model.openHint()
        nextSeed = 999
        await model.restartSession()
        XCTAssertEqual(Array(core.calls.suffix(2)), ["discard", "start INC-2041 100"])
        XCTAssertEqual(model.session?.view?.hints.count, 0)
        XCTAssertEqual(model.session?.activity.count, 2, "ヒント・アクティビティは消える")
    }

    func testCloseResultReturnsToList() async {
        let model = await makeStartedModel()
        await model.giveUp()
        model.closeResult()
        XCTAssertNil(model.result)
        XCTAssertNil(model.session)
        XCTAssertFalse(model.isSessionPresented)
    }

    private func drainMain() async {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }
}
