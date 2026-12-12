import Foundation

/// 端末に保存するもの（docs/design.md 7 章）。
public struct SavedState: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let ticket: String
        public let seed: Int64

        public init(ticket: String, seed: Int64) {
            self.ticket = ticket
            self.seed = seed
        }
    }

    public var version = 1
    public var resolved: [String] = []
    public var active: Entry?
    public var interrupted: Entry?

    public init(resolved: [String] = [], active: Entry? = nil, interrupted: Entry? = nil) {
        self.resolved = resolved
        self.active = active
        self.interrupted = interrupted
    }
}

/// 保存ファイルを読み書きする。書き込みは docs/design.md 7 章の表の時点だけで行う。
@MainActor
public final class StateStore {
    public private(set) var state: SavedState
    private let url: URL

    /// url のファイルを読む。無い・読めないときは空から始める。
    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
        } else {
            state = SavedState()
        }
    }

    /// アプリが起動した: 残っている active は、前回の対応中にアプリが終了したということなので中断にする。
    public func launched() {
        guard let active = state.active else { return }
        state.interrupted = active
        state.active = nil
        save()
    }

    /// Start が成功した。中断していたチケットを始めたなら、中断の記録を消す（PRD UC-2）。
    public func started(ticket: String, seed: Int64) {
        state.active = .init(ticket: ticket, seed: seed)
        if state.interrupted?.ticket == ticket { state.interrupted = nil }
        save()
    }

    /// Discard した。
    public func discarded() {
        guard state.active != nil else { return }
        state.active = nil
        save()
    }

    /// 解決した、またはギブアップした。解決済みは取り消されない（PRD 5.5）。
    public func finished(ticket: String, resolved: Bool) {
        state.active = nil
        if resolved, !state.resolved.contains(ticket) { state.resolved.append(ticket) }
        save()
    }

    /// 中断の表示を閉じた。
    public func dismissedInterrupted() {
        guard state.interrupted != nil else { return }
        state.interrupted = nil
        save()
    }

    // 一時ファイルに書いてから置き換える（.atomic）。途中で終了しても壊れた JSON を残さない
    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state).write(to: url, options: .atomic)
        } catch {
            // 保存に失敗しても対応は続けられる。次の書き込みで取り戻す
            NSLog("保存ファイルを書けない: \(error)")
        }
    }
}
