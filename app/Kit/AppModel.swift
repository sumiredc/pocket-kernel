import Foundation
import Observation

/// 対応 1 件のアクティビティの行。保存しない（PRD 4 章）。
public enum Activity: Equatable, Sendable {
    case filed(reporter: String, source: String, receivedMinutes: Int)
    case started
    case reset
}

/// 対応 1 件。Start が成功してから、Discard するか対応が終わるまで続く。
/// ターミナルの表示はここが持ち、画面を離れている間に届いた出力も受ける。
@MainActor
@Observable
public final class ActiveSession: Identifiable {
    public enum Phase: Equatable, Sendable {
        case starting
        case ready
        case resetting
        /// VM の中でプログラムを動かせなくなった（docs/design.md 4 章の「停止」）。リセットで戻る
        case stopped
        /// リセットの復元に失敗した（docs/design.md 4 章の「壊れた」）
        case broken
    }

    /// 対応ごとの目印。Discard した後に戻ってきた、この対応の呼び出しの戻り値を捨てるのに使う
    public let id = UUID()
    public let ticket: TicketSummary
    public let seed: Int64
    public let terminal: TerminalSink
    public internal(set) var view: SessionView?
    public internal(set) var phase: Phase = .starting
    public internal(set) var activity: [Activity] = []

    init(ticket: TicketSummary, seed: Int64, terminal: TerminalSink) {
        self.ticket = ticket
        self.seed = seed
        self.terminal = terminal
    }
}

/// 一覧で選んだ結果。
public enum SelectOutcome: Equatable, Sendable {
    /// 対応中のチケットを選んだので、続きに戻った
    case resumed
    /// 別のチケットが対応中。破棄してよいかを利用者に確かめる
    case confirmDiscard
    case started
    case failed
}

/// 利用者に知らせること。
public enum Notice: Equatable, Sendable {
    case startFailed(String)
    case resetDone
}

/// 画面の状態と、コアの呼び出しの順序を持つ。
/// コアの操作は 1 本の直列のキュー、入力は別のキューで、どちらもメインスレッド以外から呼ぶ（docs/design.md 3 章）。
@MainActor
@Observable
public final class AppModel {
    public enum LoadState: Equatable, Sendable {
        case loading
        case ready
        case failed(String)
    }

    public private(set) var load: LoadState = .loading
    public private(set) var tickets: [TicketSummary] = []
    public var filter = ListFilter()
    public private(set) var saved: SavedState
    /// 対応中の 1 件
    public private(set) var session: ActiveSession?
    /// 起動中のチケット（起動中の画面に対象ホストを出す）
    public private(set) var booting: TicketSummary?
    /// 対応画面を開いているか
    public var isSessionPresented = false
    public var notice: Notice?
    /// Start に渡すターミナルの大きさ。画面の大きさとフォントから計算して入れる
    public var terminalSize = (rows: 24, cols: 80)

    @ObservationIgnored private var core: CoreService?
    @ObservationIgnored private var pending: ActiveSession?
    /// 開始・破棄の操作の途中（Discard を待っている間を含む）
    private var operating = false
    @ObservationIgnored private let store: StateStore
    @ObservationIgnored private let runner = CoreRunner()
    @ObservationIgnored private let makeTerminal: @MainActor () -> TerminalSink
    @ObservationIgnored private let randomSeed: () -> Int64

    /// アプリに 1 つだけ作る。前回の対応中を中断に移すのは attach のとき。
    public init(
        store: StateStore,
        makeTerminal: @escaping @MainActor () -> TerminalSink,
        randomSeed: @escaping () -> Int64 = { Int64.random(in: 1...Int64(Int32.max)) }
    ) {
        self.store = store
        self.makeTerminal = makeTerminal
        self.randomSeed = randomSeed
        saved = store.state
    }

    /// コアを作れたら、起動につき 1 回だけ渡す。前回の対応中を中断に移し（docs/design.md 7 章）、一覧を読む。
    public func attach(core: CoreService) async {
        guard self.core == nil else { return }
        self.core = core
        store.launched()
        saved = store.state
        do {
            tickets = try await runner.run { try core.listTickets() }
            load = .ready
        } catch {
            load = .failed(error.localizedDescription)
        }
    }

