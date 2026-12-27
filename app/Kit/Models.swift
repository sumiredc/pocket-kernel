import Foundation

// コアが返す JSON の形（docs/design.md 3 章、core/session/view.go・core/mobile/mobile.go）。

/// 一覧に出す項目（ListTicketsJSON）。
public struct TicketSummary: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let source: String
    public let reporter: String
    public let host: String
    public let receivedMinutes: Int
    public let difficulty: Difficulty
    public let genre: String
    public let targetMinutes: [Int]
    /// チケットの版（docs/design.md 11.1）
    public let revision: Int

    public var ref: TicketRef { TicketRef(id: id, revision: revision) }

    enum CodingKeys: String, CodingKey {
        case id, title, source, reporter, host, difficulty, genre, revision
        case receivedMinutes = "received_minutes"
        case targetMinutes = "target_minutes"
    }

    public init(id: String, title: String, source: String, reporter: String, host: String,
                receivedMinutes: Int, difficulty: Difficulty, genre: String, targetMinutes: [Int], revision: Int = 1) {
        self.id = id
        self.title = title
        self.source = source
        self.reporter = reporter
        self.host = host
        self.receivedMinutes = receivedMinutes
        self.difficulty = difficulty
        self.genre = genre
        self.targetMinutes = targetMinutes
        self.revision = revision
    }

    /// 一覧に無い版（中断したチケットの、始めたときの版）を、具体化した内容から作る
    init(view v: SessionView, revision: Int) {
        self.init(id: v.id, title: v.title, source: v.source, reporter: v.reporter, host: v.host,
                  receivedMinutes: v.receivedMinutes, difficulty: v.difficulty, genre: v.genre,
                  targetMinutes: v.targetMinutes, revision: revision)
    }
}

public enum Difficulty: String, Decodable, CaseIterable, Sendable, Comparable {
    case easy, medium, hard

    var rank: Int {
        switch self {
        case .easy: 0
        case .medium: 1
        case .hard: 2
        }
    }

    public static func < (a: Difficulty, b: Difficulty) -> Bool { a.rank < b.rank }
}

/// 分類（ticket.yaml の genre）。並びは PRD 5 章の順。
public enum Genre: String, CaseIterable, Sendable {
    case log, process, service, storage, network
}

/// 起票の経路（ticket.yaml の source）。
public enum Source: String, CaseIterable, Sendable {
    case alert, inquiry, request
}

public struct CauseView: Decodable, Equatable, Sendable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// 対応中の情報（SessionView）。正解を含まない。
public struct SessionView: Decodable, Equatable, Sendable {
    public let state: String
    public let id: String
    public let title: String
    public let source: String
    public let reporter: String
    public let host: String
    public let receivedMinutes: Int
    public let difficulty: Difficulty
    public let genre: String
    public let targetMinutes: [Int]
    public let seed: Int64
    public let symptom: String
    public let causes: [CauseView]
    public let hintTotal: Int
    public let hints: [String]
    public let reports: Int

    enum CodingKeys: String, CodingKey {
        case state, id, title, source, reporter, host, difficulty, genre, seed, symptom, causes, hints, reports
        case receivedMinutes = "received_minutes"
        case targetMinutes = "target_minutes"
        case hintTotal = "hint_total"
    }
}

/// 解決の報告の結果（ReportResult）。
public struct ReportResult: Decodable, Equatable, Sendable {
    public let outcome: String
    public let reports: Int
    public let envOK: Bool?
    public let causeOK: Bool?

    enum CodingKeys: String, CodingKey {
        case outcome, reports
        case envOK = "env_ok"
        case causeOK = "cause_ok"
    }
}

/// 終了した対応の結果（Review）。正解を含むので、終了の状態でしか返らない。
public struct Review: Decodable, Equatable, Sendable {
    public let outcome: String
    public let id: String
    public let seed: Int64
    public let hintsOpened: Int
    public let reports: Int
    public let correct: [CauseView]
    public let explanation: String
    public let steps: String
    public let history: [String]

    enum CodingKeys: String, CodingKey {
        case outcome, id, seed, reports, correct, explanation, steps, history
        case hintsOpened = "hints_opened"
    }
}
