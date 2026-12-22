import XCTest
@testable import PocketKernelKit

/// 環境を起動する前の、端末の空きの確認（進捗の保存先の state.json を書けるか）。
@MainActor
final class StorageCheckTests: XCTestCase {
    let t = StorageCheck.threshold

    func testLowOnlyBelowThreshold() {
        XCTAssertTrue(StorageCheck.isLow(t - 1))
        XCTAssertFalse(StorageCheck.isLow(t), "ちょうどしきい値なら足りる")
        XCTAssertFalse(StorageCheck.isLow(t + 1))
        XCTAssertTrue(StorageCheck.isLow(0))
    }

    func testUnreadableIsNotLow() {
        XCTAssertFalse(StorageCheck.isLow(nil), "読めないときは確認を出さずに続ける")
    }

    // MARK: - 入り口ごと

    var core: FakeCore!
    var url: URL!
    var free: Int64? = 0

    func makeModel(saved: SavedState? = nil) async -> AppModel {
        core = FakeCore()
        url = tempStateURL()
        if let saved { writeState(saved, to: url) }
        let model = AppModel(store: StateStore(url: url), makeTerminal: { RecordingTerminal() },
                             randomSeed: { 100 }, availableStorage: { [unowned self] in free })
        await model.attach(core: core)
        return model
    }

    let a = Fixtures.tickets[0]
    let b = Fixtures.tickets[1]

    func testStartPreviewAsksWhenLowAndStartsNothing() async {
        let model = await makeModel()
        _ = await model.select(a)
        let outcome = await model.startPreview()
        XCTAssertEqual(outcome, .confirmLowStorage)
        XCTAssertEqual(core.calls, [], "確認の前には起動しない（やめれば何も変わらない）")
        XCTAssertNil(readState(url)?.active)
    }

    func testStartPreviewContinuesWhenAllowed() async {
        let model = await makeModel()
        _ = await model.select(a)
        let outcome = await model.startPreview(allowLowStorage: true)
        XCTAssertEqual(outcome, .started)
        XCTAssertEqual(core.calls, ["start INC-2041 100"])
    }

    func testEnoughStorageStartsWithoutAsking() async {
        free = StorageCheck.threshold
        let model = await makeModel()
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .started)
    }

    func testUnreadableStorageStartsWithoutAsking() async {
        free = nil
        let model = await makeModel()
        let outcome = await model.open(a)
        XCTAssertEqual(outcome, .started)
    }

    func testDiscardAndStartPreviewAsksBeforeDiscarding() async {
        free = StorageCheck.threshold
        let model = await makeModel()
        await model.open(a)
        _ = await model.select(b)
        free = 0
        let outcome = await model.discardAndStartPreview()
        XCTAssertEqual(outcome, .confirmLowStorage)
        XCTAssertEqual(core.calls, ["start INC-2041 100"], "破棄もしない")
        XCTAssertEqual(model.status(of: a.id), .active)
    }

    /// 対応中があっても、空きを先に確かめる。続けると選んだ後に、破棄の確認へ進む（PreviewScreen はこの順で出す）
    func testStartPreviewAsksStorageBeforeDiscard() async {
        free = StorageCheck.threshold
        let model = await makeModel()
        await model.open(a)
        _ = await model.select(b)
        free = 0
        let first = await model.startPreview()
        XCTAssertEqual(first, .confirmLowStorage, "破棄の確認より先に空きを聞く")
        XCTAssertEqual(core.calls, ["start INC-2041 100"])
        let second = await model.startPreview(allowLowStorage: true)
        XCTAssertEqual(second, .confirmDiscard)
        let third = await model.discardAndStartPreview(allowLowStorage: true)
        XCTAssertEqual(third, .started)
        XCTAssertEqual(Array(core.calls.suffix(2)), ["discard", "start INC-2087 100"])
    }

    func testRestartAfterBrokenAsksBeforeDiscarding() async {
        free = StorageCheck.threshold
        let model = await makeModel()
        await model.open(a)
        core.resetError = CoreError("restore failed")
        await model.reset()
        XCTAssertEqual(model.session?.phase, .broken)
        free = 0
        let calls = core.calls
        let outcome = await model.restartAfterBroken()
        XCTAssertEqual(outcome, .confirmLowStorage)
        XCTAssertEqual(core.calls, calls, "破棄も起動もしない")
        let allowed = await model.restartAfterBroken(allowLowStorage: true)
        XCTAssertEqual(allowed, .started)
    }

    func testRestartInterruptedAsks() async {
        let model = await makeModel(saved: SavedState(active: .init(ticket: a.id, seed: 7)))
        let outcome = await model.restartInterrupted()
        XCTAssertEqual(outcome, .confirmLowStorage)
        XCTAssertEqual(core.calls, [])
        XCTAssertEqual(model.status(of: a.id), .interrupted)
        let allowed = await model.restartInterrupted(allowLowStorage: true)
        XCTAssertEqual(allowed, .started)
    }

    func testDiscardAndStartAsksBeforeDiscarding() async {
        free = StorageCheck.threshold
        let model = await makeModel()
        await model.open(a)
        free = 0
        let outcome = await model.discardAndStart(b)
        XCTAssertEqual(outcome, .confirmLowStorage)
        XCTAssertEqual(core.calls, ["start INC-2041 100"])
    }
}
