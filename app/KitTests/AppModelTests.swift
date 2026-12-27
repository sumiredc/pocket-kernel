import XCTest
@testable import PocketKernelKit

/// 対応の始め方・破棄・中断・リセット（PRD UC-1・UC-2・UC-4）。
@MainActor
final class AppModelTests: XCTestCase {
    var core: FakeCore!
    var url: URL!
    var terminals: [RecordingTerminal] = []
    var nextSeed: Int64 = 100

    func makeModel(saved: SavedState? = nil) async -> AppModel {
        core = FakeCore()
        url = tempStateURL()
        if let saved { writeState(saved, to: url) }
        let model = AppModel(store: StateStore(url: url), makeTerminal: { [unowned self] in
            let t = RecordingTerminal()
            terminals.append(t)
            return t
        }, randomSeed: { [unowned self] in nextSeed })
        await model.attach(core: core)
        return model
    }

    let a = Fixtures.tickets[0]
    let b = Fixtures.tickets[1]

    func testStartWritesActiveAndOpensSession() async {
        let model = await makeModel()
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100"])
        XCTAssertEqual(model.status(of: a.id), .active)
        XCTAssertTrue(model.isSessionPresented)
        XCTAssertEqual(readState(url)?.active, .init(ticket: a.id, seed: 100, revision: 1))
        XCTAssertEqual(model.session?.activity, [.filed(reporter: a.reporter, source: a.source, receivedMinutes: a.receivedMinutes), .started])
    }