    /// コアを作れなかった（イメージやチケットを読めない）。
    public func failLoad(_ message: String) {
        load = .failed(message)
    }

    // MARK: - 一覧

    /// 開始・破棄・リセットの途中。この間は一覧からの開始とリセットを受け付けない。
    /// 受け付けると、コアに積まれた呼び出しの順が入れ替わり、どの対応のものでもない VM が残りうる
    public var isBusy: Bool {
        operating || booting != nil || session?.phase == .resetting
    }

    public func status(of id: String) -> TicketStatus {
        ticketStatus(id, activeTicket: session?.ticket.id, saved: saved)
    }

    public var visibleTickets: [TicketSummary] {
        filter.apply(tickets) { status(of: $0) }
    }

    public var scopeCounts: [StatusScope: Int] {
        ListFilter.counts(tickets) { status(of: $0) }
    }

    public var resolvedCount: Int { tickets.filter { status(of: $0.id) == .resolved }.count }

    /// 中断の行に出すもの。別のチケットが対応中のときは出さない
    public var interruptedTicket: (ticket: TicketSummary, seed: Int64)? {
        guard session == nil, let entry = saved.interrupted,
              let t = tickets.first(where: { $0.id == entry.ticket }) else { return nil }
        return (t, entry.seed)
    }

    // MARK: - 対応を始める（PRD UC-2）

    /// 一覧でチケットを選んだ。
    @discardableResult
    public func select(_ ticket: TicketSummary) async -> SelectOutcome {
        guard !isBusy else { return .failed }
        if let session {
            if session.ticket.id == ticket.id {
                isSessionPresented = true
                return .resumed
            }
            return .confirmDiscard
        }
        operating = true
        defer { operating = false }
        return await start(ticket, seed: nil)
    }

    /// 破棄を了承した: 対応中の環境を破棄してから、新しい環境を起動する。
    @discardableResult
    public func discardAndStart(_ ticket: TicketSummary, seed: Int64? = nil) async -> SelectOutcome {
        guard !isBusy else { return .failed }
        operating = true
        defer { operating = false }
        await discardCurrent()
        return await start(ticket, seed: seed)
    }

    /// 中断の行から、同じ seed で始め直す。
    @discardableResult
    public func restartInterrupted() async -> SelectOutcome {
        guard !isBusy, let (ticket, seed) = interruptedTicket else { return .failed }
        operating = true
        defer { operating = false }
        return await start(ticket, seed: seed)
    }

    /// 中断の表示を閉じる。チケットは中断になる前の状態に戻る（PRD UC-1）。
    public func dismissInterrupted() {
        store.dismissedInterrupted()
        saved = store.state
    }

    private func start(_ ticket: TicketSummary, seed: Int64?) async -> SelectOutcome {
        guard let core else { return .failed }
        let seed = seed ?? randomSeed()
        let s = ActiveSession(ticket: ticket, seed: seed, terminal: makeTerminal())
        pending = s
        booting = ticket
        let relay = EventRelay(model: self, token: s.id)
        let size = terminalSize
        do {
            let view = try await runner.run {
                try core.start(ticketID: ticket.id, seed: seed, rows: size.rows, cols: size.cols, events: relay)
            }
            guard pending === s else { return .failed }
            pending = nil
            booting = nil
            s.view = view
            // 起動の途中で止まったと知らされていたら、停止のままにする
            if s.phase == .starting { s.phase = .ready }
            s.activity = [.filed(reporter: ticket.reporter, source: ticket.source, receivedMinutes: ticket.receivedMinutes), .started]
            session = s
            store.started(ticket: ticket.id, seed: seed)
            saved = store.state
            isSessionPresented = true
            return .started
        } catch {
            guard pending === s else { return .failed }
            // 何も保存しない。どのチケットの状態も変わらない（PRD UC-2）
            pending = nil
            booting = nil
            isSessionPresented = false
            notice = .startFailed(error.localizedDescription)
            return .failed
        }
    }

