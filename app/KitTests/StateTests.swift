import XCTest
@testable import PocketKernelKit

/// 一覧の状態（PRD 5.5）と、保存ファイルの書き込み（docs/design.md 7 章）。
@MainActor
final class StateTests: XCTestCase {
    func testStatusOrderFollowsPRDTable() {
        let saved = SavedState(resolved: ["A", "B", "C"], interrupted: .init(ticket: "B", seed: 1))
        XCTAssertEqual(ticketStatus("A", activeTicket: "A", saved: saved), .active, "対応中は中断・解決済みより先")
        XCTAssertEqual(ticketStatus("B", activeTicket: nil, saved: saved), .interrupted, "中断は解決済みより先")
        XCTAssertEqual(ticketStatus("C", activeTicket: nil, saved: saved), .resolved)
        XCTAssertEqual(ticketStatus("D", activeTicket: nil, saved: saved), .new)
    }

    func testLaunchMovesActiveToInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(active: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.launched()
        XCTAssertEqual(readState(url), SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)))
    }

    func testStartedWritesActiveAndClearsSameInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.started(ticket: "INC-2041", seed: 7)
        XCTAssertEqual(readState(url), SavedState(active: .init(ticket: "INC-2041", seed: 7)))
    }

    func testStartedKeepsOtherInterrupted() {
        let url = tempStateURL()
        writeState(SavedState(interrupted: .init(ticket: "INC-2041", seed: 7)), to: url)
        let store = StateStore(url: url)
        store.started(ticket: "INC-2087", seed: 9)
        XCTAssertEqual(readState(url)?.interrupted, .init(ticket: "INC-2041", seed: 7))
    }

    func testDiscardedAndDismissed() {
        let url = tempStateURL()
        writeState(SavedState(active: .init(ticket: "A", seed: 1), interrupted: .init(ticket: "B", seed: 2)), to: url)
        let store = StateStore(url: url)
        store.discarded()
        XCTAssertNil(readState(url)?.active)
        store.dismissedInterrupted()
        XCTAssertNil(readState(url)?.interrupted)
    }

    func testBrokenFileStartsEmpty() {
        let url = tempStateURL()
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("{".utf8).write(to: url)
        XCTAssertEqual(StateStore(url: url).state, SavedState())
    }
}