    func testSelectingActiveTicketResumesWithoutCalls() async {
        let model = await makeModel()
        await model.open(a)
        model.isSessionPresented = false
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .resumed)
        XCTAssertTrue(model.isSessionPresented)
        XCTAssertEqual(core.calls, ["start INC-2041 100"], "Discard も Start も呼ばない")
        XCTAssertEqual(core.previews, ["INC-2041 100"], "対応中のチケットでは起動前の内容を取らない")
    }

    func testSelectingOtherTicketAsksAndCancelDoesNothing() async {
        let model = await makeModel()
        await model.open(a)
        let outcome = await model.open(b)
        XCTAssertEqual(outcome, .confirmDiscard)
        XCTAssertEqual(core.calls, ["start INC-2041 100"], "確認の前には何も呼ばない（キャンセルなら何も変わらない）")
        XCTAssertEqual(model.status(of: a.id), .active)
    }

    func testDiscardAndStartCallsInOrder() async {
        let model = await makeModel()
        await model.open(a)
        nextSeed = 200
        let outcome = await model.discardAndStart(b)
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100", "discard", "start INC-2087 200"])
        XCTAssertEqual(model.status(of: a.id), .new)
        XCTAssertEqual(model.status(of: b.id), .active)
    }

    // MARK: 起動前の画面（issue #77）

    func testSelectOpensPreviewWithoutStarting() async {
        let model = await makeModel(saved: SavedState(resolved: ["INC-2113"]))
        let before = readState(url)
        let outcome = await model.select(a)
        XCTAssertEqual(outcome, .preview)
        XCTAssertEqual(core.calls, [], "選んだだけでは環境を起動しない")
        XCTAssertEqual(core.previews, ["INC-2041 100"])
        XCTAssertEqual(model.preview?.seed, 100)
        XCTAssertTrue(model.isSessionPresented)
        XCTAssertNil(model.session)
        XCTAssertEqual(model.status(of: a.id), .new)
        XCTAssertEqual(readState(url), before, "何も保存しない")
    }

    func testStartPreviewUsesSeedChosenWhenOpened() async {
        let model = await makeModel()
        await model.select(a)
        nextSeed = 999
        let outcome = await model.startPreview()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100"], "開いたときの seed で起動する")
        XCTAssertNil(model.preview, "起動したら起動前の画面は捨てる")
        XCTAssertEqual(readState(url)?.active, .init(ticket: a.id, seed: 100, revision: 1))
    }

    func testClosingPreviewDropsItAndReopeningChangesSeed() async {
        let model = await makeModel()
        await model.select(a)
        model.isSessionPresented = false
        XCTAssertNil(model.preview)
        XCTAssertEqual(core.calls, [])
        nextSeed = 101
        await model.select(a)
        XCTAssertEqual(model.preview?.seed, 101, "開き直すと seed が変わる")
    }

    func testPreviewFailureIsNotStartFailure() async {
        let model = await makeModel()
        core.previewError = CoreError("bad")
        let outcome = await model.select(a)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(model.notice, .previewFailed("bad"))
        XCTAssertFalse(model.isSessionPresented)
    }

    func testStartFailureAfterDiscardFromPreviewKeepsPreview() async {
        let model = await makeModel()
        await model.open(a)
        nextSeed = 200
        await model.select(b)
        core.startError = CoreError("boom")
        let outcome = await model.discardAndStartPreview()
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(model.session)
        XCTAssertEqual(model.preview?.ticket.id, b.id, "起動前の画面のまま")
        XCTAssertTrue(model.isSessionPresented)
    }

    func testPreviewWhileOtherActiveAsksAtStartAndUsesPreviewSeed() async {
        let model = await makeModel()
        await model.open(a)
        nextSeed = 200
        let opened = await model.select(b)
        XCTAssertEqual(opened, .preview, "開くのは確認なしでできる")
        XCTAssertEqual(model.status(of: a.id), .active, "開いただけでは対応中の環境は変わらない")
        let asked = await model.startPreview()
        XCTAssertEqual(asked, .confirmDiscard)
        XCTAssertEqual(core.calls, ["start INC-2041 100"])
        nextSeed = 300
        let started = await model.discardAndStartPreview()
        XCTAssertEqual(started, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100", "discard", "start INC-2087 200"], "開いたときの seed で起動する")
    }

    func testStartFailureKeepsPreviewAndChangesNothing() async {
        let model = await makeModel(saved: SavedState(resolved: ["INC-2113"]))
        core.startError = CoreError("boom")
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(model.session)
        XCTAssertTrue(model.isSessionPresented, "起動前の画面のまま知らせる")
        XCTAssertEqual(model.preview?.seed, 100)
        XCTAssertEqual(model.notice, .startFailed("boom"))
        XCTAssertEqual(model.status(of: a.id), .new)
        XCTAssertEqual(readState(url)?.active, nil)
        XCTAssertEqual(readState(url)?.resolved, ["INC-2113"])
    }

    func testStartFailureAfterDiscardDoesNotRestoreDiscarded() async {
        let model = await makeModel(saved: SavedState(resolved: ["INC-2041"]))
        await model.open(a)
        core.startError = CoreError("boom")
        let outcome = await model.discardAndStart(b)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(model.session)
        XCTAssertEqual(model.status(of: a.id), .resolved, "破棄したチケットは対応を始める前の状態に戻る")
        XCTAssertNil(readState(url)?.active)
    }

    func testLaunchWithActiveShowsInterruptedAndRestartUsesSameSeed() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7)))
        XCTAssertEqual(model.status(of: a.id), .interrupted)
        XCTAssertEqual(model.interruptedTicket?.seed, 7)
        let outcome = await model.restartInterrupted()
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 7"])
        XCTAssertNil(readState(url)?.interrupted, "中断していたチケットを始めると、中断の記録は消える")
    }

    func testInterruptedRowHiddenWhileOtherActive() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7)))
        await model.open(b)
        XCTAssertNil(model.interruptedTicket)
        XCTAssertEqual(model.status(of: a.id), .interrupted, "中断の記録は残る")
    }

    func testDismissInterruptedRestoresPreviousState() async {
        let model = await makeModel(saved: SavedState(resolved: [a.id], active: .init(ticket: a.id, seed: 7)))
        model.dismissInterrupted()
        XCTAssertEqual(model.status(of: a.id), .resolved)
        XCTAssertNil(readState(url)?.interrupted)
    }

    func testResetSuccessClearsTerminal() async {
        let model = await makeModel()
        await model.open(a)
        await model.reset()
        XCTAssertTrue(core.calls.contains("reset"))
        XCTAssertEqual(model.session?.phase, .ready)
        XCTAssertEqual(terminals.last?.clears, 1)
        XCTAssertEqual(model.notice, .resetDone)
    }

    func testResetFailureThenRestartUsesSameSeed() async {
        let model = await makeModel()
        await model.open(a)
        core.resetError = CoreError("restore failed")
        await model.reset()
        XCTAssertEqual(model.session?.phase, .broken)
        nextSeed = 999
        await model.restartAfterBroken()
        XCTAssertEqual(Array(core.calls.suffix(2)), ["discard", "start INC-2041 100"])
    }

    func testResetFailureThenLeaveDiscards() async {
        let model = await makeModel()
        await model.open(a)
        core.resetError = CoreError("restore failed")
        await model.reset()
        await model.leaveAfterBroken()
        XCTAssertEqual(core.calls.last, "discard")
        XCTAssertNil(model.session)
        XCTAssertFalse(model.isSessionPresented)
        XCTAssertEqual(model.status(of: a.id), .new)
        XCTAssertNil(readState(url)?.active)
    }

    func testMachineStoppedKeepsActiveAndAllowsReset() async {
        let model = await makeModel()
        await model.open(a)
        core.lastEvents?.machineStopped()
        await drainMain()
        XCTAssertEqual(model.session?.phase, .stopped)
        XCTAssertEqual(model.status(of: a.id), .active, "停止の間も対応中")
        await model.reset()
        XCTAssertEqual(model.session?.phase, .ready)
    }

    func testOutputGoesToSessionTerminal() async {
        let model = await makeModel()
        await model.open(a)
        core.lastEvents?.output(Data("hello".utf8))
        await drainMain()
        XCTAssertEqual(String(decoding: terminals.last!.fed, as: UTF8.self), "hello")
    }

    func testStaleEventsAfterDiscardAreDropped() async {
        let model = await makeModel()
        await model.open(a)
        let old = core.lastEvents
        let oldTerminal = terminals.last!
        await model.discardAndStart(b)
        old?.output(Data("late".utf8))
        old?.machineStopped()
        await drainMain()
        XCTAssertEqual(oldTerminal.fed, Data())
        XCTAssertEqual(terminals.last!.fed, Data(), "新しい対応のターミナルにも届かない")
        XCTAssertEqual(model.session?.phase, .ready)
    }

    func testStaleStartResultAfterDiscardIsDropped() async {
        let model = await makeModel()
        // 起動中に破棄された対応の Start の戻り値は捨てる
        core.duringStart = { _ in onMainDuringCoreCall { await model.discardCurrent() } }
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(model.session)
        XCTAssertNil(readState(url)?.active)
    }

    // UC-2: ターミナルの大きさの変化をコアへ伝える（キーボードの開閉・回転）
    func testResizeIsPassedToCore() async {
        let model = await makeModel()
        await model.open(a)
        model.resize(rows: 30, cols: 80)
        for _ in 0..<100 where !core.calls.contains("resize 30x80") {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(core.calls.contains("resize 30x80"), "\(core.calls)")
    }

    func testWriteOnlyWhenReady() async {
        let model = await makeModel()
        await model.open(a)
        model.write(Data("ls\n".utf8))
        core.lastEvents?.machineStopped()
        await drainMain()
        model.write(Data("x".utf8))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(core.writes, [Data("ls\n".utf8)])
    }

    func testStaleStartFailureAfterDiscardShowsNothing() async {
        let model = await makeModel()
        core.startError = CoreError("canceled")
        core.duringStart = { _ in onMainDuringCoreCall { await model.discardCurrent() } }
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .failed)
        XCTAssertNil(model.notice, "破棄した対応の失敗は知らせない")
    }

    func testStaleResetSuccessAfterDiscardIsDropped() async {
        let model = await makeModel()
        await model.open(a)
        core.duringReset = { onMainDuringCoreCall { await model.discardCurrent() } }
        await model.reset()
        XCTAssertNil(model.session)
        XCTAssertNil(model.notice)
        XCTAssertNil(readState(url)?.active)
    }

    func testStaleResetFailureAfterDiscardIsDropped() async {
        let model = await makeModel()
        await model.open(a)
        let old = model.session!
        core.resetError = CoreError("restore failed")
        core.duringReset = { onMainDuringCoreCall { await model.discardCurrent() } }
        await model.reset()
        XCTAssertNil(model.session)
        XCTAssertNotEqual(old.phase, .broken, "破棄した対応を「壊れた」にしない")
    }

    // レビューで見つかった順の入れ替わり: 復元中に一覧から始めると、どの対応のものでもない VM が残りうる
    func testNoStartWhileResetting() async {
        let model = await makeModel()
        await model.open(a)
        var during: [SelectOutcome] = []
        core.duringReset = {
            onMainDuringCoreCall {
                XCTAssertTrue(model.isBusy)
                during.append(await model.discardAndStart(self.b))
                during.append(await model.open(Fixtures.tickets[2]))
            }
        }
        await model.reset()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(during, [.failed, .failed])
        XCTAssertEqual(core.calls, ["start INC-2041 100", "reset", "session"], "復元中は Discard も Start も積まない（session は戻した後の view の取り直し）")
        XCTAssertEqual(model.session?.phase, .ready)
    }

    func testNoSecondStartWhileDiscardIsPending() async {
        let model = await makeModel()
        await model.open(a)
        let first = Task { await model.discardAndStart(self.b) }
        // Discard を待っている間に別のチケットを押しても受け付けない
        await Task.yield()
        XCTAssertTrue(model.isBusy)
        let second = await model.open(Fixtures.tickets[2])
        XCTAssertEqual(second, .failed)
        _ = await first.value
        XCTAssertEqual(core.calls, ["start INC-2041 100", "discard", "start INC-2087 100"])
    }

    func testStoppedDuringStartStaysStopped() async {
        let model = await makeModel()
        core.duringStart = { events in
            events.machineStopped()
            Thread.sleep(forTimeInterval: 0.05)
        }
        await model.open(a)
        await drainMain()
        XCTAssertEqual(model.session?.phase, .stopped)
    }

    func testResetClearsTerminalBeforeCallingCore() async {
        let model = await makeModel()
        await model.open(a)
        var clearsDuringReset = -1
        core.duringReset = { [unowned self] in
            DispatchQueue.main.sync { MainActor.assumeIsolated { clearsDuringReset = self.terminals.last!.clears } }
        }
        await model.reset()
        XCTAssertEqual(clearsDuringReset, 1, "Reset が新しいシェルを起動する前に画面を消す")
    }

    /// メインキューに積まれた出来事を流す
    private func drainMain() async {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    }
}
