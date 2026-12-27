import Foundation
import Observation

/// 対応 1 件のアクティビティの行。保存しない（PRD 4 章）。
public enum Activity: Equatable, Sendable {
    case filed(reporter: String, source: String, receivedMinutes: Int)
    case started
    /// 開いたヒント（段階は 1 から）
    case hint(level: Int, text: String)
    /// 報告した原因（文）と差し戻しの結果
    case rejected(causes: [String], envOK: Bool, causeOK: Bool)
}

/// 報告の結果（PRD UC-5）。
public enum ReportOutcome: Equatable, Sendable {
    case resolved
    /// 差し戻し。どちらを満たしていないかだけを持つ
    case rejected(envOK: Bool, causeOK: Bool)
    /// 確認できなかった。報告回数に数えない
    case unverified
    /// 報告を受け付けなかった、またはコアがエラーを返した（採点の途中で止まった、など）
    case failed
}

/// 起動前の画面に出すチケット（PRD UC-2）。view は環境を起動せずにコアが具体化した内容
public struct TicketPreview: Equatable, Sendable {
    public let ticket: TicketSummary
    public let seed: Int64
    public let view: SessionView
}

/// 結果の画面に出すもの（PRD UC-6）。Review に無い値は、対応 1 件の側が持っていたものを足す。
public struct ResultState: Equatable, Sendable {
    public let review: Review
    public let ticket: TicketSummary
    public let hintTotal: Int
    /// ギブアップの前から解決済みだったか
    public let wasResolvedBefore: Bool

    public var resolved: Bool { review.outcome == "resolved" }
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
        /// 解決の報告を確かめている
        case reporting
        /// VM の中でプログラムを動かせなくなった（docs/design.md 4 章の「停止」）。リセットで戻る
        case stopped
        /// リセットの復元に失敗した（docs/design.md 4 章の「壊れた」）。始め直すか一覧に戻る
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
    /// 直前の報告の結果（報告の画面に出す）
    public internal(set) var lastReport: ReportOutcome?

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
    /// 環境を起動せずに、起動前の画面を開いた（PRD UC-2）
    case preview
    /// 別のチケットが対応中。破棄してよいかを利用者に確かめる
    case confirmDiscard
    /// 端末の空きが少なく、進捗を保存できないことがある。続けるかを利用者に確かめる（何も起動・破棄していない）
    case confirmLowStorage
    case started
    case failed
}

/// 利用者に知らせること。
public enum Notice: Equatable, Sendable {
    case startFailed(String)
    /// 起動前の内容を作れなかった（環境は起動していない）
    case previewFailed(String)
    case resetDone
    /// 解決・ギブアップは記録したが、結果を受け取れなかった
    case resultUnavailable(resolved: Bool)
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
    /// 起動前の画面に出しているチケット（PRD UC-2）。開いたときに seed を決め、開始ではその seed で起動する。
    /// 起動が成功するまでは対応中ではないので、session とは別に持つ（一覧の状態や中断の行に影響させない）
    public private(set) var preview: TicketPreview?
    /// 起動中のチケット（起動中の画面に対象ホストを出す）
    public private(set) var booting: TicketSummary?
    /// 対応画面（起動前の画面を含む）を開いているか。閉じたら起動前のチケットを捨てる
    public var isSessionPresented = false {
        didSet { if !isSessionPresented { preview = nil } }
    }
    /// 結果の画面（解決・ギブアップの後）
    public var result: ResultState?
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
    /// 進捗の保存先の空き（バイト）。読めなければ nil。読むのはアプリのターゲット（Kit には判定だけを置く）
    @ObservationIgnored private let availableStorage: () -> Int64?
    /// 配信からの取り込み。nil なら取り込まない
    @ObservationIgnored private let delivery: TicketDelivery?
    @ObservationIgnored private var updating = false
    /// 取り込みの途中でもう一度呼ばれた。裏に回って通信が切れた後に前面へ戻った、など
    @ObservationIgnored private var updateAgain = false
    /// 一覧の切り替えの途中。この間に開いたり始めたりすると、消した版を指しうるので、終わりを待つ
    @ObservationIgnored private var applying: Task<Bool, Never>?
    /// 開く・始める途中のチケットの版。preview や session に入る前に、取り込みで消されないようにする
    @ObservationIgnored private var opening: TicketRef?
    /// 中断したチケット。一覧から外れた版のこともあるので、一覧とは別に持つ
    private var interrupted: (entry: SavedState.Entry, ticket: TicketSummary)?

