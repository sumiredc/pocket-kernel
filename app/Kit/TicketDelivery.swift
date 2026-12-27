import Foundation

/// チケットの番号と版。
public struct TicketRef: Codable, Hashable, Sendable {
    public let id: String
    public let revision: Int

    public init(id: String, revision: Int) {
        self.id = id
        self.revision = revision
    }
}

/// コアが取りに行くよう求めたファイル（PlanUpdate）。
public struct NeededFile: Decodable, Equatable, Sendable {
    public let sha256: String
    public let size: Int

    public init(sha256: String, size: Int) {
        self.sha256 = sha256
        self.size = size
    }
}

/// 配信サーバーからファイルを取る口。テストは通信しない偽物を使う。
public protocol TicketFetching: Sendable {
    /// path は配信の `/v1/` からの相対。limit バイトを超えたら、読み切らずに失敗する
    func fetch(_ path: String, limit: Int) async throws -> Data
}

/// 取り込みに要るもの（docs/design.md 11.2）。
public struct TicketDelivery {
    /// 一覧の大きさの上限。チケットの上限は、一覧に書かれた大きさを使う（コアも同じ上限で確かめる）
    static let indexLimit = 1 << 20

    let fetcher: TicketFetching
    let log: DeliveryLog

    public init(fetcher: TicketFetching, log: DeliveryLog) {
        self.fetcher = fetcher
        self.log = log
    }
}

/// 最後に取り込みが成功した時刻とビルド番号。コアの保存先と一緒に失われるよう、同じディレクトリに置く。
public struct DeliveryLog {
    /// 成功した後、次に取りに行くまでの間隔
    static let interval: TimeInterval = 60 * 60

    private struct Record: Codable {
        let at: Date
        let build: Int
    }

    private let url: URL
    private let build: Int
    private let now: () -> Date

    public init(url: URL, build: Int, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.build = build
        self.now = now
    }

    /// 今、取りに行くか。記録が無い・ビルドが変わった・端末の時計が戻ったときは、間隔を待たない
    var isDue: Bool {
        guard let data = try? Data(contentsOf: url),
              let last = try? JSONDecoder().decode(Record.self, from: data), last.build == build else { return true }
        let elapsed = now().timeIntervalSince(last.at)
        return elapsed < 0 || elapsed >= Self.interval
    }

    /// 書けなくても、次の時点でもう一度取りに行くだけなので、知らせない
    func succeeded() {
        guard let data = try? JSONEncoder().encode(Record(at: now(), build: build)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// HTTPS で取る本物。Cookie もキャッシュも持たず、省データモードでは取らない（docs/design.md 11.2）。
public final class URLSessionFetcher: TicketFetching {
    private let base: URL
    private let session: URLSession

    /// base は `/` で終える
    public init(base: URL, configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        self.base = base
        session = URLSession(configuration: configuration)
    }

    public func fetch(_ path: String, limit: Int) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base) else { throw CoreError("URL を作れない: \(path)") }
        var request = URLRequest(url: url)
        request.allowsConstrainedNetworkAccess = false
        let (bytes, response) = try await session.bytes(for: request)
        // 途中で投げても、残りを受け取り続けない
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CoreError("\(path) を取れない: \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        // 長さの申告は無いことも、圧縮後の大きさのこともあるので、受け取った量でも確かめる
        guard response.expectedContentLength <= Int64(limit) else { throw CoreError("\(path) が大きすぎる") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw CoreError("\(path) が大きすぎる") }
            data.append(byte)
        }
        return data
    }
}