    /// 対応中の環境を破棄する。破棄したチケットは対応を始める前の状態に戻る。
    public func discardCurrent() async {
        guard let s = session ?? pending else { return }
        session = nil
        pending = nil
        if booting?.id == s.ticket.id { booting = nil }
        store.discarded()
        saved = store.state
        if let core {
            try? await runner.run { try core.discard() }
        }
    }

    // MARK: - 環境を初期状態に戻す（PRD UC-4）

    public func reset() async {
        guard let core, !operating, let s = session, s.phase == .ready || s.phase == .stopped else { return }
        s.phase = .resetting
        // 呼ぶ前に消す。Reset は新しいシェルを起動してから戻るので、後で消すと新しいプロンプトまで消えうる
        s.terminal.clear()
        do {
            try await runner.run { try core.reset() }
            guard session === s else { return }
            s.phase = .ready
            s.activity.append(.reset)
            notice = .resetDone
        } catch {
            guard session === s else { return }
            s.phase = .broken
        }
    }

    /// リセットに失敗した後、同じ seed で始め直す。
    @discardableResult
    public func restartAfterBroken() async -> SelectOutcome {
        guard let s = session else { return .failed }
        return await discardAndStart(s.ticket, seed: s.seed)
    }

    /// リセットに失敗した後、一覧に戻る。今の環境は残らない。
    public func leaveAfterBroken() async {
        guard !operating else { return }
        operating = true
        defer { operating = false }
        isSessionPresented = false
        await discardCurrent()
    }

    // MARK: - ターミナル

    public func write(_ data: Data) {
        guard let core, let s = session, s.phase == .ready else { return }
        runner.send { try? core.writeInput(data) }
    }

    public func resize(rows: Int, cols: Int) {
        terminalSize = (rows, cols)
        guard let core, session != nil else { return }
        runner.send { try? core.resize(rows: rows, cols: cols) }
    }

    func deliver(_ event: TerminalEvent, token: UUID) {
        guard let s = [session, pending].compactMap({ $0 }).first(where: { $0.id == token }) else { return }
        switch event {
        case .output(let data):
            s.terminal.feed(data)
        case .shellRestarted:
            s.terminal.feed(Data("\r\n[シェルを起動し直しました]\r\n".utf8))
        case .machineStopped:
            if s.phase == .ready || s.phase == .starting { s.phase = .stopped }
        }
    }
}

enum TerminalEvent: Sendable {
    case output(Data)
    case shellRestarted
    case machineStopped
}

/// コアの goroutine から届く出来事を、メインスレッドに非同期で移す。
/// 同期で移すと、メインスレッドが Discard を待つ間に、Discard が渡し中の出来事の終わりを待って固まる（docs/design.md 3 章）。
final class EventRelay: TerminalEvents, @unchecked Sendable {
    private weak var model: AppModel?
    private let token: UUID

    @MainActor
    init(model: AppModel, token: UUID) {
        self.model = model
        self.token = token
    }

    func output(_ data: Data) { post(.output(data)) }
    func shellRestarted() { post(.shellRestarted) }
    func machineStopped() { post(.machineStopped) }

    private func post(_ event: TerminalEvent) {
        let token = token
        DispatchQueue.main.async { [weak model] in
            MainActor.assumeIsolated { model?.deliver(event, token: token) }
        }
    }
}

/// コアの呼び出しを、メインスレッド以外のキューで行う。
final class CoreRunner: @unchecked Sendable {
    private let control = DispatchQueue(label: "pocketkernel.core.control")
    private let input = DispatchQueue(label: "pocketkernel.core.input")

    /// 操作。1 本の直列のキューで、順に行う
    func run<T>(_ f: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            control.async { c.resume(with: Result { try f() }) }
        }
    }

    /// 入力。操作の後ろで待たされないよう、別のキューで行う
    func send(_ f: @escaping () -> Void) {
        input.async(execute: f)
    }
}