    /// アプリに 1 つだけ作る。前回の対応中を中断に移すのは attach のとき。
    public init(
        store: StateStore,
        makeTerminal: @escaping @MainActor () -> TerminalSink,
        randomSeed: @escaping () -> Int64 = { Int64.random(in: 1...Int64(Int32.max)) },
        availableStorage: @escaping () -> Int64? = { nil },
        delivery: TicketDelivery? = nil
    ) {
        self.store = store
        self.makeTerminal = makeTerminal
        self.randomSeed = randomSeed
        self.availableStorage = availableStorage
        self.delivery = delivery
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
            interrupted = await findInterrupted(core)
            load = .ready
        } catch {
            load = .failed(error.localizedDescription)
        }
    }

    /// コアを作れなかった（イメージやチケットを読めない）。
    public func failLoad(_ message: String) {
        load = .failed(message)
    }

    // MARK: - 配信からの取り込み（docs/design.md 11.2）

    /// 新しいチケットがあれば取り込む。起動した後と、アプリが前面に戻ったときに呼ぶ。
    /// 失敗しても知らせず、手元のチケットのまま続ける。次に呼ばれたときにやり直す
    public func updateTickets() async {
        guard let core, let delivery, load == .ready, core.acceptsUpdates else { return }
        guard !updating else {
            updateAgain = true
            return
        }
        updating = true
        defer { updating = false }
        repeat {
            updateAgain = false
            guard delivery.log.isDue else { return }
            await update(core, delivery)
            // 途中で呼ばれていたら、失敗した分をやり直す。成功していれば isDue が止める
        } while updateAgain
    }

    private func update(_ core: CoreService, _ delivery: TicketDelivery) async {
        var complete = true
        do {
            let index = try await delivery.fetcher.fetch("index.json", limit: TicketDelivery.indexLimit)
            let files = try await runner.update { try core.planUpdate(index: index) }
            for f in files {
                do {
                    let data = try await delivery.fetcher.fetch("tickets/\(f.sha256).json", limit: f.size)
                    try await runner.update { try core.addTicket(sha256: f.sha256, data: data) }
                } catch {
                    // 1 件の失敗で、残りを止めない
                    complete = false
                }
            }
        } catch {
            return
        }
        let task = Task { await applyUpdate(core) }
        applying = task
        let applied = await task.value
        applying = nil
        guard applied, complete else { return }
        delivery.log.succeeded()
        // 取り込みが成功しても無いチケットは、もう始め直せない
        if let entry = saved.interrupted, interrupted?.entry != entry { dismissInterrupted() }
    }

    private func applyUpdate(_ core: CoreService) async -> Bool {
        let keep = Set([session?.ticket.ref, pending?.ticket.ref, preview?.ticket.ref, opening, saved.interrupted?.ref].compactMap { $0 })
        do {
            tickets = try await runner.update {
                try core.applyUpdate(keep: Array(keep))
                return try core.listTickets()
            }
        } catch {
            return false
        }
        interrupted = await findInterrupted(core)
        return true
    }

    /// 中断の記録が指すチケット。始めたときの版が無ければ今の版、それも無ければ nil
    private func findInterrupted(_ core: CoreService) async -> (entry: SavedState.Entry, ticket: TicketSummary)? {
        guard let entry = saved.interrupted else { return nil }
        let current = tickets.first { $0.id == entry.ticket }
        if let ref = entry.ref, ref != current?.ref,
           let view = try? await runner.update({ try core.hasTicket(ref) ? core.preview(ticket: ref, seed: entry.seed) : nil }) {
            return (entry, TicketSummary(view: view, revision: ref.revision))
        }
        return current.map { (entry, $0) }
    }

    // MARK: - 一覧

    /// 開始・破棄・リセットの途中。この間は一覧からの開始とリセットを受け付けない。
    /// 受け付けると、コアに積まれた呼び出しの順が入れ替わり、どの対応のものでもない VM が残りうる
    public var isBusy: Bool {
        operating || booting != nil || session?.phase == .resetting || session?.phase == .reporting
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
        guard session == nil, let interrupted, interrupted.entry == saved.interrupted else { return nil }
        return (interrupted.ticket, interrupted.entry.seed)
    }

    // MARK: - 対応を始める（PRD UC-2）

    /// 一覧でチケットを選んだ。対応中のチケットなら続きに戻り、それ以外は環境を起動せずに起動前の画面を開く。
    /// 何も保存しない（対応中・中断の記録は、開始が成功したときに書く）
    @discardableResult
    public func select(_ ticket: TicketSummary) async -> SelectOutcome {
        guard !isBusy, let core else { return .failed }
        if let session, session.ticket.id == ticket.id {
            isSessionPresented = true
            return .resumed
        }
        // 内容を取りに行く間に、別の開始や中断の「再開」が割り込まないようにする
        operating = true
        defer { operating = false }
        _ = await applying?.value
        // 待つ間に一覧が切り替わっていたら、今の版を開く
        let ticket = tickets.first { $0.id == ticket.id } ?? ticket
        opening = ticket.ref
        defer { opening = nil }
        let seed = randomSeed()
        do {
            let view = try await runner.run { try core.preview(ticket: ticket.ref, seed: seed) }
            preview = TicketPreview(ticket: ticket, seed: seed, view: view)
            // 前の結果が残っていると、対応画面のページに結果の画面が出てしまう
            result = nil
            isSessionPresented = true
            return .preview
        } catch {
            notice = .previewFailed(error.localizedDescription)
            return .failed
        }
    }

    /// 起動前の画面の「対応を開始」。別のチケットが対応中なら、破棄してよいかを確かめる。
    /// 起動に失敗したら、起動前の画面のまま知らせる（読んでいた内容から離れないため）
    @discardableResult
    public func startPreview(allowLowStorage: Bool = false) async -> SelectOutcome {
        guard !isBusy, let p = preview else { return .failed }
        if !allowLowStorage, storageIsLow { return .confirmLowStorage }
        if session != nil { return .confirmDiscard }
        operating = true
        defer { operating = false }
        return await start(p.ticket, seed: p.seed, keepPreviewOnFailure: true)
    }

    /// 起動前の画面で破棄を了承した: 対応中の環境を破棄してから、開いたときの seed で起動する。
    @discardableResult
    public func discardAndStartPreview(allowLowStorage: Bool = false) async -> SelectOutcome {
        guard !isBusy, let p = preview else { return .failed }
        if !allowLowStorage, storageIsLow { return .confirmLowStorage }
        operating = true
        defer { operating = false }
        opening = p.ticket.ref
        defer { opening = nil }
        await discardCurrent()
        return await start(p.ticket, seed: p.seed, keepPreviewOnFailure: true)
    }

    /// 破棄を了承した: 対応中の環境を破棄してから、新しい環境を起動する。
    @discardableResult
    public func discardAndStart(_ ticket: TicketSummary, seed: Int64? = nil, allowLowStorage: Bool = false) async -> SelectOutcome {
        guard !isBusy else { return .failed }
        if !allowLowStorage, storageIsLow { return .confirmLowStorage }
        operating = true
        defer { operating = false }
        opening = ticket.ref
        defer { opening = nil }
        await discardCurrent()
        return await start(ticket, seed: seed)
    }

    /// 中断の行から、同じ seed で始め直す。
    @discardableResult
    public func restartInterrupted(allowLowStorage: Bool = false) async -> SelectOutcome {
        guard !isBusy, interruptedTicket != nil else { return .failed }
        if !allowLowStorage, storageIsLow { return .confirmLowStorage }
        operating = true
        defer { operating = false }
        // 切り替えで、始めたときの版から今の版に変わることがある
        _ = await applying?.value
        guard let (ticket, seed) = interruptedTicket else { return .failed }
        return await start(ticket, seed: seed)
    }

    /// 中断の表示を閉じる。チケットは中断になる前の状態に戻る（PRD UC-1）。
    public func dismissInterrupted() {
        store.dismissedInterrupted()
        saved = store.state
    }

    /// 環境を起動するすべての入り口が、起動・破棄の前に見る（PrivacyInfo.xcprivacy の E174.1）。
    /// 確認の画面を別の確認と重ねないよう、画面が先に見るためにも公開する
    public var storageIsLow: Bool { StorageCheck.isLow(availableStorage()) }

    private func start(_ ticket: TicketSummary, seed: Int64?, keepPreviewOnFailure: Bool = false) async -> SelectOutcome {
        guard let core else { return .failed }
        let seed = seed ?? randomSeed()
        let s = ActiveSession(ticket: ticket, seed: seed, terminal: makeTerminal())
        pending = s
        booting = ticket
        let relay = EventRelay(model: self, token: s.id)
        let size = terminalSize
        do {
            let view = try await runner.run {
                try core.start(ticket: ticket.ref, seed: seed, rows: size.rows, cols: size.cols, events: relay)
            }
            guard pending === s else { return .failed }
            pending = nil
            booting = nil
            s.view = view
            // 起動の途中で止まったと知らされていたら、停止のままにする
            if s.phase == .starting { s.phase = .ready }
            s.activity = [.filed(reporter: ticket.reporter, source: ticket.source, receivedMinutes: ticket.receivedMinutes), .started]
            session = s
            store.started(ticket: ticket.ref, seed: seed)
            saved = store.state
            // 前の結果が残っていると、対応画面のページに結果の画面が出てしまう
            result = nil
            // 起動前の画面を残すと、対応画面より先に選ばれて出続ける
            preview = nil
            isSessionPresented = true
            return .started
        } catch {
            guard pending === s else { return .failed }
            // 何も保存しない。どのチケットの状態も変わらない（PRD UC-2）
            pending = nil
            booting = nil
            if !keepPreviewOnFailure { isSessionPresented = false }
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

    // MARK: - リセット（PRD UC-4）

    /// 環境を対応開始の直後に戻し、ヒント・報告の回数・コマンドの履歴・アクティビティも始めたときと同じにする。
    /// 同じ seed で始め直したのと同じ状態になる（コアはスナップショットから戻す）
    public func reset() async {
        guard let core, !operating, let s = session, s.phase == .ready || s.phase == .stopped else { return }
        s.phase = .resetting
        // 呼ぶ前に消す。Reset は新しいシェルを起動してから戻るので、後で消すと新しいプロンプトまで消えうる
        s.terminal.clear()
        do {
            try await runner.run { try core.reset() }
            guard session === s else { return }
            // session() が失敗するのは空きのときだけで、ここ（対応中に戻した直後）では起きない
            if let fresh = try? await runner.run({ try core.session() }), session === s { s.view = fresh }
            guard session === s else { return }
            s.phase = .ready
            s.activity = [.filed(reporter: s.ticket.reporter, source: s.ticket.source, receivedMinutes: s.ticket.receivedMinutes), .started]
            s.lastReport = nil
            notice = .resetDone
        } catch {
            guard session === s else { return }
            s.phase = .broken
        }
    }

    /// リセットに失敗した後、同じ seed で始め直す（破棄して開始する）。
    @discardableResult
    public func restartAfterBroken(allowLowStorage: Bool = false) async -> SelectOutcome {
        guard let s = session else { return .failed }
        return await discardAndStart(s.ticket, seed: s.seed, allowLowStorage: allowLowStorage)
    }

    /// リセットに失敗した後、一覧に戻る。今の環境は残らない。
    public func leaveAfterBroken() async {
        guard !operating else { return }
        operating = true
        defer { operating = false }
        isSessionPresented = false
        await discardCurrent()
    }

    // MARK: - ヒント（PRD UC-3）

    public func openHint() async {
        guard let core, !isBusy, let s = session, let view = s.view,
              s.phase == .ready || s.phase == .stopped, view.hints.count < view.hintTotal else { return }
        // 開いている間は 2 回目を受け付けない（素早く 2 回押して 2 段階開かないように）
        operating = true
        defer { operating = false }
        do {
            let next = try await runner.run { try core.openHint() }
            guard session === s else { return }
            s.view = next
            if let text = next.hints.last {
                s.activity.append(.hint(level: next.hints.count, text: text))
            }
        } catch {
            // すべて開いた後などに呼ばれた。画面はそのまま
        }
    }

    // MARK: - 解決の報告（PRD UC-5）

    /// 選んだ原因（並び順どおりの id）で報告する。
    @discardableResult
    public func report(causeIDs: [String]) async -> ReportOutcome {
        guard let core, !isBusy, !causeIDs.isEmpty, let s = session, s.phase == .ready,
              let view = s.view else { return .failed }
        // 画面の並び順どおりにする
        let ordered = view.causes.map(\.id).filter { causeIDs.contains($0) }
        s.phase = .reporting
        let outcome: ReportOutcome
        do {
            let r = try await runner.run { try core.report(causeIDs: ordered) }
            guard session === s else { return .failed }
            switch r.outcome {
            case "resolved":
                // コアはもう終了している。Review を受け取れなくても解決は記録する（設計 7 章）
                await finish(s, resolved: true) { try core.review() }
                return .resolved
            case "rejected":
                let env = r.envOK ?? false, cause = r.causeOK ?? false
                let texts = view.causes.filter { ordered.contains($0.id) }.map(\.text)
                s.activity.append(.rejected(causes: texts, envOK: env, causeOK: cause))
                outcome = .rejected(envOK: env, causeOK: cause)
            default:
                outcome = .unverified
            }
            if let fresh = try? await runner.run({ try core.session() }), session === s { s.view = fresh }
        } catch {
            guard session === s else { return .failed }
            // コアが Report を終えた後に失敗した（デコードなど）なら、コアは終了している。Report で終了になるのは解決だけ（設計 4 章）
            if let review = try? await runner.run({ try core.review() }), session === s {
                await finish(s, resolved: true) { review }
                return .resolved
            }
            outcome = .failed
        }
        if s.phase == .reporting { s.phase = .ready }
        s.lastReport = outcome
        return outcome
    }

    // MARK: - ギブアップ（PRD UC-8）

    public func giveUp() async {
        guard let core, !isBusy, let s = session, s.phase == .ready || s.phase == .stopped else { return }
        operating = true
        defer { operating = false }
        let review: Review
        do {
            review = try await runner.run { try core.giveUp() }
        } catch {
            // コアがギブアップを終えた後に失敗した（デコードなど）なら、コアは終了している。Review が取れるかで見分ける
            guard session === s, (try? await runner.run({ try core.review() })) != nil else {
                return // 受け付けなかった。対応はそのまま続く
            }
            await finish(s, resolved: false) { try core.review() }
            return
        }
        guard session === s else { return }
        await finish(s, resolved: false) { review }
    }

    /// 解決・ギブアップの後: 先に保存し、結果を受け取って結果の画面に進み、Discard して空きに戻す。
    /// 結果の画面に要る値はすべてここで持つので、結果の画面をどう離れても Discard を呼び忘れない。
    /// 結果を受け取れなかったら、一覧に戻って知らせる（記録はもう済んでいる）
    private func finish(_ s: ActiveSession, resolved: Bool, review fetch: @escaping @Sendable () throws -> Review) async {
        guard let core, session === s else { return }
        let wasResolved = saved.resolved.contains(s.ticket.id)
        store.finished(ticket: s.ticket.id, resolved: resolved)
        saved = store.state
        let review = try? await runner.run(fetch)
        session = nil
        if let review {
            // 対応画面のページはそのまま残し、中身を結果の画面に差し替える（閉じるのは closeResult）
            result = ResultState(
                review: review, ticket: s.ticket, hintTotal: s.view?.hintTotal ?? 0,
                wasResolvedBefore: wasResolved
            )
        } else {
            isSessionPresented = false
            notice = .resultUnavailable(resolved: resolved)
        }
        try? await runner.run { try core.discard() }
    }

    /// 結果の画面から一覧に戻る
    public func closeResult() {
        result = nil
        isSessionPresented = false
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
            if s.phase == .ready || s.phase == .starting || s.phase == .reporting { s.phase = .stopped }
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
    private let delivery = DispatchQueue(label: "pocketkernel.core.delivery", qos: .utility)

    /// 操作。1 本の直列のキューで、順に行う
    func run<T>(_ f: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            control.async { c.resume(with: Result { try f() }) }
        }
    }

    /// 配信の取り込み。操作と同じキューに載せると、起動の間は取り込みが、検証の間は操作が待たされる
    func update<T>(_ f: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            delivery.async { c.resume(with: Result { try f() }) }
        }
    }

    /// 入力。操作の後ろで待たされないよう、別のキューで行う
    func send(_ f: @escaping () -> Void) {
        input.async(execute: f)
    }
}
